// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolIdLibrary, PoolKey} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LaunchWorld} from "test/Launch.t.sol";
import {MarketMaker} from "src/MarketMaker.sol";
import {Float} from "src/Float.sol";

abstract contract MarketMakerTest is LaunchWorld {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    MarketMaker mm;
    address mmOperator = makeAddr("mmOperator");
    uint128 constant STOCK_SHIDEN = 1_000_000e18;
    uint128 constant STOCK_KNTQ = 10_000e18;

    function setUp() public override {
        super.setUp();
        mm = new MarketMaker(multisig, mmOperator, treasury, float, manager);
        assertTrue(shiden.transfer(address(float), STOCK_SHIDEN));
        assertTrue(kntq.transfer(address(float), STOCK_KNTQ));
        vm.prank(multisig);
        float.approveMarketMaker(address(mm));
        skip(24 hours);
        swap(true, 100_000e18); // Lift the price above launch, so there is room for a bid.
    }

    function sqrtPrice() internal view returns (uint160 p) {
        (p,,,) = manager.getSlot0(key.toId());
    }

    function currentTick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(key.toId());
    }

    /// Rounds down to the tick spacing, also for negative ticks.
    function floorTick(int24 t) internal pure returns (int24) {
        int24 f = t / SPACING * SPACING;
        return t < 0 && f != t ? f - SPACING : f;
    }

    /// An ask of Shiden just above the price and a bid of KNTQ just below it, never below launch.
    function askAndBid(uint128 shidenIn, uint128 kntqIn, int24 width)
        internal
        view
        returns (MarketMaker.Range[] memory ranges)
    {
        int24 down = floorTick(currentTick());
        int24 up = down + SPACING;
        int24 launchTick = shidenIsZero ? -LAUNCH_TICK : LAUNCH_TICK;
        ranges = new MarketMaker.Range[](2);
        if (shidenIsZero) {
            ranges[0] = MarketMaker.Range(up, up + width, shidenIn, 0);
            int24 low = down - width < launchTick ? launchTick : down - width;
            ranges[1] = MarketMaker.Range(low, down, 0, kntqIn);
        } else {
            ranges[0] = MarketMaker.Range(down - width, down, shidenIn, 0);
            int24 high = up + width > launchTick ? launchTick : up + width;
            ranges[1] = MarketMaker.Range(up, high, 0, kntqIn);
        }
    }

    function rebalance(MarketMaker.Range[] memory ranges) internal {
        uint160 p = sqrtPrice();
        vm.prank(mmOperator);
        mm.rebalance(ranges, p);
    }

    function close() internal {
        uint160 p = sqrtPrice();
        vm.prank(mmOperator);
        mm.close(p);
    }

    function assertHoldsNothing() internal view {
        assertEq(shiden.balanceOf(address(mm)), 0);
        assertEq(kntq.balanceOf(address(mm)), 0);
    }

    function test_RebalanceOpensAnAskAndABid() public {
        rebalance(askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600));
        assertEq(mm.positionCount(), 2);
        assertGt(lpm.getPositionLiquidity(mm.positions(0)), 0);
        assertGt(lpm.getPositionLiquidity(mm.positions(1)), 0);
        // One-sided ranges use all of their token, give or take rounding.
        assertLe(shiden.balanceOf(address(float)), 2);
        assertLe(kntq.balanceOf(address(float)), 2);
        assertHoldsNothing();
    }

    function test_BuyersFillTheAskAndCloseReturnsTheProceeds() public {
        rebalance(askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600));
        swap(true, 2000e18);
        close();
        assertEq(mm.positionCount(), 0);
        // The ask sold Shiden for KNTQ, and all of it, with fees, is back in the float.
        assertLt(shiden.balanceOf(address(float)), STOCK_SHIDEN);
        assertGt(kntq.balanceOf(address(float)), STOCK_KNTQ);
        assertHoldsNothing();
    }

    function test_RebalanceReplacesOldPositions() public {
        rebalance(askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600));
        uint256 oldAsk = mm.positions(0);
        swap(true, 2000e18);
        // The old positions are closed first, so their tokens can go straight into the new ones.
        rebalance(askAndBid(STOCK_SHIDEN / 2, 0, 1200));
        assertEq(lpm.getPositionLiquidity(oldAsk), 0);
        assertEq(mm.positionCount(), 1); // The bid had no KNTQ, so it was skipped.
        // Half the stock is in the new ask. The rest of the Shiden, all the KNTQ and the ask's
        // sale proceeds are back in the float.
        assertGt(shiden.balanceOf(address(float)), 0);
        assertGt(kntq.balanceOf(address(float)), STOCK_KNTQ);
        assertHoldsNothing();
    }

    function test_TokensARangeCannotHoldGoBack() public {
        MarketMaker.Range[] memory ranges = askAndBid(0, 0, 600);
        ranges[0].kntq = 1000e18; // KNTQ in a range above the price: nothing can be placed.
        MarketMaker.Range[] memory one = new MarketMaker.Range[](1);
        one[0] = ranges[0];
        rebalance(one);
        assertEq(mm.positionCount(), 0);
        assertEq(kntq.balanceOf(address(float)), STOCK_KNTQ);
        assertHoldsNothing();
    }

    function test_NothingBelowTheLaunchPrice() public {
        int24 launchTick = shidenIsZero ? -LAUNCH_TICK : LAUNCH_TICK;
        MarketMaker.Range[] memory one = new MarketMaker.Range[](1);
        one[0] = shidenIsZero
            ? MarketMaker.Range(launchTick - SPACING, launchTick + 600, 0, 1000e18)
            : MarketMaker.Range(launchTick - 600, launchTick + SPACING, 0, 1000e18);
        uint160 p = sqrtPrice();
        vm.expectRevert(MarketMaker.BelowLaunch.selector);
        vm.prank(mmOperator);
        mm.rebalance(one, p);
    }

    function test_AtMostTwoRanges() public {
        MarketMaker.Range[] memory three = new MarketMaker.Range[](3);
        uint160 p = sqrtPrice();
        vm.expectRevert(MarketMaker.TooManyRanges.selector);
        vm.prank(mmOperator);
        mm.rebalance(three, p);
    }

    /// The operator's expected price may be off by up to 1% (0.5% in square-root terms).
    function test_PriceMustBeWithinOnePercentOfExpected() public {
        MarketMaker.Range[] memory ranges = askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600);
        uint160 p = sqrtPrice();
        vm.startPrank(mmOperator);
        vm.expectRevert(MarketMaker.PriceMoved.selector);
        mm.rebalance(ranges, uint160(uint256(p) * 10_051 / 10_000)); // About 1.02%.
        vm.expectRevert(MarketMaker.PriceMoved.selector);
        mm.rebalance(ranges, uint160(uint256(p) * 9949 / 10_000));
        mm.rebalance(ranges, uint160(uint256(p) * 10_049 / 10_000)); // About 0.98%.
        vm.expectRevert(MarketMaker.PriceMoved.selector);
        mm.close(uint160(uint256(p) * 10_051 / 10_000));
        vm.stopPrank();
    }

    function test_FrontRunnerMovingThePriceMakesRebalanceRevert() public {
        MarketMaker.Range[] memory ranges = askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600);
        uint160 expected = sqrtPrice();
        swap(true, 5000e18); // Someone pushes the price up first.
        vm.expectRevert(MarketMaker.PriceMoved.selector);
        vm.prank(mmOperator);
        mm.rebalance(ranges, expected);
    }

    /// A seller fills the bid: the float ends with less KNTQ and more Shiden.
    function test_SellersFillTheBid() public {
        rebalance(askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600));
        swap(false, 1_000_000e18);
        close();
        assertGt(shiden.balanceOf(address(float)), STOCK_SHIDEN);
        assertLt(kntq.balanceOf(address(float)), STOCK_KNTQ);
        assertHoldsNothing();
    }

    /// Known gap: the 1% check stops outsiders, not the operator. An operator can push the price
    /// up, place the bid there and sell into it, buying Shiden with float KNTQ at a high price.
    function test_OperatorCanBuyHighWithFloatKntq() public {
        uint256 traderKntqStart = kntq.balanceOf(trader);
        swap(true, 300_000e18); // The operator, trading as `trader`, pushes the price up.
        uint256 bought = shiden.balanceOf(trader);
        MarketMaker.Range[] memory ranges = askAndBid(0, STOCK_KNTQ, 600);
        MarketMaker.Range[] memory bidOnly = new MarketMaker.Range[](1);
        bidOnly[0] = ranges[1];
        rebalance(bidOnly);
        swap(false, bought); // Sells everything back, into the bid first.
        close();
        // Without the float bid the round trip would lose about 2% to fees. With it, the
        // operator recovers far more of its KNTQ, paid by the float.
        assertGt(kntq.balanceOf(trader), traderKntqStart - 300_000e18 * 2 / 100 + 5000e18);
        assertLt(kntq.balanceOf(address(float)), STOCK_KNTQ / 10);
    }

    function test_OnlyTheOperatorOrMultisigMoveTokens() public {
        MarketMaker.Range[] memory ranges = askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600);
        uint160 p = sqrtPrice();
        vm.startPrank(trader);
        vm.expectRevert(MarketMaker.NotOperator.selector);
        mm.rebalance(ranges, p);
        vm.expectRevert(MarketMaker.NotOperator.selector);
        mm.close(p);
        vm.stopPrank();

        vm.prank(multisig);
        mm.rebalance(ranges, p);
        assertEq(mm.positionCount(), 2);
    }

    function test_OnlyTheMultisigSetsTheOperator() public {
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, mmOperator)
        );
        vm.prank(mmOperator);
        mm.setOperator(trader);
        vm.prank(multisig);
        mm.setOperator(trader);
        assertEq(mm.operator(), trader);
    }

    function test_RenounceIsDisabled() public {
        vm.expectRevert(MarketMaker.RenounceDisabled.selector);
        vm.prank(multisig);
        mm.renounceOwnership();
    }

    function test_NeedsAFloatApprovalFirst() public {
        MarketMaker fresh = new MarketMaker(multisig, mmOperator, treasury, float, manager);
        MarketMaker.Range[] memory ranges = askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600);
        uint160 p = sqrtPrice();
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        vm.prank(mmOperator);
        fresh.rebalance(ranges, p);
    }

    function test_CloseStillWorksAfterRemoval() public {
        rebalance(askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600));
        vm.prank(multisig);
        float.removeMarketMaker(address(mm));
        close();
        assertApproxEqAbs(shiden.balanceOf(address(float)), STOCK_SHIDEN, 4);
        assertApproxEqAbs(kntq.balanceOf(address(float)), STOCK_KNTQ, 4);
        assertHoldsNothing();

        // Removed: it can no longer take tokens.
        MarketMaker.Range[] memory ranges = askAndBid(STOCK_SHIDEN, STOCK_KNTQ, 600);
        uint160 p = sqrtPrice();
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        vm.prank(mmOperator);
        mm.rebalance(ranges, p);
    }

    /// With no trades in between, opening and closing loses at most rounding dust.
    function testFuzz_RoundTripKeepsTheStock(uint128 shidenIn, uint128 kntqIn, uint8 widthSteps)
        public
    {
        shidenIn = uint128(bound(shidenIn, 0, STOCK_SHIDEN));
        kntqIn = uint128(bound(kntqIn, 0, STOCK_KNTQ));
        int24 width = int24(int256(bound(widthSteps, 1, 200))) * SPACING;
        rebalance(askAndBid(shidenIn, kntqIn, width));
        assertHoldsNothing();
        close();
        assertApproxEqAbs(shiden.balanceOf(address(float)), STOCK_SHIDEN, 4);
        assertApproxEqAbs(kntq.balanceOf(address(float)), STOCK_KNTQ, 4);
        assertLe(shiden.balanceOf(address(float)), STOCK_SHIDEN);
        assertLe(kntq.balanceOf(address(float)), STOCK_KNTQ);
        assertHoldsNothing();
    }
}

contract MarketMakerShidenFirstTest is MarketMakerTest {
    function kntqFirst() internal pure override returns (bool) {
        return false;
    }
}

contract MarketMakerKntqFirstTest is MarketMakerTest {
    function kntqFirst() internal pure override returns (bool) {
        return true;
    }
}
