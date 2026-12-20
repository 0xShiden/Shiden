// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {Test} from "forge-std/Test.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {DeployPermit2} from "permit2/test/utils/DeployPermit2.sol";
import {Buyback} from "src/Buyback.sol";
import {ISwapRouter} from "src/interfaces/ISwapRouter.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";
import {Treasury} from "src/Treasury.sol";

uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

/// Deploys a real v4 pool, a treasury that owns its launch position, and the buyback.
contract BuybackWorld is Test {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    address multisig = makeAddr("multisig");
    address operator = makeAddr("operator");
    address inventory = makeAddr("inventory");
    address float = makeAddr("float");
    Shiden shiden;
    Shiden kntq;
    IPoolManager manager;
    IPositionManager lpm;
    PoolSwapTest swapRouter;
    Treasury treasury;
    Buyback buyback;
    PoolKey key;

    /// Builds the world with KNTQ as currency0 or currency1, so both orders are tested.
    function build(bool kntqIsZero) internal {
        Shiden a = new Shiden(address(this));
        Shiden b = new Shiden(address(this));
        (Shiden low, Shiden high) = address(a) < address(b) ? (a, b) : (b, a);
        (kntq, shiden) = kntqIsZero ? (low, high) : (high, low);

        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
        IAllowanceTransfer permit2 = IAllowanceTransfer(new DeployPermit2().deployPermit2());
        lpm = IPositionManager(
            deployCode(
                "PositionManager.sol:PositionManager",
                abi.encode(manager, permit2, 100_000, address(0), address(0))
            )
        );
        swapRouter = new PoolSwapTest(manager);
        for (uint256 i; i < 2; i++) {
            address t = i == 0 ? address(low) : address(high);
            IERC20(t).approve(address(permit2), type(uint256).max);
            permit2.approve(t, address(lpm), type(uint160).max, type(uint48).max);
            IERC20(t).approve(address(swapRouter), type(uint256).max);
        }

        ShidenNFT nft =
            new ShidenNFT(makeAddr("multisig"), shiden, IERC20(address(kntq)), inventory);
        // The buyback is deployed after the treasury, which stores its address in advance.
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        treasury = new Treasury(
            multisig,
            shiden,
            IERC20(address(kntq)),
            nft,
            makeAddr("redemptionPool"),
            makeAddr("team"),
            predicted,
            inventory,
            float,
            lpm,
            ISwapRouter(address(0))
        );
        buyback = new Buyback(multisig, operator, treasury, manager);
        assertEq(address(buyback), predicted);

        key = PoolKey(
            Currency.wrap(address(low)), Currency.wrap(address(high)), 3000, 60, IHooks(address(0))
        );
        manager.initialize(key, SQRT_PRICE_1_1);
        uint256 positionId = lpm.nextTokenId();
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            key,
            int24(-6000),
            int24(6000),
            uint256(1_000_000e18),
            type(uint128).max,
            type(uint128).max,
            treasury,
            ""
        );
        params[1] = abi.encode(key.currency0, key.currency1);
        lpm.modifyLiquidities(
            abi.encode(
                abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR)), params
            ),
            block.timestamp
        );
        vm.prank(multisig);
        treasury.setLaunchPosition(positionId);
    }

    /// Shiden price in KNTQ, as sqrtPriceX96 of KNTQ per Shiden squared, scaled by 1e18.
    function shidenPrice() internal view returns (uint256) {
        (uint160 sqrtPrice,,,) = manager.getSlot0(key.toId());
        uint256 p = uint256(sqrtPrice) * uint256(sqrtPrice) / (1 << 96) * 1e18 / (1 << 96);
        return address(kntq) == Currency.unwrap(key.currency1) ? p : 1e36 / p;
    }

    /// Another trader's swap in the launch pool.
    function trade(bool buyShiden, uint256 amountIn) internal {
        bool zeroForOne = buyShiden == (address(kntq) == Currency.unwrap(key.currency0));
        swapRouter.swap(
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
}

contract BuybackTest is BuybackWorld {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        build(true);
        assertTrue(kntq.transfer(address(buyback), 100_000e18));
    }

    function runBuy(uint256 kntqIn) internal returns (uint256 out) {
        vm.prank(operator);
        out = buyback.buy(kntqIn, 0);
    }

    function testFuzz_BuysAndSplitsFiftyFifty(uint256 kntqIn, bool kntqIsZero) public {
        if (!kntqIsZero) {
            build(false);
            assertTrue(kntq.transfer(address(buyback), 100_000e18));
        }
        kntqIn = bound(kntqIn, 1e9, 5000e18);
        uint256 supply = shiden.totalSupply();
        uint256 priceBefore = shidenPrice();

        uint256 out = runBuy(kntqIn);

        assertGt(out, 0);
        assertLt(out, kntqIn); // Price ~1 plus the fee and impact.
        assertEq(kntq.balanceOf(address(buyback)), 100_000e18 - kntqIn);
        assertEq(shiden.balanceOf(inventory), out / 2);
        assertEq(supply - shiden.totalSupply(), out - out / 2);
        assertEq(shiden.balanceOf(address(buyback)), 0);
        assertGe(shidenPrice(), priceBefore);
    }

    function test_PriceImpactCapIsTwoPercent() public {
        // With this pool, 9,900 KNTQ moves the price about 1.98% and 10,100 about 2.02%.
        uint256 snap = vm.snapshotState();
        uint256 priceBefore = shidenPrice();
        runBuy(9900e18);
        assertGt(shidenPrice(), priceBefore * 1019 / 1000);
        assertLe(shidenPrice(), priceBefore * 102 / 100);
        vm.revertToState(snap);

        vm.expectRevert(Buyback.PriceImpactTooHigh.selector);
        runBuy(10_100e18);
    }

    function test_LargeBuybackCanBeSplit() public {
        runBuy(9000e18);
        runBuy(9000e18);
        runBuy(9000e18);
        assertEq(kntq.balanceOf(address(buyback)), 73_000e18);
    }

    function test_MinimumOutputProtectsTheBuyback() public {
        trade(true, 8000e18); // A front-runner raises the price first.
        vm.expectRevert(Buyback.TooLittleOut.selector);
        vm.prank(operator);
        buyback.buy(1000e18, 990e18);
    }

    function test_OnlyTheOperatorBuys() public {
        vm.expectRevert(Buyback.NotOperator.selector);
        buyback.buy(1000e18, 0);
        vm.expectRevert(Buyback.NotOperator.selector);
        vm.prank(multisig);
        buyback.buy(1000e18, 0);
    }

    function test_MultisigReplacesTheOperator() public {
        address bot = makeAddr("bot");
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, operator)
        );
        vm.prank(operator);
        buyback.setOperator(bot);

        vm.prank(multisig);
        buyback.setOperator(bot);
        vm.expectRevert(Buyback.NotOperator.selector);
        runBuy(1000e18);
        vm.prank(bot);
        buyback.buy(1000e18, 0);
    }

    function test_CannotSpendMoreThanItHolds() public {
        build(true);
        assertTrue(kntq.transfer(address(buyback), 1000e18));
        vm.expectRevert(); // The KNTQ transfer to the pool fails.
        runBuy(1000e18 + 1);
        runBuy(1000e18);
        assertEq(kntq.balanceOf(address(buyback)), 0);
    }

    function test_OnlyThePoolManagerCanCallBack() public {
        vm.expectRevert(Buyback.NotPoolManager.selector);
        buyback.unlockCallback(abi.encode(key, uint256(1000e18)));
    }

    function test_TradesOnlyInTheLaunchPool() public {
        // A second Shiden/KNTQ pool at another fee tier, with deeper liquidity.
        PoolKey memory other = PoolKey(key.currency0, key.currency1, 500, 10, IHooks(address(0)));
        manager.initialize(other, SQRT_PRICE_1_1);
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            other,
            int24(-6000),
            int24(6000),
            uint256(10_000_000e18),
            type(uint128).max,
            type(uint128).max,
            this,
            ""
        );
        params[1] = abi.encode(other.currency0, other.currency1);
        lpm.modifyLiquidities(
            abi.encode(
                abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR)), params
            ),
            block.timestamp
        );
        (uint160 launchBefore,,,) = manager.getSlot0(key.toId());

        runBuy(5000e18);

        (uint160 otherAfter,,,) = manager.getSlot0(other.toId());
        (uint160 launchAfter,,,) = manager.getSlot0(key.toId());
        assertEq(otherAfter, SQRT_PRICE_1_1);
        assertTrue(launchAfter != launchBefore);
    }

    function test_RenounceIsDisabled() public {
        vm.expectRevert(Buyback.RenounceDisabled.selector);
        vm.prank(multisig);
        buyback.renounceOwnership();
    }
}

/// @notice Random buybacks, other traders and KNTQ top-ups.
contract BuybackHandler is BuybackWorld {
    uint256 public funded;
    uint256 public spent;
    uint256 public bought;
    uint256 public startSupply;

    constructor() {
        build(true);
        startSupply = shiden.totalSupply();
    }

    function buy(uint256 amount) external {
        uint256 balance = kntq.balanceOf(address(buyback));
        if (balance == 0) return;
        amount = bound(amount, 1, balance < 5000e18 ? balance : 5000e18);
        vm.prank(operator);
        bought += buyback.buy(amount, 0);
        spent += amount;
    }

    function fund(uint256 amount) external {
        amount = bound(amount, 0, 20_000e18);
        assertTrue(kntq.transfer(address(buyback), amount));
        funded += amount;
    }

    function tradeSome(bool buyShiden, uint256 amount) external {
        trade(buyShiden, bound(amount, 1e9, 5000e18));
    }

    function shidenAt(address who) external view returns (uint256) {
        return shiden.balanceOf(who);
    }

    function supply() external view returns (uint256) {
        return shiden.totalSupply();
    }

    function kntqAt(address who) external view returns (uint256) {
        return kntq.balanceOf(who);
    }

    function buybackAddress() external view returns (address) {
        return address(buyback);
    }

    function inventoryAddress() external view returns (address) {
        return inventory;
    }
}

contract BuybackInvariantTest is Test {
    BuybackHandler handler = new BuybackHandler();

    function setUp() public {
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](3);
        actions[0] = handler.buy.selector;
        actions[1] = handler.fund.selector;
        actions[2] = handler.tradeSome.selector;
        targetSelector(FuzzSelector(address(handler), actions));
    }

    /// KNTQ leaves the buyback only by buying Shiden.
    function invariant_KntqOnlySpentOnBuybacks() public view {
        assertEq(handler.kntqAt(handler.buybackAddress()), handler.funded() - handler.spent());
    }

    /// Every Shiden bought is split: at least half destroyed, the rest to Inventory, none kept.
    function invariant_EveryBuybackIsSplit() public view {
        uint256 recycled = handler.shidenAt(handler.inventoryAddress());
        uint256 burned = handler.startSupply() - handler.supply();
        assertEq(recycled + burned, handler.bought());
        assertGe(burned, recycled);
        assertEq(handler.shidenAt(handler.buybackAddress()), 0);
    }
}
