// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {LaunchWorld} from "test/Launch.t.sol";
import {Shiden} from "src/Shiden.sol";
import {UniswapV4Strategy} from "src/UniswapV4Strategy.sol";

abstract contract UniswapV4StrategyTest is LaunchWorld {
    UniswapV4Strategy strategy;
    Shiden whype; // Any plain 18-decimal ERC-20 stands in for WHYPE.
    PoolKey pool; // A plain WHYPE/KNTQ pool with no hook, at a price of 1.
    uint128 constant PRINCIPAL = 10_000e18;

    function setUp() public override {
        super.setUp();
        whype = new Shiden(address(this));
        (Currency c0, Currency c1) = address(whype) < address(kntq)
            ? (Currency.wrap(address(whype)), Currency.wrap(address(kntq)))
            : (Currency.wrap(address(kntq)), Currency.wrap(address(whype)));
        pool = PoolKey(c0, c1, 3000, 60, IHooks(address(0)));
        manager.initialize(pool, TickMath.getSqrtPriceAtTick(0));

        strategy = new UniswapV4Strategy(treasury);
        vm.prank(multisig);
        treasury.approveStrategy(address(strategy));
        skip(24 hours);
        assertTrue(kntq.transfer(address(treasury), PRINCIPAL));
        assertTrue(whype.transfer(address(treasury), PRINCIPAL));
        vm.startPrank(multisig);
        treasury.deposit(address(strategy), address(kntq), PRINCIPAL);
        treasury.deposit(address(strategy), address(whype), PRINCIPAL);
        vm.stopPrank();

        assertTrue(whype.transfer(trader, 1_000_000e18));
        vm.prank(trader);
        whype.approve(address(router), type(uint256).max);
    }

    /// Opens a range of ±6000 ticks around the price of 1 with `amount` of each token.
    function open(uint128 amount) internal returns (uint256 id) {
        uint256 liquidity = LiquidityAmounts.getLiquidityForAmounts(
            TickMath.getSqrtPriceAtTick(0),
            TickMath.getSqrtPriceAtTick(-6000),
            TickMath.getSqrtPriceAtTick(6000),
            amount,
            amount
        );
        vm.prank(multisig);
        id = strategy.open(pool, -6000, 6000, liquidity, amount, amount, block.timestamp);
    }

    function swapPool(bool zeroForOne, uint256 amountIn) internal {
        vm.prank(trader);
        router.swap(
            pool,
            SwapParams(
                zeroForOne,
                -int256(amountIn),
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    function test_OpenUsesIdlePrincipal() public {
        uint256 id = open(PRINCIPAL);
        assertEq(strategy.positionCount(), 1);
        assertGt(lpm.getPositionLiquidity(id), 0);
        assertLe(strategy.principal(address(kntq)), 2);
        assertLe(strategy.principal(address(whype)), 2);
    }

    function test_HarvestPaysOnlyFees() public {
        uint256 id = open(PRINCIPAL);
        uint128 liquidity = lpm.getPositionLiquidity(id);
        swapPool(true, 1000e18);
        swapPool(false, 1000e18);
        vm.startPrank(multisig);
        treasury.harvest(address(strategy), address(kntq));
        treasury.harvest(address(strategy), address(whype));
        vm.stopPrank();

        // 0.3% of each 1,000-token swap, give or take rounding, and nothing more.
        assertApproxEqAbs(treasury.income(address(kntq)), 3e18, 1e15);
        assertApproxEqAbs(treasury.income(address(whype)), 3e18, 1e15);
        assertEq(strategy.fees(address(kntq)), 0);
        assertEq(lpm.getPositionLiquidity(id), liquidity); // Collecting fees removes none.
    }

    function test_CloseKeepsFeesApartFromPrincipal() public {
        uint256 id = open(PRINCIPAL);
        swapPool(true, 1000e18);
        swapPool(false, 1000e18);
        vm.prank(multisig);
        strategy.close(id, 0, 0, block.timestamp);
        assertEq(strategy.positionCount(), 0);

        // Fees are recorded apart; the principal came back with the position.
        assertApproxEqAbs(strategy.fees(address(kntq)), 3e18, 1e15);
        assertApproxEqRel(
            strategy.principal(address(kntq)) + strategy.principal(address(whype)),
            2 * uint256(PRINCIPAL),
            0.001e18
        );

        // All principal can go back to the treasury, but not one wei of fees as principal.
        uint256 kntqPrincipal = strategy.principal(address(kntq));
        vm.startPrank(multisig);
        vm.expectRevert(UniswapV4Strategy.NotPrincipal.selector);
        treasury.withdraw(address(strategy), address(kntq), kntqPrincipal + 1);
        treasury.withdraw(address(strategy), address(kntq), kntqPrincipal);
        treasury.harvest(address(strategy), address(kntq));
        vm.stopPrank();
        assertEq(kntq.balanceOf(address(strategy)), 0);
    }

    function test_FeesCannotBeReinvestedAsPrincipal() public {
        uint256 id = open(PRINCIPAL / 2);
        swapPool(true, 1000e18);
        swapPool(false, 1000e18);
        vm.prank(multisig);
        strategy.close(id, 0, 0, block.timestamp);
        address c0 = Currency.unwrap(pool.currency0);
        address c1 = Currency.unwrap(pool.currency1);
        assertGt(strategy.fees(c0), 0);
        assertGt(strategy.fees(c1), 0);
        uint128 tooMuch0 = uint128(strategy.principal(c0) + 1);
        uint128 tooMuch1 = uint128(strategy.principal(c1) + 1);
        vm.startPrank(multisig);
        vm.expectRevert(UniswapV4Strategy.NotPrincipal.selector);
        strategy.open(pool, -6000, 6000, 1e18, tooMuch0, 0, block.timestamp);
        vm.expectRevert(UniswapV4Strategy.NotPrincipal.selector);
        strategy.open(pool, -6000, 6000, 1e18, 0, tooMuch1, block.timestamp);
        vm.stopPrank();
    }

    function test_HarvestedKntqGoesOnlyToStakersAndRedemptions() public {
        open(PRINCIPAL);
        swapPool(true, 1000e18);
        swapPool(false, 1000e18);
        vm.startPrank(multisig);
        treasury.harvest(address(strategy), address(kntq));
        uint256 income = treasury.income(address(kntq));
        treasury.splitIncome(address(kntq), income, "", 0);
        vm.stopPrank();
        assertEq(kntq.balanceOf(makeAddr("redemptionPool")), income / 10);
        assertEq(kntq.balanceOf(address(nft)), income - income / 10);
        assertEq(kntq.balanceOf(team), 0);
        assertEq(kntq.balanceOf(address(buyback)), 0);
    }

    /// Known gap: with no list of pools or tokens, the manager can pair principal with a token it
    /// made itself and trade the principal out. This test shows the drain works today.
    function test_ManagerCanDrainThroughAJunkTokenPool() public {
        Shiden junk = new Shiden(multisig); // The multisig owns every junk token.
        (Currency c0, Currency c1) = address(junk) < address(kntq)
            ? (Currency.wrap(address(junk)), Currency.wrap(address(kntq)))
            : (Currency.wrap(address(kntq)), Currency.wrap(address(junk)));
        PoolKey memory junkPool = PoolKey(c0, c1, 3000, 60, IHooks(address(0)));
        manager.initialize(junkPool, TickMath.getSqrtPriceAtTick(0));
        bool kntqIsZero = Currency.unwrap(c0) == address(kntq);

        // A bid of all the KNTQ principal, one-sided, just past the current price.
        (int24 lower, int24 upper) =
            kntqIsZero ? (int24(60), int24(600)) : (int24(-600), int24(-60));
        uint256 liquidity = kntqIsZero
            ? LiquidityAmounts.getLiquidityForAmount0(
                TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), PRINCIPAL
            )
            : LiquidityAmounts.getLiquidityForAmount1(
                TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), PRINCIPAL
            );
        (uint128 max0, uint128 max1) =
            kntqIsZero ? (PRINCIPAL, uint128(0)) : (uint128(0), PRINCIPAL);
        vm.prank(multisig);
        strategy.open(junkPool, lower, upper, liquidity, max0, max1, block.timestamp);

        // The multisig sells junk into the bid and walks off with the KNTQ.
        vm.startPrank(multisig);
        junk.approve(address(router), type(uint256).max);
        router.swap(
            junkPool,
            SwapParams(
                !kntqIsZero,
                -int256(100_000e18),
                !kntqIsZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        vm.stopPrank();
        assertGt(kntq.balanceOf(multisig), PRINCIPAL * 99 / 100);
    }

    function test_RefusesShidenPools() public {
        vm.expectRevert(UniswapV4Strategy.PoolNotAllowed.selector);
        vm.prank(multisig);
        strategy.open(key, 0, 600, 1e18, 1, 1, block.timestamp);
    }

    function test_RefusesNativeCurrency() public {
        PoolKey memory native =
            PoolKey(Currency.wrap(address(0)), pool.currency1, 3000, 60, IHooks(address(0)));
        vm.expectRevert(UniswapV4Strategy.PoolNotAllowed.selector);
        vm.prank(multisig);
        strategy.open(native, -600, 600, 1e18, 1, 1, block.timestamp);
    }

    function test_RefusesHooksThatCanTakeOrBlockLiquidity() public {
        uint160[4] memory flags = [
            Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG,
            Hooks.AFTER_REMOVE_LIQUIDITY_FLAG,
            Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG,
            Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        ];
        for (uint256 i; i < 4; i++) {
            PoolKey memory hooked = pool;
            // Every other permission set, so only the one forbidden flag can be the reason.
            uint160 allowed = Hooks.ALL_HOOK_MASK & ~strategy.FORBIDDEN_HOOK_FLAGS();
            hooked.hooks = IHooks(address((uint160(1) << 150) | allowed | flags[i]));
            vm.expectRevert(UniswapV4Strategy.PoolNotAllowed.selector);
            vm.prank(multisig);
            strategy.open(hooked, -600, 600, 1e18, 1, 1, block.timestamp);
        }
    }

    /// Hooks like Uniswap's VolatilePair, which cannot touch liquidity, are allowed.
    function test_AllowsHooksThatCannotTouchLiquidity() public view {
        assertEq(uint160(address(hook)) & strategy.FORBIDDEN_HOOK_FLAGS(), 0);
    }

    function test_OnlyTheTreasuryOwnerManagesPositions() public {
        uint256 id = open(PRINCIPAL / 2);
        vm.startPrank(trader);
        vm.expectRevert(UniswapV4Strategy.NotManager.selector);
        strategy.open(pool, -6000, 6000, 1e18, 1, 1, block.timestamp);
        vm.expectRevert(UniswapV4Strategy.NotManager.selector);
        strategy.close(id, 0, 0, block.timestamp);
        vm.stopPrank();

        // Control follows the treasury's ownership.
        address next = makeAddr("nextMultisig");
        vm.prank(multisig);
        treasury.transferOwnership(next);
        vm.prank(next);
        treasury.acceptOwnership();
        vm.expectRevert(UniswapV4Strategy.NotManager.selector);
        vm.prank(multisig);
        strategy.close(id, 0, 0, block.timestamp);
        vm.prank(next);
        strategy.close(id, 0, 0, block.timestamp);
    }

    function test_OnlyTheTreasuryMovesPrincipalOrFees() public {
        vm.startPrank(multisig); // Not even the treasury's owner, directly.
        vm.expectRevert(UniswapV4Strategy.NotTreasury.selector);
        strategy.withdraw(address(kntq), 1);
        vm.expectRevert(UniswapV4Strategy.NotTreasury.selector);
        strategy.harvest(address(kntq));
        vm.expectRevert(UniswapV4Strategy.NotTreasury.selector);
        strategy.deposit(address(kntq), 1);
        vm.stopPrank();
    }

    function test_CloseRespectsMinimumAmounts() public {
        uint256 id = open(PRINCIPAL);
        vm.expectRevert();
        vm.prank(multisig);
        strategy.close(id, PRINCIPAL + 1, 0, block.timestamp);
    }

    function test_OpenRespectsMaximumAmounts() public {
        vm.expectRevert();
        vm.prank(multisig);
        strategy.open(pool, -6000, 6000, 1_000_000e18, 1e18, 1e18, block.timestamp);
    }

    function test_CloseUnknownPositionReverts() public {
        vm.expectRevert(UniswapV4Strategy.UnknownPosition.selector);
        vm.prank(multisig);
        strategy.close(12_345, 0, 0, block.timestamp);
    }

    /// However trades go, harvests pay exactly the pool's fees and never principal. The strategy
    /// is the pool's only liquidity, so it earns the whole 0.3% of each swap's input.
    function testFuzz_HarvestPaysExactlyTheFees(uint256 a, uint256 b, bool firstWay) public {
        uint256 id = open(PRINCIPAL / 2);
        open(PRINCIPAL / 4);
        a = bound(a, 1e15, 2000e18);
        b = bound(b, 1e15, 2000e18);
        swapPool(firstWay, a);
        swapPool(!firstWay, b);
        (uint256 in0, uint256 in1) = firstWay ? (a, b) : (b, a);

        uint256 kntqPrincipal = strategy.principal(address(kntq));
        vm.startPrank(multisig);
        treasury.harvest(address(strategy), address(kntq));
        assertEq(strategy.principal(address(kntq)), kntqPrincipal);
        strategy.close(id, 0, 0, block.timestamp);
        treasury.harvest(address(strategy), address(kntq));
        treasury.harvest(address(strategy), address(whype));
        vm.stopPrank();

        address c0 = Currency.unwrap(pool.currency0);
        address c1 = Currency.unwrap(pool.currency1);
        // Two positions, each rounding fees down by at most a wei.
        assertApproxEqAbs(treasury.income(c0), in0 * 3 / 1000, 4);
        assertApproxEqAbs(treasury.income(c1), in1 * 3 / 1000, 4);
        assertLe(treasury.income(c0), in0 * 3 / 1000 + 1);
        assertLe(treasury.income(c1), in1 * 3 / 1000 + 1);
        assertEq(strategy.fees(c0), 0);
        assertEq(strategy.fees(c1), 0);
    }
}

contract UniswapV4StrategyShidenFirstTest is UniswapV4StrategyTest {
    function kntqFirst() internal pure override returns (bool) {
        return false;
    }
}

contract UniswapV4StrategyKntqFirstTest is UniswapV4StrategyTest {
    function kntqFirst() internal pure override returns (bool) {
        return true;
    }
}
