// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";
import {BondDepository} from "src/BondDepository.sol";
import {Shiden} from "src/Shiden.sol";

uint256 constant SUPPLY = 100_000_000e18;
uint256 constant C = 1_250_000e18;
uint256 constant START = 0.004e18; // 0.004 asset per Shiden.

contract USDC is ERC20 {
    constructor() ERC20("USD Coin", "USDC") {
        _mint(msg.sender, 1e30);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

contract BondDepositoryTest is Test {
    address multisig = makeAddr("multisig");
    address treasury = makeAddr("treasury");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    Shiden token = new Shiden(address(this));
    Shiden kntq = new Shiden(address(this)); // Any plain 18-decimal ERC-20 stands in for KNTQ.
    BondDepository bonds =
        new BondDepository(multisig, IERC20(address(token)), IERC20(address(kntq)), treasury);
    address asset = address(kntq);

    function setUp() public {
        assertTrue(token.transfer(address(bonds), 30_000_000e18));
        vm.prank(multisig);
        bonds.openMarket(asset, C, START);
        for (uint256 i; i < 2; i++) {
            address user = i == 0 ? alice : bob;
            assertTrue(kntq.transfer(user, 1_000_000e18));
            vm.prank(user);
            kntq.approve(address(bonds), type(uint256).max);
        }
    }

    function buy(address user, uint256 payout) internal returns (uint256 id, uint256 cost) {
        vm.prank(user);
        (id, cost,) = bonds.buy(asset, payout, type(uint256).max);
    }

    function test_FirstPurchasePaysTheStartPriceToTheTreasury() public {
        (uint256 id, uint256 cost) = buy(alice, 125_000e18);
        assertEq(cost, 500e18); // 125,000 × 0.004
        assertEq(kntq.balanceOf(treasury), 500e18);
        assertEq(kntq.balanceOf(address(bonds)), 0);
        assertEq(bonds.owed(), 125_000e18);
        (address owner, uint256 payout,, uint256 start,,) = bonds.bonds(id);
        assertEq(owner, alice);
        assertEq(payout, 125_000e18);
        assertEq(start, block.timestamp);
    }

    function test_SpecExample() public {
        // SPEC §6.2: 10% of C at open raises the price 10%.
        uint256 snap = vm.snapshotState();
        buy(alice, 125_000e18);
        assertEq(bonds.price(asset), 0.0044e18);

        vm.revertToState(snap);
        skip(12 hours);
        assertEq(bonds.price(asset), 0.0036e18);
        skip(12 hours);
        assertEq(bonds.price(asset), 0.0032e18);
        skip(36 hours); // 2.5 days in total.
        assertEq(bonds.price(asset), 0.002e18);
        skip(30 days); // Long after the round ends, still the floor.
        assertEq(bonds.price(asset), 0.002e18);
    }

    function testFuzz_PriceNeverBelowHalfTheRoundStart(uint256 wait, uint256 payout) public {
        buy(alice, bound(payout, 1, C / 10));
        (,, uint256 roundPrice,,,) = bonds.markets(asset);
        skip(bound(wait, 0, 30 days));
        assertGe(bonds.price(asset) * 2, roundPrice);
    }

    /// Many tiny purchases raise the price only by what they buy; they never slow the decay.
    function testFuzz_SmallPurchasesDoNotSlowDecay(uint256 count, uint256 each) public {
        count = bound(count, 1, 96);
        each = bound(each, 1, 1000e18);
        uint256 step = 48 hours / count; // Stays above the floor (2.5 days).
        uint256 snap = vm.snapshotState();
        skip(step * count);
        uint256 untouched = bonds.price(asset);

        vm.revertToState(snap);
        for (uint256 i; i < count; i++) {
            skip(step);
            buy(alice, each);
        }
        uint256 spammed = bonds.price(asset);

        // Only the tokens bought push the price up: each × count / C of the start price,
        // plus at most 2 wei of rounding per purchase.
        assertLe(
            spammed, untouched + Math.mulDiv(START, each * count, C, Math.Rounding.Ceil) + 2 * count
        );
    }

    function testFuzz_CostRoundsUp(uint256 payout, uint256 wait) public {
        payout = bound(payout, 1, C / 10);
        skip(bound(wait, 0, 4 days));
        uint256 p = bonds.price(asset);
        (, uint256 cost) = buy(alice, payout);
        assertGe(cost * 1e18, payout * p);
        assertLt(cost * 1e18, payout * p + 1e18);
        assertGt(cost, 0);
    }

    function test_NextRoundStartsAtThePriceItsFirstBuyerPays() public {
        skip(1 days); // Price 0.0032.
        buy(alice, 1000e18);
        skip(10 days); // Round over; the price sits at the floor.
        assertEq(bonds.price(asset), 0.002e18);

        (, uint256 cost) = buy(alice, 125_000e18);

        assertEq(cost, 250e18); // 125,000 × 0.002
        (, uint256 roundStart, uint256 roundPrice, uint256 sold, uint256 debt, uint256 lastUpdate) =
            bonds.markets(asset);
        assertEq(roundStart, block.timestamp);
        assertEq(roundPrice, 0.002e18);
        assertEq(sold, 125_000e18);
        assertEq(debt, C + 125_000e18);
        assertEq(lastUpdate, block.timestamp);
        assertEq(bonds.price(asset), 0.0022e18);
        skip(12 hours);
        assertEq(bonds.price(asset), 0.002e18);
    }

    function test_MaxPriceProtectsTheBuyer() public {
        buy(bob, 125_000e18); // Raises the price to 0.0044.
        vm.expectRevert(BondDepository.PriceTooHigh.selector);
        vm.prank(alice);
        bonds.buy(asset, 1000e18, START);
    }

    function test_PurchaseLimitIsTenPercentOfCapacity() public {
        vm.expectRevert(BondDepository.TooLarge.selector);
        buy(alice, C / 10 + 1);
    }

    function test_RoundSellsAtMostCapacity() public {
        for (uint256 i; i < 10; i++) {
            buy(i % 2 == 0 ? alice : bob, C / 10);
        }
        vm.expectRevert(BondDepository.SoldOut.selector);
        buy(alice, 1);
        skip(5 days);
        buy(alice, 1); // A new round.
    }

    function test_CannotSellTokensOwedToBuyers() public {
        BondDepository small =
            new BondDepository(multisig, IERC20(address(token)), IERC20(address(kntq)), treasury);
        assertTrue(token.transfer(address(small), 100_000e18));
        vm.prank(multisig);
        small.openMarket(asset, C, START);
        vm.startPrank(alice);
        kntq.approve(address(small), type(uint256).max);
        small.buy(asset, 60_000e18, type(uint256).max);
        vm.expectRevert(BondDepository.NotEnoughInventory.selector);
        small.buy(asset, 40_000e18 + 1, type(uint256).max);
        small.buy(asset, 40_000e18, type(uint256).max);
        vm.stopPrank();
    }

    function test_VestsLinearlyOverFiveDays() public {
        (uint256 id,) = buy(alice, 100_000e18);
        skip(1 days);
        (uint256 amount,) = bonds.claimable(id);
        assertEq(amount, 20_000e18);
        vm.prank(bob); // Anyone may claim; it pays the owner.
        bonds.claim(id);
        assertEq(token.balanceOf(alice), 20_000e18);
        (amount,) = bonds.claimable(id);
        assertEq(amount, 0);
        skip(10 days);
        bonds.claim(id);
        assertEq(token.balanceOf(alice), 100_000e18);
        assertEq(bonds.owed(), 0);
        (amount,) = bonds.claim(id);
        assertEq(amount, 0);
    }

    function test_RebateIsThePotShareOfTheRound() public {
        assertTrue(kntq.transfer(address(bonds), 10_000e18));
        (uint256 id,) = buy(alice, C / 10);
        uint256 rebateOwed = bonds.rebatesOwed();
        assertEq(rebateOwed, 1000e18); // 10% of the round takes 10% of the pot.
        assertEq(bonds.rebatePot(), 9000e18);

        skip(1 days);
        (uint256 amount, uint256 rebate) = bonds.claimable(id);
        assertEq(amount, C / 50);
        assertEq(rebate, 200e18);
        vm.prank(bob); // Anyone may claim; both go to the owner.
        bonds.claim(id);
        assertEq(kntq.balanceOf(alice), 1_000_000e18 - 500e18 + 200e18);
        skip(4 days);
        bonds.claim(id);
        assertEq(kntq.balanceOf(alice), 1_000_000e18 - 500e18 + 1000e18);
        assertEq(bonds.rebatesOwed(), 0);
        assertEq(kntq.balanceOf(address(bonds)), 9000e18);
    }

    function test_SoldOutRoundPaysAbout65PercentOfThePot() public {
        assertTrue(kntq.transfer(address(bonds), 10_000e18));
        uint256 total;
        for (uint256 i; i < 10; i++) {
            vm.prank(alice);
            (,, uint256 rebate) = bonds.buy(asset, C / 10, type(uint256).max);
            total += rebate;
        }
        // 10,000 × (1 − 0.9^10), give or take rounding.
        assertApproxEqAbs(total, 6513.215599e18, 1e12);
        assertEq(bonds.rebatePot(), 10_000e18 - total);
    }

    function test_NoPotMeansNoRebate() public {
        (uint256 id,) = buy(alice, 1000e18);
        (,,,, uint256 rebate,) = bonds.bonds(id);
        assertEq(rebate, 0);
    }

    function test_ClosingKeepsBondsClaimable() public {
        (uint256 id,) = buy(alice, 100_000e18);
        vm.prank(multisig);
        bonds.closeMarket(asset);
        vm.expectRevert(BondDepository.MarketClosed.selector);
        buy(bob, 1000e18);
        skip(5 days);
        bonds.claim(id);
        assertEq(token.balanceOf(alice), 100_000e18);
    }

    function test_ReopeningStartsFresh() public {
        buy(alice, 125_000e18);
        vm.startPrank(multisig);
        bonds.closeMarket(asset);
        bonds.openMarket(asset, C, 0.01e18);
        vm.stopPrank();
        assertEq(bonds.price(asset), 0.01e18);
    }

    function test_SixDecimalAsset() public {
        USDC usdc = new USDC();
        vm.prank(multisig);
        bonds.openMarket(address(usdc), C, 4000); // $0.004 per Shiden, in USDC units.
        usdc.approve(address(bonds), type(uint256).max);
        (, uint256 cost,) = bonds.buy(address(usdc), 125_000e18, type(uint256).max);
        assertEq(cost, 500e6);
        assertEq(usdc.balanceOf(treasury), 500e6);
    }

    function test_OnlyTheMultisigManagesMarkets() public {
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this))
        );
        bonds.openMarket(address(1), C, START);
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this))
        );
        bonds.closeMarket(asset);
    }

    function test_BadMarketsAreRejected() public {
        vm.startPrank(multisig);
        vm.expectRevert(BondDepository.BadMarket.selector);
        bonds.openMarket(address(token), C, START);
        vm.expectRevert(BondDepository.BadMarket.selector);
        bonds.openMarket(address(1), 9, START);
        vm.expectRevert(BondDepository.BadMarket.selector);
        bonds.openMarket(address(1), C, 0);
        vm.expectRevert(BondDepository.MarketOpen.selector);
        bonds.openMarket(asset, C, START);
        vm.expectRevert(BondDepository.MarketClosed.selector);
        bonds.closeMarket(address(1));
        vm.stopPrank();
    }

    function test_ZeroPayoutReverts() public {
        vm.expectRevert(BondDepository.ZeroPayout.selector);
        buy(alice, 0);
    }

    function test_RenounceIsDisabled() public {
        vm.expectRevert(BondDepository.RenounceDisabled.selector);
        vm.prank(multisig);
        bonds.renounceOwnership();
    }

    // Per-wallet bond list

    function test_BondsOfListsEachBuyersBondsInOrder() public {
        assertEq(bonds.bondsOf(alice).length, 0);
        (uint256 a1,) = buy(alice, 1000e18);
        (uint256 b1,) = buy(bob, 1000e18);
        (uint256 a2,) = buy(alice, 1000e18);
        uint256[] memory ids = bonds.bondsOf(alice);
        assertEq(ids.length, 2);
        assertEq(ids[0], a1);
        assertEq(ids[1], a2);
        ids = bonds.bondsOf(bob);
        assertEq(ids.length, 1);
        assertEq(ids[0], b1);
    }

    function test_ClaimingKeepsTheBondListed() public {
        (uint256 id,) = buy(alice, 1000e18);
        vm.warp(block.timestamp + 5 days);
        bonds.claim(id);
        assertEq(bonds.bondsOf(alice)[0], id);
    }

    function testFuzz_EveryListedBondIsOwnedByTheWallet(uint8 n) public {
        n = uint8(bound(n, 1, 9));
        for (uint256 i; i < n; i++) {
            buy(i % 3 == 0 ? bob : alice, 1000e18);
        }
        uint256[] memory a = bonds.bondsOf(alice);
        uint256[] memory b = bonds.bondsOf(bob);
        assertEq(a.length + b.length, bonds.lastBondId());
        for (uint256 i; i < a.length; i++) {
            (address owner,,,,,) = bonds.bonds(a[i]);
            assertEq(owner, alice);
        }
        for (uint256 i; i < b.length; i++) {
            (address owner,,,,,) = bonds.bonds(b[i]);
            assertEq(owner, bob);
        }
    }
}

/// @notice Random purchases, claims, waits and Inventory top-ups across two markets.
contract BondHandler is Test {
    address treasury = makeAddr("treasury");
    Shiden public token = new Shiden(address(this));
    Shiden public kntq = new Shiden(address(this));
    Shiden public whype = new Shiden(address(this));
    BondDepository public bonds =
        new BondDepository(address(this), IERC20(address(token)), IERC20(address(kntq)), treasury);
    address[3] users = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];

    uint256 public sold;
    uint256 public claimed;
    uint256 public deposited;
    uint256 public floorBreaks;
    uint256 public rebatesFunded;
    uint256 public rebatesPromised;
    uint256 public rebatesClaimed;

    constructor() {
        bonds.openMarket(address(kntq), C, START);
        bonds.openMarket(address(whype), C / 2, 0.5e18);
        assertTrue(token.transfer(address(bonds), 2_000_000e18));
        deposited = 2_000_000e18;
        for (uint256 i; i < 3; i++) {
            assertTrue(kntq.transfer(users[i], SUPPLY / 4));
            assertTrue(whype.transfer(users[i], SUPPLY / 4));
            vm.startPrank(users[i]);
            kntq.approve(address(bonds), type(uint256).max);
            whype.approve(address(bonds), type(uint256).max);
            vm.stopPrank();
        }
    }

    function buy(uint256 user, uint256 market, uint256 payout) external {
        address asset = market % 2 == 0 ? address(kntq) : address(whype);
        uint256 most = mostToBuy(asset);
        if (most == 0) return;
        payout = bound(payout, 1, most);
        (uint256 capacity,, uint256 roundPrice,,,) = bonds.markets(asset);
        uint256 p = bonds.price(asset);
        if (p * 2 < roundPrice) floorBreaks++;
        buyAndCheck(asset, payout, p, users[user % 3], capacity);
    }

    /// Largest purchase allowed now: 10% of capacity, what is left of the round and Inventory.
    function mostToBuy(address asset) internal view returns (uint256 most) {
        (uint256 capacity, uint256 roundStart,, uint256 roundSold,,) = bonds.markets(asset);
        if (block.timestamp >= roundStart + bonds.ROUND()) roundSold = 0;
        most = capacity / 10;
        if (capacity - roundSold < most) most = capacity - roundSold;
        uint256 available = token.balanceOf(address(bonds)) - bonds.owed();
        if (available < most) most = available;
    }

    function buyAndCheck(address asset, uint256 payout, uint256 p, address buyer, uint256 capacity)
        internal
    {
        uint256 expectedRebate = bonds.rebatePot() * payout / capacity;
        uint256 before = IERC20(asset).balanceOf(treasury);
        vm.prank(buyer);
        (, uint256 cost, uint256 rebate) = bonds.buy(asset, payout, p);
        assertEq(IERC20(asset).balanceOf(treasury) - before, cost);
        assertEq(rebate, expectedRebate);
        sold += payout;
        rebatesPromised += rebate;
    }

    function claim(uint256 seed) external {
        uint256 last = bonds.lastBondId();
        if (last == 0) return;
        (uint256 amount, uint256 rebate) = bonds.claim(seed % last + 1);
        claimed += amount;
        rebatesClaimed += rebate;
    }

    function wait(uint256 secs) external {
        skip(bound(secs, 0, 3 days));
    }

    /// The treasury's fee split adds KNTQ to the rebate pot.
    function fundRebates(uint256 amount) external {
        amount = bound(amount, 0, 50_000e18);
        assertTrue(kntq.transfer(address(bonds), amount));
        rebatesFunded += amount;
    }

    /// Mints and fee splits add Shiden to Inventory mid-round.
    function topUp(uint256 amount) external {
        amount = bound(amount, 0, 500_000e18);
        assertTrue(token.transfer(address(bonds), amount));
        deposited += amount;
    }
}

contract BondInvariantTest is Test {
    BondHandler handler = new BondHandler();
    BondDepository bonds = handler.bonds();

    function setUp() public {
        targetContract(address(handler));
    }

    /// Inventory always covers every bond still vesting.
    function invariant_InventoryCoversOwed() public view {
        assertGe(handler.token().balanceOf(address(bonds)), bonds.owed());
        assertEq(bonds.owed(), handler.sold() - handler.claimed());
    }

    /// Shiden only leaves by claims, and never more than was sold.
    function invariant_NothingLeavesButClaims() public view {
        assertLe(handler.claimed(), handler.sold());
        assertEq(handler.token().balanceOf(address(bonds)), handler.deposited() - handler.claimed());
    }

    /// Rebates owed are always held, and KNTQ leaves only as claimed rebates.
    function invariant_RebatePotCoversRebatesOwed() public view {
        uint256 held = handler.kntq().balanceOf(address(bonds));
        assertGe(held, bonds.rebatesOwed());
        assertEq(bonds.rebatesOwed(), handler.rebatesPromised() - handler.rebatesClaimed());
        assertEq(held, handler.rebatesFunded() - handler.rebatesClaimed());
    }

    function invariant_PriceNeverBelowTheFloor() public view {
        assertEq(handler.floorBreaks(), 0);
    }
}
