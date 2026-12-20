// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {stdError} from "forge-std/StdError.sol";
import {Test} from "forge-std/Test.sol";
import {PositionConfig} from "@uniswap/v4-periphery/test/shared/PositionConfig.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {ISwapRouter} from "src/interfaces/ISwapRouter.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";
import {Treasury} from "src/Treasury.sol";

uint256 constant SUPPLY = 100_000_000e18;

/// Keeps principal and earnings apart, so tests can tell exactly what the treasury sent back.
contract MockStrategy {
    mapping(address asset => uint256) public principal;
    mapping(address asset => uint256) public earned;

    function earn(address asset, uint256 amount) external {
        earned[asset] += amount; // The test funds this contract with `amount` first.
    }

    function deposit(address asset, uint256 amount) external {
        principal[asset] += amount;
    }

    function withdraw(address asset, uint256 amount) external {
        principal[asset] -= amount;
        IERC20(asset).transfer(msg.sender, amount);
    }

    function harvest(address asset) external {
        uint256 amount = earned[asset];
        earned[asset] = 0;
        IERC20(asset).transfer(msg.sender, amount);
    }
}

/// Swaps at a fixed 2 KNTQ per input token. With `shortchange` set it pays half and ignores
/// the minimum, standing in for a router that misbehaves.
contract MockRouter is ISwapRouter {
    bool public shortchange;

    function setShortchange(bool value) external {
        shortchange = value;
    }

    function exactInput(ExactInputParams calldata params) external payable returns (uint256 out) {
        bytes calldata path = params.path;
        IERC20 tokenIn = IERC20(address(bytes20(path[:20])));
        IERC20 tokenOut = IERC20(address(bytes20(path[path.length - 20:])));
        tokenIn.transferFrom(msg.sender, address(this), params.amountIn);
        out = shortchange ? params.amountIn : params.amountIn * 2;
        if (!shortchange) require(out >= params.amountOutMinimum, "min");
        tokenOut.transfer(params.recipient, out);
    }
}

contract TreasuryTest is Test {
    uint160 constant SQRT_PRICE_1_1 = 2 ** 96;
    address multisig = makeAddr("multisig");
    address redemptionPool = makeAddr("redemptionPool");
    address team = makeAddr("team");
    address buyback = makeAddr("buyback");
    address inventory = makeAddr("inventory");
    address float = makeAddr("float");

    Shiden shiden = new Shiden(address(this));
    Shiden kntq = new Shiden(address(this)); // Any plain 18-decimal ERC-20 stands in for KNTQ.
    Shiden usdc = new Shiden(address(this)); // A bonded asset other than KNTQ.
    ShidenNFT nft = new ShidenNFT(makeAddr("multisig"), shiden, IERC20(address(kntq)), inventory);
    MockRouter router = new MockRouter();
    MockStrategy strategy = new MockStrategy();
    Treasury treasury;
    PoolKey launchKey;
    uint256 positionId;
    IPoolManager manager;
    IAllowanceTransfer permit2;
    IPositionManager lpm;
    PoolSwapTest swapRouter;
    Currency currency0;
    Currency currency1;

    function setUp() public {
        // Uniswap's PoolManager and PositionManager are pinned to Solidity 0.8.26, so they are
        // deployed from their own build artifacts rather than imported.
        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
        permit2 = IAllowanceTransfer(new DeployPermit2().deployPermit2());
        lpm = IPositionManager(
            deployCode(
                "PositionManager.sol:PositionManager",
                abi.encode(manager, permit2, 100_000, address(0), address(0))
            )
        );
        swapRouter = new PoolSwapTest(manager);
        (currency0, currency1) = address(shiden) < address(kntq)
            ? (Currency.wrap(address(shiden)), Currency.wrap(address(kntq)))
            : (Currency.wrap(address(kntq)), Currency.wrap(address(shiden)));
        approvePosmCurrency(currency0);
        approvePosmCurrency(currency1);
        IERC20(address(shiden)).approve(address(swapRouter), type(uint256).max);
        IERC20(address(kntq)).approve(address(swapRouter), type(uint256).max);

        treasury = new Treasury(
            multisig,
            shiden,
            IERC20(address(kntq)),
            nft,
            redemptionPool,
            team,
            buyback,
            inventory,
            float,
            lpm,
            router
        );

        launchKey = PoolKey(currency0, currency1, 3000, 60, IHooks(address(0)));
        manager.initialize(launchKey, SQRT_PRICE_1_1);
        positionId = lpm.nextTokenId();
        mint(PositionConfig(launchKey, -6000, 6000), 1_000_000e18, address(treasury), "");
        vm.prank(multisig);
        treasury.setLaunchPosition(positionId);

        assertTrue(kntq.transfer(address(router), 10_000_000e18));
    }

    function approvePosmCurrency(Currency currency) internal {
        IERC20(Currency.unwrap(currency)).approve(address(permit2), type(uint256).max);
        permit2.approve(
            Currency.unwrap(currency), address(lpm), type(uint160).max, type(uint48).max
        );
    }

    function mint(PositionConfig memory config, uint256 liquidity, address owner, bytes memory)
        internal
    {
        bytes memory actions =
            abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            config.poolKey,
            config.tickLower,
            config.tickUpper,
            liquidity,
            type(uint128).max,
            type(uint128).max,
            owner,
            ""
        );
        params[1] = abi.encode(config.poolKey.currency0, config.poolKey.currency1);
        lpm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
    }

    function swap(PoolKey memory poolKey, bool zeroForOne, int256 amountSpecified, bytes memory)
        internal
    {
        swapRouter.swap(
            poolKey,
            SwapParams(
                zeroForOne,
                amountSpecified,
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    function trade(uint256 shidenIn, uint256 kntqIn) internal {
        bool shidenIsZero = Currency.unwrap(currency0) == address(shiden);
        if (shidenIn > 0) swap(launchKey, shidenIsZero, -int256(shidenIn), "");
        if (kntqIn > 0) swap(launchKey, !shidenIsZero, -int256(kntqIn), "");
    }

    function approveLive(address target) internal {
        vm.prank(multisig);
        treasury.approveStrategy(target);
        skip(24 hours);
    }

    /// Sends `amount` of bond proceeds to the treasury, as the bond depository would.
    function bond(Shiden asset, uint256 amount) internal {
        assertTrue(asset.transfer(address(treasury), amount));
    }

    function earnIncome(Shiden asset, uint256 amount) internal {
        assertTrue(asset.transfer(address(strategy), amount));
        strategy.earn(address(asset), amount);
        vm.prank(multisig);
        treasury.harvest(address(strategy), address(asset));
    }

    function pathTo(address tokenIn, address tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(tokenIn, uint24(3000), tokenOut);
    }

    // Launch position

    function test_SetLaunchPositionOnlyOnce() public {
        vm.expectRevert(Treasury.PositionAlreadySet.selector);
        vm.prank(multisig);
        treasury.setLaunchPosition(positionId);
    }

    function test_SetLaunchPositionOnlyByOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, team));
        vm.prank(team);
        treasury.setLaunchPosition(positionId);
    }

    function test_SetLaunchPositionNeedsAPositionItOwns() public {
        Treasury fresh = newTreasury();
        uint256 notOwned = lpm.nextTokenId();
        mint(PositionConfig(launchKey, -600, 600), 1e18, address(this), "");
        vm.expectRevert(Treasury.WrongPosition.selector);
        vm.prank(multisig);
        fresh.setLaunchPosition(notOwned);
    }

    function test_SetLaunchPositionNeedsTheShidenKntqPool() public {
        Treasury fresh = newTreasury();
        PoolKey memory otherKey = PoolKey(currency0, currency1, 500, 10, IHooks(address(0)));
        manager.initialize(otherKey, SQRT_PRICE_1_1);
        uint256 shidenKntq = lpm.nextTokenId();
        mint(PositionConfig(otherKey, -600, 600), 1e18, address(fresh), "");
        vm.prank(multisig);
        fresh.setLaunchPosition(shidenKntq); // A Shiden/KNTQ pool, any fee tier, is accepted.

        (Currency usdc0, Currency usdc1) = address(usdc) < address(kntq)
            ? (Currency.wrap(address(usdc)), Currency.wrap(address(kntq)))
            : (Currency.wrap(address(kntq)), Currency.wrap(address(usdc)));
        PoolKey memory wrongKey = PoolKey(usdc0, usdc1, 3000, 60, IHooks(address(0)));
        manager.initialize(wrongKey, SQRT_PRICE_1_1);
        approvePosmCurrency(Currency.wrap(address(usdc)));
        Treasury another = newTreasury();
        uint256 wrongPool = lpm.nextTokenId();
        mint(PositionConfig(wrongKey, -600, 600), 1e18, address(another), "");
        vm.expectRevert(Treasury.WrongPosition.selector);
        vm.prank(multisig);
        another.setLaunchPosition(wrongPool);
    }

    // Trading fees

    function testFuzz_TradingFeesSplit(uint256 shidenIn, uint256 kntqIn) public {
        shidenIn = bound(shidenIn, 0, 100_000e18);
        kntqIn = bound(kntqIn, 1e18, 100_000e18);
        // KNTQ principal, unsplit KNTQ income and stray Shiden must all be left untouched.
        bond(kntq, 5000e18);
        approveLive(address(strategy));
        earnIncome(kntq, 700e18);
        bond(shiden, 300e18);
        trade(shidenIn, kntqIn);
        uint256 supplyBefore = shiden.totalSupply();
        uint128 liquidityBefore = lpm.getPositionLiquidity(positionId);

        vm.prank(makeAddr("anyone"));
        treasury.collectTradingFees();

        uint256 fees = kntq.balanceOf(inventory) + kntq.balanceOf(float) + kntq.balanceOf(team)
            + kntq.balanceOf(buyback) + kntq.balanceOf(redemptionPool)
            + kntq.balanceOf(address(nft));
        assertApproxEqAbs(fees, kntqIn * 3 / 1000, 2); // The pool's 0.3% fee.
        // 5% rebates and 5% float off the top, then 72 / 8 / 10 / 10 of the rest.
        assertEq(kntq.balanceOf(inventory), fees / 20);
        assertEq(kntq.balanceOf(float), fees / 20);
        uint256 rest = fees - 2 * (fees / 20);
        assertEq(kntq.balanceOf(team), rest / 10);
        assertEq(kntq.balanceOf(buyback), rest / 10);
        assertEq(kntq.balanceOf(redemptionPool), rest * 8 / 100);
        assertEq(kntq.balanceOf(address(nft)), rest - 2 * (rest / 10) - rest * 8 / 100);
        assertEq(kntq.balanceOf(address(treasury)), 5700e18);
        assertEq(treasury.income(address(kntq)), 700e18);

        // Shiden: 10% to the float, then half destroyed (rounded up) and half to Inventory.
        uint256 burned = supplyBefore - shiden.totalSupply();
        uint256 shidenFees = burned + shiden.balanceOf(inventory) + shiden.balanceOf(float);
        assertApproxEqAbs(shidenFees, shidenIn * 3 / 1000, 2);
        assertEq(shiden.balanceOf(float), shidenFees / 10);
        assertEq(shiden.balanceOf(inventory), (shidenFees - shidenFees / 10) / 2);
        assertGe(burned, shiden.balanceOf(inventory));
        assertEq(shiden.balanceOf(address(treasury)), 300e18);

        // Rule 10: collecting fees never removes liquidity.
        assertEq(lpm.getPositionLiquidity(positionId), liquidityBefore);
    }

    function test_CollectingTwiceFindsNoNewFees() public {
        trade(1000e18, 1000e18);
        treasury.collectTradingFees();
        uint256 teamBalance = kntq.balanceOf(team);
        treasury.collectTradingFees();
        assertEq(kntq.balanceOf(team), teamBalance);
    }

    function test_CollectBeforeLaunchPositionIsSetReverts() public {
        Treasury fresh = newTreasury();
        vm.expectRevert();
        fresh.collectTradingFees();
    }

    // Strategies

    function test_StrategyGoesLiveAfter24Hours() public {
        bond(usdc, 1000e18);
        vm.prank(multisig);
        treasury.approveStrategy(address(strategy));

        skip(24 hours - 1);
        vm.expectRevert(Treasury.StrategyNotLive.selector);
        vm.prank(multisig);
        treasury.deposit(address(strategy), address(usdc), 1000e18);

        skip(1);
        vm.prank(multisig);
        treasury.deposit(address(strategy), address(usdc), 1000e18);
        assertEq(strategy.principal(address(usdc)), 1000e18);
        assertEq(usdc.balanceOf(address(strategy)), 1000e18);
    }

    function test_UnknownStrategyTakesNothing() public {
        bond(usdc, 1000e18);
        vm.startPrank(multisig);
        vm.expectRevert(Treasury.StrategyNotLive.selector);
        treasury.deposit(address(strategy), address(usdc), 1);
        vm.expectRevert(Treasury.UnknownStrategy.selector);
        treasury.withdraw(address(strategy), address(usdc), 1);
        vm.expectRevert(Treasury.UnknownStrategy.selector);
        treasury.harvest(address(strategy), address(usdc));
        vm.expectRevert(Treasury.UnknownStrategy.selector);
        treasury.removeStrategy(address(strategy));
        vm.stopPrank();
    }

    function test_RemovedStrategyCanBeEmptiedButNotFilled() public {
        bond(usdc, 1000e18);
        approveLive(address(strategy));
        vm.startPrank(multisig);
        treasury.deposit(address(strategy), address(usdc), 600e18);
        treasury.removeStrategy(address(strategy));

        vm.expectRevert(Treasury.StrategyNotLive.selector);
        treasury.deposit(address(strategy), address(usdc), 1);

        treasury.withdraw(address(strategy), address(usdc), 600e18);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(treasury)), 1000e18);
    }

    function test_RemovedStrategyCanBeApprovedAgainAfter24Hours() public {
        bond(usdc, 1000e18);
        approveLive(address(strategy));
        vm.startPrank(multisig);
        treasury.removeStrategy(address(strategy));
        treasury.approveStrategy(address(strategy));
        vm.expectRevert(Treasury.StrategyNotLive.selector);
        treasury.deposit(address(strategy), address(usdc), 1);
        skip(24 hours);
        treasury.deposit(address(strategy), address(usdc), 1);
        vm.stopPrank();
    }

    function test_OwnershipCannotBeRenounced() public {
        vm.expectRevert(Treasury.RenounceDisabled.selector);
        vm.prank(multisig);
        treasury.renounceOwnership();
        assertEq(treasury.owner(), multisig);
    }

    function test_OwnershipTransfersInTwoSteps() public {
        address newSafe = makeAddr("newSafe");
        vm.prank(multisig);
        treasury.transferOwnership(newSafe);
        assertEq(treasury.owner(), multisig);
        vm.prank(newSafe);
        treasury.acceptOwnership();
        assertEq(treasury.owner(), newSafe);
    }

    function test_OnlyOwnerManagesStrategies() public {
        bytes memory unauthorized =
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, team);
        vm.startPrank(team);
        vm.expectRevert(unauthorized);
        treasury.approveStrategy(address(strategy));
        vm.expectRevert(unauthorized);
        treasury.removeStrategy(address(strategy));
        vm.expectRevert(unauthorized);
        treasury.deposit(address(strategy), address(usdc), 1);
        vm.expectRevert(unauthorized);
        treasury.withdraw(address(strategy), address(usdc), 1);
        vm.expectRevert(unauthorized);
        treasury.harvest(address(strategy), address(usdc));
        vm.expectRevert(unauthorized);
        treasury.splitIncome(address(kntq), 0, "", 0);
        vm.stopPrank();
    }

    function testFuzz_HarvestRecordsOnlyWhatWasEarned(uint256 principal, uint256 earned) public {
        principal = bound(principal, 0, 1_000_000e18);
        earned = bound(earned, 0, 1_000_000e18);
        bond(usdc, principal);
        approveLive(address(strategy));
        vm.prank(multisig);
        treasury.deposit(address(strategy), address(usdc), principal);

        earnIncome(usdc, earned);

        assertEq(treasury.income(address(usdc)), earned);
        assertEq(strategy.principal(address(usdc)), principal);
    }

    function testFuzz_IncomeCanNeverBeDepositedAsPrincipal(uint256 principal, uint256 earned)
        public
    {
        principal = bound(principal, 0, 1_000_000e18);
        earned = bound(earned, 1, 1_000_000e18);
        bond(usdc, principal);
        approveLive(address(strategy));
        earnIncome(usdc, earned);

        vm.expectRevert(Treasury.NotPrincipal.selector);
        vm.prank(multisig);
        treasury.deposit(address(strategy), address(usdc), principal + 1);

        vm.prank(multisig);
        treasury.deposit(address(strategy), address(usdc), principal);
    }

    // Strategy income

    function testFuzz_KntqIncomeSplits90_10(uint256 earned, uint256 principal) public {
        earned = bound(earned, 0, 1_000_000e18);
        principal = bound(principal, 0, 1_000_000e18);
        bond(kntq, principal); // KNTQ principal must stay untouched.
        approveLive(address(strategy));
        earnIncome(kntq, earned);

        vm.prank(multisig);
        treasury.splitIncome(address(kntq), earned, "", 0);

        assertEq(kntq.balanceOf(redemptionPool), earned / 10);
        assertEq(kntq.balanceOf(address(nft)), earned - earned / 10);
        assertEq(kntq.balanceOf(address(treasury)), principal);
        // Rule 9: strategy income never reaches the team or the buyback.
        assertEq(kntq.balanceOf(team), 0);
        assertEq(kntq.balanceOf(buyback), 0);
    }

    function testFuzz_OtherIncomeIsSwappedToKntqThenSplit(uint256 earned, uint256 principal)
        public
    {
        earned = bound(earned, 1, 1_000_000e18);
        principal = bound(principal, 0, 1_000_000e18);
        bond(usdc, principal);
        approveLive(address(strategy));
        earnIncome(usdc, earned);

        vm.prank(multisig);
        treasury.splitIncome(
            address(usdc), earned, pathTo(address(usdc), address(kntq)), earned * 2
        );

        uint256 received = earned * 2;
        assertEq(kntq.balanceOf(redemptionPool), received / 10);
        assertEq(kntq.balanceOf(address(nft)), received - received / 10);
        assertEq(treasury.income(address(usdc)), 0);
        assertEq(usdc.balanceOf(address(treasury)), principal);
        assertEq(kntq.balanceOf(team), 0);
        assertEq(kntq.balanceOf(buyback), 0);
        assertEq(usdc.allowance(address(treasury), address(router)), 0);
    }

    function test_SplitIncomeCannotSpendPrincipal() public {
        bond(usdc, 1000e18);
        approveLive(address(strategy));
        earnIncome(usdc, 10e18);
        bytes memory path = pathTo(address(usdc), address(kntq));
        vm.expectRevert(stdError.arithmeticError);
        vm.prank(multisig);
        treasury.splitIncome(address(usdc), 10e18 + 1, path, 0);
    }

    function test_SplitIncomeRejectsAPathNotFromAssetToKntq() public {
        approveLive(address(strategy));
        earnIncome(usdc, 10e18);
        vm.startPrank(multisig);
        vm.expectRevert(Treasury.BadPath.selector);
        treasury.splitIncome(address(usdc), 1e18, pathTo(address(shiden), address(kntq)), 0);
        vm.expectRevert(Treasury.BadPath.selector);
        treasury.splitIncome(address(usdc), 1e18, pathTo(address(usdc), address(shiden)), 0);
        vm.expectRevert(Treasury.BadPath.selector);
        treasury.splitIncome(address(usdc), 1e18, abi.encodePacked(address(usdc)), 0);
        vm.stopPrank();
    }

    function test_SplitIncomeChecksTheMinimumItself() public {
        approveLive(address(strategy));
        earnIncome(usdc, 10e18);
        router.setShortchange(true);
        bytes memory path = pathTo(address(usdc), address(kntq));
        vm.expectRevert(Treasury.TooLittleOut.selector);
        vm.prank(multisig);
        treasury.splitIncome(address(usdc), 10e18, path, 20e18);
    }

    function newTreasury() internal returns (Treasury) {
        return new Treasury(
            multisig,
            shiden,
            IERC20(address(kntq)),
            nft,
            redemptionPool,
            team,
            buyback,
            inventory,
            float,
            lpm,
            router
        );
    }
}

/// @notice Random bonds, deposits, withdrawals, earnings, harvests and splits across two assets.
contract TreasuryHandler is Test {
    Shiden public kntq = new Shiden(address(this));
    Shiden public usdc = new Shiden(address(this));
    Shiden public shiden = new Shiden(address(this));
    address public inventory = makeAddr("inventory");
    address public float = makeAddr("float");
    ShidenNFT public nft =
        new ShidenNFT(makeAddr("multisig"), shiden, IERC20(address(kntq)), inventory);
    MockRouter public router = new MockRouter();
    MockStrategy public strategy = new MockStrategy();
    address public multisig = makeAddr("multisig");
    address public team = makeAddr("team");
    address public buyback = makeAddr("buyback");
    Treasury public treasury;

    mapping(address asset => uint256) public principalIn;
    mapping(address asset => uint256) public incomeIn;

    constructor() {
        treasury = new Treasury(
            multisig,
            shiden,
            IERC20(address(kntq)),
            nft,
            makeAddr("redemptionPool"),
            team,
            buyback,
            inventory,
            float,
            IPositionManager(address(0)),
            router
        );
        vm.prank(multisig);
        treasury.approveStrategy(address(strategy));
        skip(24 hours);
        assertTrue(kntq.transfer(address(router), SUPPLY / 2));
    }

    function asset(uint256 seed) public view returns (Shiden) {
        return seed % 2 == 0 ? kntq : usdc;
    }

    function bond(uint256 seed, uint256 amount) external {
        Shiden token = asset(seed);
        amount = bound(amount, 0, 1_000_000e18);
        assertTrue(token.transfer(address(treasury), amount));
        principalIn[address(token)] += amount;
    }

    function deposit(uint256 seed, uint256 amount) external {
        Shiden token = asset(seed);
        uint256 free = token.balanceOf(address(treasury)) - treasury.income(address(token));
        amount = bound(amount, 0, free);
        vm.prank(multisig);
        treasury.deposit(address(strategy), address(token), amount);
    }

    function withdraw(uint256 seed, uint256 amount) external {
        Shiden token = asset(seed);
        amount = bound(amount, 0, strategy.principal(address(token)));
        vm.prank(multisig);
        treasury.withdraw(address(strategy), address(token), amount);
    }

    function earn(uint256 seed, uint256 amount) external {
        Shiden token = asset(seed);
        amount = bound(amount, 0, 10_000e18);
        assertTrue(token.transfer(address(strategy), amount));
        strategy.earn(address(token), amount);
    }

    function harvest(uint256 seed) external {
        Shiden token = asset(seed);
        incomeIn[address(token)] += strategy.earned(address(token));
        vm.prank(multisig);
        treasury.harvest(address(strategy), address(token));
    }

    function split(uint256 seed, uint256 amount) external {
        Shiden token = asset(seed);
        amount = bound(amount, 0, treasury.income(address(token)));
        bytes memory path = abi.encodePacked(address(token), uint24(3000), address(kntq));
        vm.prank(multisig);
        treasury.splitIncome(address(token), amount, path, 0);
    }
}

contract TreasuryInvariantTest is Test {
    TreasuryHandler handler = new TreasuryHandler();
    Treasury treasury = handler.treasury();
    MockStrategy strategy = handler.strategy();

    function setUp() public {
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](6);
        actions[0] = handler.bond.selector;
        actions[1] = handler.deposit.selector;
        actions[2] = handler.withdraw.selector;
        actions[3] = handler.earn.selector;
        actions[4] = handler.harvest.selector;
        actions[5] = handler.split.selector;
        targetSelector(FuzzSelector(address(handler), actions));
    }

    /// Rule 8: every unit of principal is still in the treasury or a strategy.
    function invariant_PrincipalIsNeverDistributed() public view {
        for (uint256 i; i < 2; i++) {
            Shiden token = handler.asset(i);
            uint256 held = token.balanceOf(address(treasury)) - treasury.income(address(token))
                + strategy.principal(address(token));
            assertEq(held, handler.principalIn(address(token)));
        }
    }

    /// Only harvested income is ever split, and never more than was harvested.
    function invariant_SplitNeverExceedsHarvested() public view {
        for (uint256 i; i < 2; i++) {
            Shiden token = handler.asset(i);
            assertLe(treasury.income(address(token)), handler.incomeIn(address(token)));
        }
    }

    /// Rule 9: strategy income never reaches the team, buyback, rebate pot or float.
    function invariant_StrategyIncomeOnlyReachesStakersAndRedemptions() public view {
        assertEq(handler.kntq().balanceOf(handler.team()), 0);
        assertEq(handler.kntq().balanceOf(handler.buyback()), 0);
        assertEq(handler.kntq().balanceOf(handler.inventory()), 0);
        assertEq(handler.kntq().balanceOf(handler.float()), 0);
    }
}
