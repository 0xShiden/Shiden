// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Test} from "forge-std/Test.sol";
import {RedemptionPool} from "src/RedemptionPool.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

uint256 constant SUPPLY = 100_000_000e18;

/// A token that calls back into the contract it pays, standing in for a future KNTQ upgrade.
contract CallbackToken is ERC20 {
    address public target;

    constructor(address target_) ERC20("Callback", "CB") {
        target = target_;
        _mint(msg.sender, SUPPLY);
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (to == target) Reenterer(to).onReceive();
    }
}

/// Owns two NFTs and tries to redeem the second while being paid for the first.
contract Reenterer {
    RedemptionPool pool;
    uint256 second;

    function attack(RedemptionPool pool_, uint256 first, uint256 second_) external {
        pool = pool_;
        second = second_;
        pool.nft().setApprovalForAll(address(pool), true);
        pool.redeem(first, 0);
    }

    function onReceive() external {
        if (second != 0) {
            uint256 id = second;
            second = 0;
            pool.redeem(id, 0);
        }
    }

    function mint(ShidenNFT nft, uint256 amount) external returns (uint256) {
        nft.token().approve(address(nft), amount);
        return nft.mint(amount);
    }
}

contract RedemptionPoolTest is Test {
    address inventory = makeAddr("inventory");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    Shiden token = new Shiden(address(this));
    Shiden kntq = new Shiden(address(this)); // Any plain 18-decimal ERC-20 stands in for KNTQ.
    ShidenNFT nft = new ShidenNFT(makeAddr("multisig"), token, IERC20(address(kntq)), inventory);
    RedemptionPool pool = new RedemptionPool(nft, IERC20(address(kntq)));

    function mintFor(address user, uint256 amount) internal returns (uint256 id) {
        assertTrue(token.transfer(user, amount));
        vm.startPrank(user);
        token.approve(address(nft), amount);
        id = nft.mint(amount);
        vm.stopPrank();
    }

    function weightOf(uint256 id) internal view returns (uint256 weight) {
        (weight,,) = nft.positions(id);
    }

    function fund(uint256 amount) internal {
        assertTrue(kntq.transfer(address(pool), amount));
    }

    function sell(address user, uint256 id, uint256 minPayout) internal returns (uint256 payout) {
        vm.startPrank(user);
        nft.approve(address(pool), id);
        payout = pool.redeem(id, minPayout);
        vm.stopPrank();
    }

    function testFuzz_PayoutIsTheNftShareOfThePool(uint256 a, uint256 b, uint256 pot) public {
        a = bound(a, nft.MIN_MINT(), SUPPLY / 4);
        b = bound(b, nft.MIN_MINT(), SUPPLY / 4);
        pot = bound(pot, 0, SUPPLY);
        uint256 mine = mintFor(alice, a);
        uint256 theirs = mintFor(bob, b);
        uint256 weight = weightOf(mine);
        uint256 total = weight + weightOf(theirs);
        fund(pot);

        uint256 quoted = pool.quote(mine);
        uint256 payout = sell(alice, mine, 0);

        assertEq(payout, pot * weight / total);
        assertEq(payout, quoted);
        assertEq(kntq.balanceOf(alice), payout);
        assertEq(kntq.balanceOf(address(pool)), pot - payout);
        assertEq(pool.weightRedeemed(), weight);
        assertEq(pool.totalWeight(), weightOf(theirs));
        assertEq(nft.balanceOf(address(pool)), 0);
        vm.expectRevert();
        nft.ownerOf(mine);
    }

    function testFuzz_SellingNeverLowersThePriceForOthers(uint256 a, uint256 b, uint256 pot)
        public
    {
        a = bound(a, nft.MIN_MINT(), SUPPLY / 4);
        b = bound(b, nft.MIN_MINT(), SUPPLY / 4);
        pot = bound(pot, 0, SUPPLY);
        uint256 mine = mintFor(alice, a);
        mintFor(bob, b);
        fund(pot);
        uint256 potBefore = kntq.balanceOf(address(pool));
        uint256 totalBefore = pool.totalWeight();

        sell(alice, mine, 0);

        // price after >= price before, compared without division.
        assertGe(kntq.balanceOf(address(pool)) * totalBefore, potBefore * pool.totalWeight());
    }

    function test_FirstComeFirstServedPaysEachTheSamePrice() public {
        // Each seller gets the same price per weight, whatever order they sell in.
        uint256 a = mintFor(alice, 5000e18);
        uint256 b = mintFor(bob, 8000e18);
        mintFor(address(this), 5000e18);
        fund(3000e18);
        uint256 weightA = weightOf(a);
        uint256 weightB = weightOf(b);
        uint256 first = sell(alice, a, 0);
        uint256 second = sell(bob, b, 0);
        assertApproxEqRel(first * 1e18 / weightA, second * 1e18 / weightB, 1e6);
    }

    function test_MinimumPayoutProtectsTheSeller() public {
        uint256 id = mintFor(alice, 5000e18);
        mintFor(bob, 5000e18);
        fund(1000e18);
        vm.prank(alice);
        nft.approve(address(pool), id);

        // A large mint lands first and lowers the price.
        mintFor(bob, 1_000_000e18);

        vm.expectRevert(RedemptionPool.PayoutTooSmall.selector);
        vm.prank(alice);
        pool.redeem(id, 500e18);
    }

    function test_OnlyTheOwnerCanRedeem() public {
        uint256 id = mintFor(alice, 5000e18);
        fund(1000e18);
        vm.prank(alice);
        nft.approve(address(pool), id);
        vm.expectRevert();
        vm.prank(bob);
        pool.redeem(id, 0);
    }

    function test_RedeemNeedsApproval() public {
        uint256 id = mintFor(alice, 5000e18);
        fund(1000e18);
        vm.expectRevert();
        vm.prank(alice);
        pool.redeem(id, 0);
    }

    function test_QuoteOfAMissingNftIsZero() public {
        mintFor(alice, 5000e18);
        fund(1000e18);
        assertEq(pool.quote(999), 0);
    }

    function test_EmptyPoolPaysZero() public {
        uint256 id = mintFor(alice, 5000e18);
        assertEq(sell(alice, id, 0), 0);
    }

    function test_SellingAStakedNftCreditsItsRewardsToTheSeller() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        vm.prank(alice);
        nft.stake(id);
        kntq.approve(address(nft), 700e18);
        nft.addRewards(700e18);
        skip(7 days);
        fund(1000e18);

        sell(alice, id, 0);

        assertEq(nft.totalStakedWeight(), 0);
        assertApproxEqAbs(nft.claimable(alice), 700e18, 1e9);
        vm.prank(alice);
        nft.claim(id);
        assertApproxEqAbs(kntq.balanceOf(alice), 700e18 + 1000e18, 1e9);
    }

    function test_MergedNftRedeemsItsFullWeight() public {
        uint256 a = mintFor(alice, 5000e18);
        uint256 b = mintFor(alice, 7000e18);
        mintFor(bob, 12_000e18);
        vm.prank(alice);
        nft.merge(a, b);
        fund(1000e18);
        uint256 total = pool.totalWeight();
        uint256 merged = weightOf(a);

        assertEq(sell(alice, a, 0), 1000e18 * merged / total);
    }

    function test_SelfBurnedWeightMakesPayoutsErrLow() public {
        uint256 mine = mintFor(alice, 5000e18);
        uint256 theirs = mintFor(bob, 5000e18);
        uint256 burned = weightOf(theirs);
        vm.prank(bob);
        nft.burn(theirs);
        fund(1000e18);
        uint256 weight = weightOf(mine);

        uint256 payout = sell(alice, mine, 0);

        // Alice holds all live weight but is paid only her share of minted weight.
        assertEq(payout, 1000e18 * weight / (weight + burned));
        assertLt(payout, 1000e18);
    }

    function test_MintAndRedeemMayProfitOnceThePoolIsRich() public {
        mintFor(bob, 5000e18);
        fund(1_000_000e18); // Far more per weight than minting costs.
        uint256 id = mintFor(alice, 1000e18);
        assertGt(sell(alice, id, 0), 1000e18);
    }

    function test_ReentrantRedeemReverts() public {
        Reenterer attacker = new Reenterer();
        CallbackToken callbackToken = new CallbackToken(address(attacker));
        nft = new ShidenNFT(makeAddr("multisig"), token, IERC20(address(callbackToken)), inventory);
        pool = new RedemptionPool(nft, IERC20(address(callbackToken)));
        assertTrue(token.transfer(address(attacker), 10_000e18));
        uint256 first = attacker.mint(nft, 5000e18);
        uint256 second = attacker.mint(nft, 5000e18);
        mintFor(bob, 5000e18);
        assertTrue(callbackToken.transfer(address(pool), 900e18));

        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        attacker.attack(pool, first, second);
    }
}

/// @notice Random mints, merges, stakes, self-burns, deposits and sales by three users.
contract RedemptionPoolHandler is Test {
    Shiden public token = new Shiden(address(this));
    Shiden public kntq = new Shiden(address(this));
    ShidenNFT public nft =
        new ShidenNFT(makeAddr("multisig"), token, IERC20(address(kntq)), makeAddr("inventory"));
    RedemptionPool public pool = new RedemptionPool(nft, IERC20(address(kntq)));
    address[3] public users = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];

    uint256 public funded;
    uint256 public paid;

    constructor() {
        for (uint256 i; i < 3; i++) {
            assertTrue(token.transfer(users[i], SUPPLY / 4));
        }
    }

    function mint(uint256 user, uint256 amount) external {
        address minter = users[user % 3];
        uint256 balance = token.balanceOf(minter);
        if (balance < nft.MIN_MINT()) return;
        amount = bound(amount, nft.MIN_MINT(), balance < 3_000_000e18 ? balance : 3_000_000e18);
        vm.startPrank(minter);
        token.approve(address(nft), amount);
        nft.mint(amount);
        vm.stopPrank();
    }

    function merge(uint256 seedA, uint256 seedB) external {
        uint256 a = liveId(seedA);
        uint256 b = liveId(seedB);
        if (a == 0 || b == 0 || a == b || isStaked(a) || isStaked(b)) return;
        if (nft.ownerOf(a) != nft.ownerOf(b)) return;
        vm.prank(nft.ownerOf(a));
        nft.merge(a, b);
    }

    function stake(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0 || isStaked(id)) return;
        vm.prank(nft.ownerOf(id));
        nft.stake(id);
    }

    function selfBurn(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0) return;
        vm.prank(nft.ownerOf(id));
        nft.burn(id);
    }

    function fund(uint256 amount) external {
        amount = bound(amount, 0, 100_000e18);
        assertTrue(kntq.transfer(address(pool), amount));
        funded += amount;
    }

    function redeem(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0) return;
        address seller = nft.ownerOf(id);
        (uint256 weight,,) = nft.positions(id);
        uint256 pot = kntq.balanceOf(address(pool));
        uint256 total = pool.totalWeight();
        uint256 before = kntq.balanceOf(seller);

        vm.startPrank(seller);
        nft.approve(address(pool), id);
        uint256 payout = pool.redeem(id, 0);
        vm.stopPrank();

        // Rule 13: exactly the NFT's share, and the price for everyone else never falls.
        assertEq(payout, pot * weight / total);
        assertEq(kntq.balanceOf(seller) - before, payout);
        if (pool.totalWeight() > 0) {
            assertGe(kntq.balanceOf(address(pool)) * total, pot * pool.totalWeight());
        }
        paid += payout;
    }

    function liveId(uint256 seed) public view returns (uint256) {
        uint256 last = nft.lastId();
        if (last == 0) return 0;
        for (uint256 i; i < last; i++) {
            uint256 id = (seed % last + i) % last + 1;
            (uint256 weight,,) = nft.positions(id);
            if (weight > 0) return id;
        }
        return 0;
    }

    function isStaked(uint256 id) public view returns (bool staked) {
        (, staked,) = nft.positions(id);
    }
}

contract RedemptionPoolInvariantTest is Test {
    RedemptionPoolHandler handler = new RedemptionPoolHandler();
    RedemptionPool pool = handler.pool();
    ShidenNFT nft = handler.nft();

    function setUp() public {
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](6);
        actions[0] = handler.mint.selector;
        actions[1] = handler.merge.selector;
        actions[2] = handler.stake.selector;
        actions[3] = handler.selfBurn.selector;
        actions[4] = handler.fund.selector;
        actions[5] = handler.redeem.selector;
        targetSelector(FuzzSelector(address(handler), actions));
    }

    /// Rule 14: the pool pays out only what it was given, and holds exactly the rest.
    function invariant_NeverSpendsMoreThanItHolds() public view {
        assertLe(handler.paid(), handler.funded());
        assertEq(handler.kntq().balanceOf(address(pool)), handler.funded() - handler.paid());
    }

    /// Total weight is never below live weight, so payouts can only err low.
    function invariant_TotalWeightCoversEveryLiveNft() public view {
        uint256 live;
        for (uint256 id = 1; id <= nft.lastId(); id++) {
            (uint256 weight,,) = nft.positions(id);
            live += weight;
        }
        assertGe(pool.totalWeight(), live);
    }
}
