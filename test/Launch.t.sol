// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {Test} from "forge-std/Test.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {BondDepository} from "src/BondDepository.sol";
import {Buyback} from "src/Buyback.sol";
import {FeeConfig, IVolatilePairHook} from "src/interfaces/IVolatilePairHook.sol";
import {ISwapRouter} from "src/interfaces/ISwapRouter.sol";
import {Launcher} from "src/Launcher.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";
import {Treasury} from "src/Treasury.sol";
import {Float} from "src/Float.sol";

/// @notice The whole protocol launched through Uniswap's unchanged VolatilePair hook, as the
/// deploy script will do it on Elysium. Shared by the tests of everything that uses the pool.
abstract contract LaunchWorld is Test {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    uint256 constant POOL_SHIDEN = 50_000_000e18;
    /// Launch at 0.001 KNTQ per Shiden: tick ln(0.001) / ln(1.0001), rounded to the spacing.
    int24 constant LAUNCH_TICK = 69_060;
    int24 constant SPACING = 60;
    /// Elysium blocks are about 0.18 s, so this is about 0.9 s.
    uint256 constant MAX_TEMP_FEE_BLOCK_GAP = 5;
    bytes32 constant DEFAULT_ADMIN_ROLE = 0x00;

    address multisig = makeAddr("multisig");
    address operator = makeAddr("operator");
    address team = makeAddr("team");
    address trader = makeAddr("trader");
    Shiden shiden;
    Shiden kntq;
    IPoolManager manager;
    IPositionManager lpm;
    PoolSwapTest router;
    IVolatilePairHook hook;
    Launcher launcher;
    address predictedLauncher;
    BondDepository bonds;
    ShidenNFT nft;
    Treasury treasury;
    Buyback buyback;
    Float float;
    PoolKey key;
    bool shidenIsZero;
    uint256 freeMoves; // Sells that left the launch range for empty space.
    uint24 highestFee; // Highest fee either side showed during the attack.

    function kntqFirst() internal pure virtual returns (bool);

    /// The settings the Launcher deploys with.
    function launchConfig() internal view returns (FeeConfig memory) {
        return launcher.launchConfig();
    }

    function setUp() public virtual {
        // Any plain 18-decimal ERC-20 stands in for KNTQ. Deploy order sets which is currency0.
        if (kntqFirst()) kntq = new Shiden(address(this));
        shiden = new Shiden(address(this));
        if (!kntqFirst()) kntq = new Shiden(address(this));
        shidenIsZero = address(shiden) < address(kntq);

        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
        IAllowanceTransfer permit2 = IAllowanceTransfer(new DeployPermit2().deployPermit2());
        lpm = IPositionManager(
            deployCode(
                "PositionManager.sol:PositionManager",
                abi.encode(manager, permit2, 100_000, address(0), address(0))
            )
        );
        router = new PoolSwapTest(manager);
        for (uint256 i; i < 2; i++) {
            address t = i == 0 ? address(shiden) : address(kntq);
            IERC20(t).approve(address(permit2), type(uint256).max);
            permit2.approve(t, address(lpm), type(uint160).max, type(uint48).max);
        }

        deployProtocol();
        deployHook();
        launch();

        assertTrue(kntq.transfer(trader, 10_000_000e18));
        vm.startPrank(trader);
        kntq.approve(address(router), type(uint256).max);
        shiden.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    /// Deploy order with addresses computed in advance, as the deploy script will do.
    function deployProtocol() internal {
        uint256 nonce = vm.getNonce(address(this));
        address predictedTreasury = vm.computeCreateAddress(address(this), nonce + 3);
        address predictedBuyback = vm.computeCreateAddress(address(this), nonce + 4);
        float = new Float(multisig);
        bonds = new BondDepository(multisig, shiden, IERC20(address(kntq)), predictedTreasury);
        nft = new ShidenNFT(multisig, shiden, IERC20(address(kntq)), address(bonds));
        treasury = new Treasury(
            multisig,
            shiden,
            IERC20(address(kntq)),
            nft,
            makeAddr("redemptionPool"),
            team,
            predictedBuyback,
            address(bonds),
            address(float),
            lpm,
            ISwapRouter(address(0))
        );
        buyback = new Buyback(multisig, operator, treasury, manager);
        assertEq(address(treasury), predictedTreasury);
        assertEq(address(buyback), predictedBuyback);
    }

    /// Mined proxy initialized in its constructor, as Uniswap's own deploy script does.
    function deployHook() internal {
        address implementation = deployCode(
            "VolatilePairHook.sol:VolatilePairHook", abi.encode(manager, MAX_TEMP_FEE_BLOCK_GAP)
        );
        // As on a real chain, the proxy and the Shiden approval each use one nonce before the
        // Launcher is created, so its address is known in advance.
        predictedLauncher = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 2);
        bytes memory init = abi.encodeCall(
            IVolatilePairHook.initialize, (predictedLauncher, predictedLauncher, multisig)
        );
        bytes memory args = abi.encode(implementation, init);
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_INITIALIZE_FLAG
            | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG;
        (address mined, bytes32 salt) =
            HookMiner.find(address(this), flags, type(ERC1967Proxy).creationCode, args);
        hook = IVolatilePairHook(address(new ERC1967Proxy{salt: salt}(implementation, init)));
        assertEq(address(hook), mined);
    }

    /// Launches through the same Launcher the deploy script uses: pool, launch position and
    /// role renouncing in one transaction.
    function launch() internal {
        shiden.approve(predictedLauncher, POOL_SHIDEN);
        uint256 kntqBefore = kntq.balanceOf(address(this));
        launcher = new Launcher(hook, treasury, -LAUNCH_TICK);
        assertEq(launcher.LAUNCH_SHIDEN(), POOL_SHIDEN);
        assertEq(address(launcher), predictedLauncher);
        assertEq(kntq.balanceOf(address(this)), kntqBefore); // One-sided: no KNTQ went in.
        assertEq(launcher.TICK_SPACING(), SPACING);
        (Currency c0, Currency c1) = shidenIsZero
            ? (Currency.wrap(address(shiden)), Currency.wrap(address(kntq)))
            : (Currency.wrap(address(kntq)), Currency.wrap(address(shiden)));
        key = PoolKey(c0, c1, LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(address(hook)));
        uint256 positionId = launcher.positionId();
        vm.prank(multisig);
        treasury.setLaunchPosition(positionId);
    }

    /// A trader's exact-input swap. Buying Shiden pays KNTQ.
    function swap(bool buyShiden, uint256 amountIn) internal {
        bool zeroForOne = buyShiden != shidenIsZero;
        vm.prank(trader);
        router.swap(
            key,
            SwapParams(
                zeroForOne,
                -int256(amountIn),
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    /// Fee a buy and a sell of Shiden would pay now, in millionths.
    function fees() internal view returns (uint24 buyFee, uint24 sellFee) {
        (uint24 zeroForOne, uint24 oneForZero) = hook.getFee(key);
        (buyFee, sellFee) = shidenIsZero ? (oneForZero, zeroForOne) : (zeroForOne, oneForZero);
    }
}

abstract contract LaunchTest is LaunchWorld {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    function test_LaunchStartsAtOnePercentEachSide() public view {
        (uint24 buyFee, uint24 sellFee) = fees();
        assertEq(buyFee, 10_000);
        assertEq(sellFee, 10_000);
    }

    function test_TradingFeesReachEverySplitThroughTheHook() public {
        swap(true, 100_000e18);
        treasury.collectTradingFees();

        uint256 total = kntq.balanceOf(address(bonds)) + kntq.balanceOf(address(float))
            + kntq.balanceOf(team) + kntq.balanceOf(address(buyback))
            + kntq.balanceOf(makeAddr("redemptionPool")) + kntq.balanceOf(address(nft));
        assertApproxEqRel(total, 1000e18, 0.001e18); // 1% of 100,000 KNTQ.
        assertEq(kntq.balanceOf(address(bonds)), total / 20); // Rebate pot.
        assertEq(kntq.balanceOf(address(float)), total / 20);
        assertEq(bonds.rebatePot(), total / 20);
    }

    function test_ShidenFeesReachTheFloatAndInventory() public {
        swap(true, 100_000e18);
        uint256 bought = shiden.balanceOf(trader);
        swap(false, bought / 2);
        uint256 supply = shiden.totalSupply();
        treasury.collectTradingFees();

        uint256 burned = supply - shiden.totalSupply();
        uint256 shidenFees =
            burned + shiden.balanceOf(address(float)) + shiden.balanceOf(address(bonds));
        assertApproxEqRel(shidenFees, bought / 200, 0.001e18); // 1% of what was sold.
        assertEq(shiden.balanceOf(address(float)), shidenFees / 10);
        assertGe(burned, shiden.balanceOf(address(bonds)));
    }

    function test_NoBidsBelowLaunch() public {
        // At launch there is no KNTQ in the pool: selling Shiden gets nothing.
        assertTrue(shiden.transfer(trader, 1000e18));
        uint256 before = kntq.balanceOf(trader);
        swap(false, 1000e18);
        assertEq(kntq.balanceOf(trader), before);
    }

    /// Audit finding L-01. Below launch the pool is empty, so a dust sell moves the price to the
    /// edge of the range for free, and a dust buy walks it back. The hook scores both as huge moves.
    function dustAttack() internal {
        assertTrue(shiden.transfer(trader, 10e18));
        uint256 kntqBefore = kntq.balanceOf(trader);
        for (uint256 i; i < 10; i++) {
            vm.roll(block.number + 1);
            swap(false, 1e18);
            (, int24 tick,,) = manager.getSlot0(key.toId());
            if (shidenIsZero ? tick < -LAUNCH_TICK - 1000 : tick > LAUNCH_TICK + 1000) freeMoves++;
            noteHighestFee();
            vm.roll(block.number + 1);
            noteHighestFee();
            swap(true, 1);
            noteHighestFee();
        }
        assertEq(freeMoves, 10);
        // The attacker paid 1 wei of KNTQ per round and got nothing for the Shiden it sold.
        assertEq(kntqBefore - kntq.balanceOf(trader), 10);
    }

    function noteHighestFee() internal {
        (uint24 buyFee, uint24 sellFee) = fees();
        if (buyFee > highestFee) highestFee = buyFee;
        if (sellFee > highestFee) highestFee = sellFee;
    }

    /// With the launch settings the attack can raise the fees but never push a side past 3%.
    function test_DustAttackCannotPushFeesAboveTheCap() public {
        dustAttack();
        assertLe(highestFee, 30_000);
    }

    /// With Uniswap's ETH/USDC backrun capture switched on, the same dust pushes a side's fee past
    /// 99%, so real trades fail their slippage limits. This is why the launch settings leave it off.
    function test_BackrunCaptureLetsDustFreezeTrading() public {
        FeeConfig memory config = launchConfig();
        config.backrunCaptureFractionE6 = 500_000;
        config.backrunThresholdE6 = 500;
        vm.prank(multisig);
        hook.updateFeeConfig(key.toId(), config);

        dustAttack();
        assertGt(highestFee, 990_000);
    }

    /// A big buy: the next buyer in the same block pays the lean plus the fade, at most 3%.
    /// From the next block the fade is gone and only the lean remains, at most 2%.
    function test_ChasingAMoveInItsBlockCostsAtMostThreePercent() public {
        swap(true, 1_000_000e18);
        (uint24 buyFee, uint24 sellFee) = fees();
        assertEq(buyFee, 20_000); // 1% resting + 1% fade cap, the lean starts next block.
        assertEq(sellFee, 10_000);

        for (uint256 i; i < 10; i++) {
            vm.roll(block.number + 1);
            (buyFee, sellFee) = fees();
            assertLe(buyFee, 20_000);
            assertEq(buyFee + sellFee, 20_000); // Leaning shifts the fee, never adds to it.
            swap(true, 100_000e18);
            (buyFee,) = fees();
            assertLe(buyFee, 30_000);
        }
        assertEq(buyFee, 30_000); // Fully leaned, plus the fade.
    }

    function test_BuybackWorksThroughTheHook() public {
        swap(true, 100_000e18); // Buying with 100,000 KNTQ moves the price, so the pool has depth.
        assertTrue(kntq.transfer(address(buyback), 1000e18));
        uint256 supply = shiden.totalSupply();
        vm.prank(operator);
        uint256 out = buyback.buy(100e18, 0); // 0.1% of the pool's KNTQ, under the 2% cap.
        assertGt(out, 0);
        assertEq(supply - shiden.totalSupply(), out - out / 2);
        assertEq(shiden.balanceOf(address(bonds)), out / 2); // Inventory.
        assertEq(kntq.balanceOf(address(buyback)), 900e18);
    }

    function test_BondBuyersGetRebatesFromTradingFees() public {
        swap(true, 100_000e18);
        treasury.collectTradingFees();
        uint256 pot = bonds.rebatePot();
        assertGt(pot, 0);

        assertTrue(shiden.transfer(address(bonds), 1_000_000e18));
        vm.prank(multisig);
        bonds.openMarket(address(kntq), 1_250_000e18, 0.001e18);
        vm.startPrank(trader);
        kntq.approve(address(bonds), type(uint256).max);
        (uint256 id,, uint256 rebate) = bonds.buy(address(kntq), 125_000e18, type(uint256).max);
        vm.stopPrank();
        assertEq(rebate, pot / 10);
        skip(5 days);
        uint256 before = kntq.balanceOf(trader);
        bonds.claim(id);
        assertEq(kntq.balanceOf(trader) - before, rebate);
    }

    function test_HookCanNeverBeUpgradedOrGetNewPools() public {
        assertFalse(hook.hasRole(DEFAULT_ADMIN_ROLE, address(launcher)));
        assertFalse(hook.hasRole(hook.POOL_INITIALIZER_ROLE(), address(launcher)));

        address other = deployCode("VolatilePairHook.sol:VolatilePairHook", abi.encode(manager, 1));
        FeeConfig memory config = launchConfig();
        for (uint256 i; i < 3; i++) {
            address who = i == 0 ? address(this) : i == 1 ? multisig : trader;
            vm.startPrank(who);
            vm.expectRevert();
            hook.upgradeToAndCall(other, "");
            vm.expectRevert();
            hook.grantRole(DEFAULT_ADMIN_ROLE, who);
            vm.expectRevert();
            hook.initializePool(
                PoolKey(
                    key.currency0,
                    key.currency1,
                    LPFeeLibrary.DYNAMIC_FEE_FLAG,
                    10,
                    IHooks(address(hook))
                ),
                TickMath.getSqrtPriceAtTick(0),
                config
            );
            vm.stopPrank();
        }
    }

    function test_OnlyTheMultisigTunesFees() public {
        FeeConfig memory config = launchConfig();
        config.restingSpreadE6 = 16_000;
        config.maxSkewE6 = 12_000;
        vm.expectRevert();
        vm.prank(trader);
        hook.updateFeeConfig(key.toId(), config);

        vm.prank(multisig);
        hook.updateFeeConfig(key.toId(), config);
        (uint24 buyFee,) = fees();
        assertEq(buyFee, 8000);
    }
}

contract LaunchShidenFirstTest is LaunchTest {
    function kntqFirst() internal pure override returns (bool) {
        return false;
    }
}

contract LaunchKntqFirstTest is LaunchTest {
    function kntqFirst() internal pure override returns (bool) {
        return true;
    }
}
