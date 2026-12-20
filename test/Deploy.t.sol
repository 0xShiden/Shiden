// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Test} from "forge-std/Test.sol";
import {Deploy} from "script/Deploy.s.sol";

/// @notice Runs the real deploy script against a copy of Elysium, then the multisig's
/// follow-up batch and a real buy. Needs the network, so it runs only with FORK_TESTS=true.
abstract contract DeployTest is Test {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    IPoolManager constant POOL_MANAGER = IPoolManager(0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1);
    IERC20 constant KNTQ = IERC20(0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0);
    address constant MULTISIG = 0x434B9F472B3Bb57Af9186Bdce39eaFFa7e97f5Dc;
    address team = makeAddr("team");
    address operator = makeAddr("operator");

    function shidenFirst() internal pure virtual returns (bool);

    function test_DeploysLaunchesAndTrades() public {
        if (!vm.envOr("FORK_TESTS", false)) vm.skip(true);
        vm.createSelectFork("elysium");
        // Shiden's address comes from the deployer's nonce. Pick one for this token order.
        address deployer = DEFAULT_SENDER;
        uint64 nonce = vm.getNonce(deployer);
        while ((vm.computeCreateAddress(deployer, nonce) < address(KNTQ)) != shidenFirst()) {
            nonce++;
        }
        vm.setNonce(deployer, nonce);
        vm.setEnv("MULTISIG", vm.toString(MULTISIG));
        vm.setEnv("TEAM", vm.toString(team));
        vm.setEnv("OPERATOR", vm.toString(operator));
        vm.setEnv("LAUNCH_PRICE", "1000000000000000"); // 0.001 KNTQ per Shiden.

        Deploy script = new Deploy();
        Deploy.Deployment memory d = script.run(); // Reverts unless every check passes.

        // The pool opened at the launch price, rounded down to the spacing.
        bool shidenIsZero = address(d.shiden) < address(KNTQ);
        assertEq(shidenIsZero, shidenFirst());
        int24 tick = script.priceTick(0.001e18);
        assertEq(tick, -69_120);
        PoolKey memory key = PoolKey(
            Currency.wrap(shidenIsZero ? address(d.shiden) : address(KNTQ)),
            Currency.wrap(shidenIsZero ? address(KNTQ) : address(d.shiden)),
            LPFeeLibrary.DYNAMIC_FEE_FLAG,
            60,
            IHooks(address(d.hook))
        );
        (uint160 price,,,) = POOL_MANAGER.getSlot0(key.toId());
        assertEq(price, TickMath.getSqrtPriceAtTick(shidenIsZero ? tick : -tick));

        // The multisig's batch, exactly as the script prints it.
        vm.startPrank(MULTISIG);
        d.treasury.setLaunchPosition(d.launcher.positionId());
        d.float.approveMarketMaker(address(d.marketMaker));
        d.treasury.approveStrategy(address(d.strategy));
        vm.stopPrank();

        // A real buy through the hook, then the fees reach stakers' stream and the others.
        address trader = makeAddr("trader");
        deal(address(KNTQ), trader, 1000e18);
        PoolSwapTest router = new PoolSwapTest(POOL_MANAGER);
        vm.startPrank(trader);
        KNTQ.approve(address(router), type(uint256).max);
        bool zeroForOne = !shidenIsZero; // Pay KNTQ.
        router.swap(
            key,
            SwapParams(
                zeroForOne,
                -100e18,
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        vm.stopPrank();
        assertGt(d.shiden.balanceOf(trader), 0);
        uint256 bondsBefore = KNTQ.balanceOf(address(d.bonds));
        d.treasury.collectTradingFees();
        assertGt(KNTQ.balanceOf(address(d.bonds)), bondsBefore); // The 5% rebate share.
        assertGt(KNTQ.balanceOf(address(d.nft)), 0); // Stakers' share.
    }
}

contract DeployShidenFirstTest is DeployTest {
    function shidenFirst() internal pure override returns (bool) {
        return true;
    }
}

contract DeployKntqFirstTest is DeployTest {
    function shidenFirst() internal pure override returns (bool) {
        return false;
    }
}
