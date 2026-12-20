// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

uint256 constant SUPPLY = 100_000_000e18;
uint256 constant SCALE = 50_000_000e18;
uint256 constant MAX_WEIGHT_EVER = 179_128_785e18; // 179.13M rounded up, SPEC.md section 5.2.

/// Reverts on every call, standing in for a broken reward token.
contract BrokenToken {
    fallback() external {
        revert();
    }
}

contract ShidenNFTTest is Test {
    address inventory = makeAddr("inventory");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    Shiden token = new Shiden(address(this));
    // Any plain 18-decimal ERC-20 stands in for Kinetiq.
    Shiden kinetiq = new Shiden(address(this));
    ShidenNFT nft = new ShidenNFT(makeAddr("multisig"), token, IERC20(address(kinetiq)), inventory);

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

    function isStaked(uint256 id) internal view returns (bool staked) {
        (, staked,) = nft.positions(id);
    }

    function stakeAs(address user, uint256 id) internal {
        vm.prank(user);
        nft.stake(id);
    }

    function addRewards(uint256 amount) internal {
        kinetiq.approve(address(nft), amount);
        nft.addRewards(amount);
    }

    function claimAs(address user, uint256 id) internal returns (uint256 paid) {
        uint256 before = kinetiq.balanceOf(user);
        vm.prank(user);
        nft.claim(id);
        paid = kinetiq.balanceOf(user) - before;
    }

    // Mint

    function testFuzz_MintDestroysAtLeastHalfAndRecyclesTheRest(uint256 amount) public {
        amount = bound(amount, nft.MIN_MINT(), SUPPLY);
        mintFor(alice, amount);

        assertEq(token.balanceOf(inventory), amount / 2);
        assertEq(token.totalSupply(), SUPPLY - (amount - amount / 2));
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.balanceOf(address(nft)), 0);
    }

    function testFuzz_MintBelowMinimumReverts(uint256 amount) public {
        amount = bound(amount, 0, nft.MIN_MINT() - 1);
        token.approve(address(nft), amount);
        vm.expectRevert(ShidenNFT.AmountTooSmall.selector);
        nft.mint(amount);
    }

    function testFuzz_MintWeightIsTheCurveRoundedDown(uint256 first, uint256 second) public {
        first = bound(first, nft.MIN_MINT(), SUPPLY / 2);
        second = bound(second, nft.MIN_MINT(), SUPPLY / 2);
        mintFor(alice, first);
        uint256 base = SCALE + nft.weightEverMinted();

        uint256 weight = weightOf(mintFor(bob, second));

        // weight is the largest d with (base + d)^2 <= base^2 + 2 * SCALE * spend.
        uint256 target = base * base + 2 * SCALE * (second * multiplierBps(second) / 10_000);
        assertLe((base + weight) ** 2, target);
        assertGt((base + weight + 1) ** 2, target);
        assertEq(nft.weightEverMinted(), base - SCALE + weight);
    }

    /// Marketplaces see the multisig as the collection's owner and creator-fee receiver, and
    /// the multisig gains nothing else: it cannot move, stake or burn anyone's NFT.
    function test_OwnerIsTheMultisigWithNoPower() public {
        address multisig = makeAddr("multisig");
        assertEq(nft.owner(), multisig);
        uint256 id = mintFor(alice, 1000e18);

        vm.startPrank(multisig);
        vm.expectRevert();
        nft.transferFrom(alice, multisig, id);
        vm.expectRevert(ShidenNFT.NotOwner.selector);
        nft.stake(id);
        vm.expectRevert();
        nft.burn(id);
        vm.stopPrank();
        assertEq(nft.ownerOf(id), alice);
    }

    /// Resales suggest a 10% creator fee to the multisig, the same for every NFT.
    function testFuzz_RoyaltyIsTenPercentToTheMultisig(uint256 id, uint256 salePrice) public {
        salePrice = bound(salePrice, 0, type(uint256).max / 10_000);
        (address receiver, uint256 fee) = nft.royaltyInfo(id, salePrice);
        assertEq(receiver, makeAddr("multisig"));
        assertEq(fee, salePrice / 10);
    }

    function test_AdvertisesRoyaltiesAndNfts() public view {
        assertTrue(nft.supportsInterface(0x2a55205a)); // ERC-2981
        assertTrue(nft.supportsInterface(0x80ac58cd)); // ERC-721
        assertTrue(nft.supportsInterface(0x01ffc9a7)); // ERC-165
        assertFalse(nft.supportsInterface(0xffffffff));
    }

    function test_MintTiers() public {
        // At launch cost is about 1 token per weight, so weight is about tokens times multiplier.
        assertApproxEqRel(weightOf(mintFor(alice, 1000e18)), 1000e18, 0.0001e18);
        assertApproxEqRel(weightOf(mintFor(alice, 10_000e18)), 12_500e18, 0.001e18);
        assertApproxEqRel(weightOf(mintFor(alice, 9999e18)), 9999e18, 0.001e18);
        assertApproxEqRel(weightOf(mintFor(alice, 100_000e18)), 175_000e18, 0.01e18);
        assertApproxEqRel(weightOf(mintFor(alice, 1_000_000e18)), 2_500_000e18, 0.05e18);
    }

    function testFuzz_SplittingAMintNeverGainsWeight(uint256 amount, uint256 part) public {
        amount = bound(amount, 2 * nft.MIN_MINT(), SUPPLY / 2);
        part = bound(part, nft.MIN_MINT(), amount - nft.MIN_MINT());
        uint256 snapshot = vm.snapshotState();
        uint256 single = weightOf(mintFor(alice, amount));
        vm.revertToState(snapshot);

        uint256 split = weightOf(mintFor(alice, part)) + weightOf(mintFor(alice, amount - part));

        assertLe(split, single + 2); // Each mint rounds down by under 1 wei.
    }

    function test_MintCostDoublesAtFiftyMillionWeight() public {
        // Spending 75M multiplied tokens from zero buys exactly 50M weight:
        // 50M + 50M^2 / (2 * 50M) = 75M. 30M Legendary tokens are 75M multiplied tokens.
        mintFor(alice, 30_000_000e18);
        assertApproxEqAbs(nft.weightEverMinted(), 50_000_000e18, 1);
        // Cost per weight is now 2, so 1000 Common tokens buy about 500 weight.
        assertApproxEqRel(weightOf(mintFor(bob, 1000e18)), 500e18, 0.0001e18);
    }

    // Stake and unstake

    function test_StakeAndUnstakeMoveTotalStakedWeight() public {
        uint256 id = mintFor(alice, 5000e18);
        stakeAs(alice, id);
        assertTrue(isStaked(id));
        assertEq(nft.totalStakedWeight(), weightOf(id));

        vm.prank(alice);
        nft.unstake(id);
        assertFalse(isStaked(id));
        assertEq(nft.totalStakedWeight(), 0);
    }

    function test_StakeOnlyByOwner() public {
        uint256 id = mintFor(alice, 5000e18);
        vm.expectRevert(ShidenNFT.NotOwner.selector);
        stakeAs(bob, id);
    }

    function test_StakeTwiceReverts() public {
        uint256 id = mintFor(alice, 5000e18);
        stakeAs(alice, id);
        vm.expectRevert(ShidenNFT.AlreadyStaked.selector);
        stakeAs(alice, id);
    }

    function test_UnstakeOnlyByOwner() public {
        uint256 id = mintFor(alice, 5000e18);
        stakeAs(alice, id);
        vm.expectRevert(ShidenNFT.NotOwner.selector);
        vm.prank(bob);
        nft.unstake(id);
    }

    function test_UnstakeWhenNotStakedReverts() public {
        uint256 id = mintFor(alice, 5000e18);
        vm.expectRevert(ShidenNFT.NotStaked.selector);
        vm.prank(alice);
        nft.unstake(id);
    }

    // Merge

    function testFuzz_MergeAddsWeightExactly(uint256 a, uint256 b) public {
        a = bound(a, nft.MIN_MINT(), SUPPLY / 4);
        b = bound(b, nft.MIN_MINT(), SUPPLY / 4);
        uint256 kept = mintFor(alice, a);
        uint256 burned = mintFor(alice, b);
        uint256 total = weightOf(kept) + weightOf(burned);
        uint256 everMinted = nft.weightEverMinted();

        vm.prank(alice);
        nft.merge(kept, burned);

        assertEq(weightOf(kept), total);
        assertEq(weightOf(burned), 0);
        assertEq(nft.balanceOf(alice), 1);
        assertEq(nft.weightEverMinted(), everMinted);
        vm.expectRevert();
        nft.ownerOf(burned);
    }

    function test_MergeWithItselfReverts() public {
        uint256 id = mintFor(alice, 5000e18);
        vm.expectRevert(ShidenNFT.SameNft.selector);
        vm.prank(alice);
        nft.merge(id, id);
    }

    function test_MergeNeedsBothOwned() public {
        uint256 mine = mintFor(alice, 5000e18);
        uint256 theirs = mintFor(bob, 5000e18);
        vm.expectRevert(ShidenNFT.NotOwner.selector);
        vm.prank(alice);
        nft.merge(mine, theirs);
        vm.expectRevert(ShidenNFT.NotOwner.selector);
        vm.prank(alice);
        nft.merge(theirs, mine);
    }

    function test_MergeNeedsBothUnstaked() public {
        uint256 a = mintFor(alice, 5000e18);
        uint256 b = mintFor(alice, 5000e18);
        stakeAs(alice, b);
        vm.expectRevert(ShidenNFT.StakedNft.selector);
        vm.prank(alice);
        nft.merge(a, b);
        vm.expectRevert(ShidenNFT.StakedNft.selector);
        vm.prank(alice);
        nft.merge(b, a);
    }

    // Transfer and burn

    function test_TransferUnstakesAndSellerKeepsRewards() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        skip(7 days);

        vm.prank(alice);
        nft.transferFrom(alice, bob, id);

        assertFalse(isStaked(id));
        assertEq(nft.totalStakedWeight(), 0);
        assertApproxEqAbs(nft.claimable(alice), 700e18, 1e9);
        assertEq(claimAs(bob, id), 0);
        // Alice no longer has an NFT and still collects by passing any id.
        assertApproxEqAbs(claimAs(alice, id), 700e18, 1e9);
    }

    function test_TransferWorksWhenRewardTokenIsBroken() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        skip(1 days);
        vm.etch(address(kinetiq), address(new BrokenToken()).code);

        vm.prank(alice);
        nft.transferFrom(alice, bob, id);

        assertEq(nft.ownerOf(id), bob);
        assertApproxEqAbs(nft.claimable(alice), 100e18, 1e9);
    }

    function test_BurnUnstakesAndClearsThePosition() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        skip(1 days);

        vm.prank(alice);
        nft.burn(id);

        assertEq(nft.totalStakedWeight(), 0);
        assertEq(weightOf(id), 0);
        assertApproxEqAbs(nft.claimable(alice), 100e18, 1e9);
    }

    function test_BurnOnlyByOwnerOrApproved() public {
        uint256 id = mintFor(alice, 5000e18);
        vm.expectRevert();
        vm.prank(bob);
        nft.burn(id);
    }

    // Rewards

    function test_RewardsStreamOverSevenDays() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);

        skip(3.5 days);
        assertApproxEqAbs(claimAs(alice, id), 350e18, 1e9);
        skip(3.5 days);
        assertApproxEqAbs(claimAs(alice, id), 350e18, 1e9);
        skip(7 days);
        assertEq(claimAs(alice, id), 0);
    }

    function test_RewardsSplitByWeight() public {
        uint256 a = mintFor(alice, 1_000_000e18);
        uint256 b = mintFor(bob, 1_000_000e18);
        stakeAs(alice, a);
        stakeAs(bob, b);
        addRewards(700e18);
        skip(7 days);

        uint256 total = weightOf(a) + weightOf(b);
        assertApproxEqAbs(claimAs(alice, a), 700e18 * weightOf(a) / total, 1e9);
        assertApproxEqAbs(claimAs(bob, b), 700e18 * weightOf(b) / total, 1e9);
    }

    function test_StreamPausesBelowMinimumStakedWeight() public {
        uint256 small = mintFor(alice, 100_000e18); // About 175K weight, under 1M.
        stakeAs(alice, small);
        addRewards(700e18);
        skip(30 days);
        assertEq(claimAs(alice, small), 0);
        assertEq(nft.streamSecondsLeft(), 7 days);

        uint256 large = mintFor(bob, 1_000_000e18);
        stakeAs(bob, large);
        skip(7 days);
        uint256 paid = claimAs(alice, small) + claimAs(bob, large);
        assertApproxEqAbs(paid, 700e18, 1e9);
    }

    function test_NewStakerEarnsNothingFromBefore() public {
        uint256 a = mintFor(alice, 1_000_000e18);
        uint256 b = mintFor(bob, 1_000_000e18);
        stakeAs(alice, a);
        addRewards(700e18);
        skip(3.5 days);

        stakeAs(bob, b);
        assertEq(claimAs(bob, b), 0);
        skip(3.5 days);

        uint256 total = weightOf(a) + weightOf(b);
        assertApproxEqAbs(claimAs(bob, b), 350e18 * weightOf(b) / total, 1e9);
    }

    function test_NewRewardsAddToWhatIsStillStreaming() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        skip(3.5 days);
        // 350 still streaming with 3.5 days left, plus 350 new: equal amounts, so the end time
        // is halfway between 3.5 and 7 days.
        addRewards(350e18);
        assertEq(nft.streamSecondsLeft(), 5.25 days);
        assertApproxEqAbs(nft.rewardRate(), 700e18 / uint256(5.25 days), 1);

        skip(5.25 days);
        assertApproxEqAbs(claimAs(alice, id), 1050e18, 1e9);
    }

    function test_FirstDepositStreamsOverSevenDays() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        assertEq(nft.streamSecondsLeft(), 7 days);
        assertEq(nft.rewardRate(), 700e18 / uint256(7 days));
    }

    /// Audit finding: zero deposits every hour used to restart the 7 days, so only 63% was paid
    /// after a week. Now they change nothing.
    function test_ZeroDepositsCannotStretchTheStream() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(70_000e18);
        for (uint256 i; i < 7 * 24; i++) {
            skip(1 hours);
            nft.addRewards(0);
        }
        assertApproxEqAbs(claimAs(alice, id), 70_000e18, 1e9);
    }

    /// Dust deposits every hour move the end time only by their tiny share of the total.
    function test_DustDepositsBarelyStretchTheStream() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(70_000e18);
        for (uint256 i; i < 7 * 24; i++) {
            skip(1 hours);
            addRewards(1);
        }
        assertGt(claimAs(alice, id), 70_000e18 * 9999 / 10_000);
    }

    function testFuzz_ZeroDepositChangesNothing(uint256 deposit, uint256 wait) public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(bound(deposit, 1, 1_000_000e18));
        uint256 rate = nft.rewardRate();
        wait = bound(wait, 0, 8 days);
        skip(wait);
        nft.addRewards(0);
        // The stream simply ran for `wait`: same rate, same end time.
        uint256 left = wait < 7 days ? 7 days - wait : 0;
        assertEq(nft.streamSecondsLeft(), left);
        if (left > 0) assertEq(nft.rewardRate(), rate);
    }

    /// A deposit never brings the end time sooner and never pushes it past 7 days.
    function testFuzz_EndTimeOnlyMovesOutUpToSevenDays(uint256 first, uint256 second, uint256 wait)
        public
    {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(bound(first, 0, 1_000_000e18));
        skip(bound(wait, 0, 8 days));
        nft.addRewards(0); // Moves the stream to now without changing it.
        uint256 left = nft.streamSecondsLeft();
        addRewards(bound(second, 0, 1_000_000e18));
        assertGe(nft.streamSecondsLeft(), left);
        assertLe(nft.streamSecondsLeft(), 7 days);
    }

    function testFuzz_RewardsPaidNeverExceedDeposit(
        uint256 deposit,
        uint256 aliceTokens,
        uint256 bobTokens,
        uint256 bobJoins,
        uint256 aliceLeaves
    ) public {
        deposit = bound(deposit, 0, 1_000_000e18);
        aliceTokens = bound(aliceTokens, 1_000_000e18, 10_000_000e18); // Always above 1M weight.
        bobTokens = bound(bobTokens, nft.MIN_MINT(), 10_000_000e18);
        bobJoins = bound(bobJoins, 0, 14 days);
        aliceLeaves = bound(aliceLeaves, 0, 14 days);
        uint256 a = mintFor(alice, aliceTokens);
        uint256 b = mintFor(bob, bobTokens);
        stakeAs(alice, a);
        addRewards(deposit);

        skip(bobJoins);
        stakeAs(bob, b);
        skip(aliceLeaves);
        uint256 paid = claimAs(alice, a);
        skip(14 days);
        paid += claimAs(alice, a) + claimAs(bob, b);

        assertLe(paid, deposit);
        // Alice stays staked and above 1M weight throughout, so all but dust is paid.
        assertApproxEqAbs(paid, deposit, 1e9);
    }

    function test_ClaimWithNothingOwedPaysZero() public {
        assertEq(claimAs(alice, 12345), 0);
    }

    function multiplierBps(uint256 amount) internal pure returns (uint256) {
        if (amount >= 1_000_000e18) return 25_000;
        if (amount >= 100_000e18) return 17_500;
        if (amount >= 10_000e18) return 12_500;
        return 10_000;
    }

    // Earned view

    function test_EarnedIsWhatAClaimPays() public {
        uint256 a = mintFor(alice, 1_000_000e18);
        uint256 b = mintFor(bob, 3_000_000e18);
        stakeAs(alice, a);
        stakeAs(bob, b);
        addRewards(700e18);
        vm.warp(block.timestamp + 2 days);
        uint256 earnedA = nft.earned(a);
        uint256 earnedB = nft.earned(b);
        assertGt(earnedA, 0);
        assertEq(claimAs(alice, a), earnedA);
        assertEq(nft.earned(a), 0);
        assertEq(nft.earned(b), earnedB);
        assertEq(claimAs(bob, b), earnedB);
    }

    function test_EarnedStopsWhenTheStreamEnds() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        addRewards(700e18);
        vm.warp(block.timestamp + 7 days);
        uint256 atEnd = nft.earned(id);
        vm.warp(block.timestamp + 30 days);
        assertEq(nft.earned(id), atEnd);
        assertEq(claimAs(alice, id), atEnd);
    }

    function test_EarnedIsZeroWhenNotStaked() public {
        uint256 id = mintFor(alice, 1_000_000e18);
        stakeAs(alice, id);
        stakeAs(bob, mintFor(bob, 1_000_000e18)); // Keeps the stream running.
        addRewards(700e18);
        vm.warp(block.timestamp + 1 days);
        vm.prank(alice);
        nft.unstake(id);
        vm.warp(block.timestamp + 1 days);
        assertEq(nft.earned(id), 0);
        assertEq(nft.earned(999), 0);
    }

    function test_EarnedDoesNotGrowWhileTheStreamIsPaused() public {
        uint256 id = mintFor(alice, 100_000e18);
        stakeAs(alice, id);
        assertLt(nft.totalStakedWeight(), nft.MIN_STAKED_WEIGHT());
        addRewards(700e18);
        vm.warp(block.timestamp + 3 days);
        assertEq(nft.earned(id), 0);
    }

    function testFuzz_EarnedMatchesClaim(
        uint256 amount,
        uint32 wait,
        uint256 weightA,
        uint256 weightB
    ) public {
        amount = bound(amount, 0, 10_000e18);
        weightA = bound(weightA, 1000e18, 5_000_000e18);
        weightB = bound(weightB, 1000e18, 5_000_000e18);
        uint256 a = mintFor(alice, weightA);
        uint256 b = mintFor(bob, weightB);
        stakeAs(alice, a);
        stakeAs(bob, b);
        addRewards(amount);
        vm.warp(block.timestamp + bound(wait, 0, 10 days));
        uint256 expected = nft.earned(a);
        assertEq(claimAs(alice, a), expected);
    }
}

/// @notice Random mints, stakes, transfers, merges, burns, deposits and claims by three users.
contract ShidenNFTHandler is Test {
    Shiden public token = new Shiden(address(this));
    Shiden public kinetiq = new Shiden(address(this));
    address public inventory = makeAddr("inventory");
    ShidenNFT public nft =
        new ShidenNFT(makeAddr("multisig"), token, IERC20(address(kinetiq)), inventory);
    address[3] public users = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];

    uint256 public multipliedSpent;
    uint256 public destroyed;
    uint256 public recycled;
    uint256 public burnedWeight;
    uint256 public rewardsAdded;
    uint256 public rewardsPaid;

    constructor() {
        for (uint256 i; i < 3; i++) {
            assertTrue(token.transfer(users[i], SUPPLY / 4));
        }
        // Start above the 1M staked minimum, so runs exercise streaming from the first call.
        vm.startPrank(users[0]);
        token.approve(address(nft), 1_000_000e18);
        nft.stake(nft.mint(1_000_000e18));
        vm.stopPrank();
        multipliedSpent = 2_500_000e18;
        destroyed = 500_000e18;
        recycled = 500_000e18;
    }

    function mint(uint256 user, uint256 amount) external {
        address minter = users[user % 3];
        uint256 balance = token.balanceOf(minter);
        if (balance < nft.MIN_MINT()) return;
        amount = bound(amount, nft.MIN_MINT(), Math.min(balance, 3_000_000e18));
        vm.startPrank(minter);
        token.approve(address(nft), amount);
        nft.mint(amount);
        vm.stopPrank();

        uint256 bps = amount >= 1_000_000e18
            ? 25_000
            : amount >= 100_000e18 ? 17_500 : amount >= 10_000e18 ? 12_500 : 10_000;
        multipliedSpent += amount * bps / 10_000;
        destroyed += amount - amount / 2;
        recycled += amount / 2;
    }

    function stake(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0 || isStaked(id)) return;
        vm.prank(nft.ownerOf(id));
        nft.stake(id);
    }

    function unstake(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0 || !isStaked(id)) return;
        vm.prank(nft.ownerOf(id));
        nft.unstake(id);
    }

    function transfer(uint256 seed, uint256 to) external {
        uint256 id = liveId(seed);
        if (id == 0) return;
        address owner = nft.ownerOf(id);
        vm.prank(owner);
        nft.transferFrom(owner, users[to % 3], id);
    }

    function merge(uint256 seedA, uint256 seedB) external {
        uint256 a = liveId(seedA);
        uint256 b = liveId(seedB);
        if (a == 0 || b == 0 || a == b || isStaked(a) || isStaked(b)) return;
        address owner = nft.ownerOf(a);
        if (nft.ownerOf(b) != owner) return;
        vm.prank(owner);
        nft.merge(a, b);
    }

    function burn(uint256 seed) external {
        uint256 id = liveId(seed);
        if (id == 0) return;
        (uint256 weight,,) = nft.positions(id);
        vm.prank(nft.ownerOf(id));
        nft.burn(id);
        burnedWeight += weight;
    }

    function addRewards(uint256 amount) external {
        amount = bound(amount, 0, 10_000e18);
        kinetiq.approve(address(nft), amount);
        nft.addRewards(amount);
        rewardsAdded += amount;
    }

    function claim(uint256 user, uint256 seed) external {
        address claimer = users[user % 3];
        uint256 id = bound(seed, 0, nft.lastId() + 1);
        uint256 before = kinetiq.balanceOf(claimer);
        vm.prank(claimer);
        nft.claim(id);
        rewardsPaid += kinetiq.balanceOf(claimer) - before;
    }

    function wait(uint256 secondsPassed) external {
        skip(bound(secondsPassed, 0, 3 days));
    }

    /// Picks an existing NFT, or returns 0 if there is none.
    function liveId(uint256 seed) public view returns (uint256) {
        uint256 last = nft.lastId();
        if (last == 0) return 0;
        uint256 start = seed % last;
        for (uint256 i; i < last; i++) {
            uint256 id = (start + i) % last + 1;
            if (exists(id)) return id;
        }
        return 0;
    }

    function exists(uint256 id) public view returns (bool) {
        (uint256 weight,,) = nft.positions(id);
        return weight > 0;
    }

    function isStaked(uint256 id) public view returns (bool staked) {
        (, staked,) = nft.positions(id);
    }
}

contract ShidenNFTInvariantTest is Test {
    ShidenNFTHandler handler = new ShidenNFTHandler();
    ShidenNFT nft = handler.nft();
    Shiden token = handler.token();
    Shiden kinetiq = handler.kinetiq();

    function setUp() public {
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](9);
        actions[0] = handler.mint.selector;
        actions[1] = handler.stake.selector;
        actions[2] = handler.unstake.selector;
        actions[3] = handler.transfer.selector;
        actions[4] = handler.merge.selector;
        actions[5] = handler.burn.selector;
        actions[6] = handler.addRewards.selector;
        actions[7] = handler.claim.selector;
        actions[8] = handler.wait.selector;
        targetSelector(FuzzSelector(address(handler), actions));
    }

    /// Rule 1.
    function invariant_SupplyNeverIncreases() public view {
        assertEq(token.totalSupply(), SUPPLY - handler.destroyed());
    }

    /// Rule 2: weight follows the curve, W + W^2 / (2 * SCALE) <= multiplied tokens spent.
    function invariant_WeightFollowsTheCurve() public view {
        uint256 weight = nft.weightEverMinted();
        assertLe(weight * (2 * SCALE + weight), 2 * SCALE * handler.multipliedSpent());
        assertLe(weight, MAX_WEIGHT_EVER);
    }

    /// Rule 3.
    function invariant_BurnsDestroyHalfAndRecycleTheRest() public view {
        assertEq(token.balanceOf(handler.inventory()), handler.recycled());
        assertGe(handler.destroyed(), handler.recycled());
    }

    /// Rule 4: the NFT contract never holds tokens it could hand back.
    function invariant_NftNeverHoldsTokens() public view {
        assertEq(token.balanceOf(address(nft)), 0);
    }

    /// Rule 5.
    /// Everything the contract owes or still has to stream fits in its balance.
    function invariant_RewardsPaidNeverExceedReceived() public view {
        assertLe(handler.rewardsPaid(), handler.rewardsAdded());
        uint256 owed = nft.streamSecondsLeft() * nft.rewardRate();
        for (uint256 i; i < 3; i++) {
            owed += nft.claimable(handler.users(i));
        }
        for (uint256 id = 1; id <= nft.lastId(); id++) {
            (uint256 weight, bool staked, uint256 paid) = nft.positions(id);
            if (staked) owed += weight * (nft.rewardPerWeight() - paid) / 1e18;
        }
        assertLe(owed, kinetiq.balanceOf(address(nft)));
    }

    /// Rule 12, plus staked weight bookkeeping.
    function invariant_WeightIsConserved() public view {
        uint256 live;
        uint256 staked;
        for (uint256 id = 1; id <= nft.lastId(); id++) {
            (uint256 weight, bool isStaked,) = nft.positions(id);
            live += weight;
            if (isStaked) staked += weight;
        }
        assertEq(live + handler.burnedWeight(), nft.weightEverMinted());
        assertEq(staked, nft.totalStakedWeight());
    }
}
