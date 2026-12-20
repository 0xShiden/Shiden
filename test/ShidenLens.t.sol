// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {BondDepository} from "src/BondDepository.sol";
import {RedemptionPool} from "src/RedemptionPool.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenLens} from "src/ShidenLens.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

contract ShidenLensTest is Test {
    address multisig = makeAddr("multisig");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    Shiden token = new Shiden(address(this));
    Shiden kntq = new Shiden(address(this)); // Any plain 18-decimal ERC-20 stands in for KNTQ.
    Shiden other = new Shiden(address(this)); // A second bond asset.
    BondDepository bonds =
        new BondDepository(multisig, token, IERC20(address(kntq)), makeAddr("treasury"));
    ShidenNFT nft = new ShidenNFT(multisig, token, IERC20(address(kntq)), address(bonds));
    RedemptionPool pool = new RedemptionPool(nft, IERC20(address(kntq)));
    ShidenLens lens = new ShidenLens(nft, bonds, pool);

    function setUp() public {
        assertTrue(token.transfer(address(bonds), 10_000_000e18));
        assertTrue(kntq.transfer(address(pool), 1000e18));
        vm.startPrank(multisig);
        bonds.openMarket(address(kntq), 1_000_000e18, 1e15);
        bonds.openMarket(address(other), 1_000_000e18, 2e15);
        vm.stopPrank();
        assertTrue(kntq.transfer(alice, 1_000_000e18));
        vm.prank(alice);
        kntq.approve(address(bonds), type(uint256).max);
    }

    function mintFor(address user, uint256 amount) internal returns (uint256 id) {
        assertTrue(token.transfer(user, amount));
        vm.startPrank(user);
        token.approve(address(nft), amount);
        id = nft.mint(amount);
        vm.stopPrank();
    }

    function test_NftsOfListsOnlyTheHoldersLiveNfts() public {
        uint256 a1 = mintFor(alice, 1_000_000e18);
        mintFor(bob, 2_000_000e18);
        uint256 a2 = mintFor(alice, 3_000_000e18);
        uint256 a3 = mintFor(alice, 5000e18);
        vm.prank(alice);
        nft.stake(a2);
        kntq.approve(address(nft), 700e18);
        nft.addRewards(700e18);
        vm.warp(block.timestamp + 1 days);
        vm.startPrank(alice);
        nft.approve(address(pool), a3);
        pool.redeem(a3, 0); // Burns it.
        vm.stopPrank();

        ShidenLens.Nft[] memory list = lens.nftsOf(alice, 0, type(uint256).max);
        assertEq(list.length, 2);
        assertEq(list[0].id, a1);
        assertEq(list[1].id, a2);
        for (uint256 i; i < 2; i++) {
            (uint256 weight, bool staked,) = nft.positions(list[i].id);
            assertEq(list[i].weight, weight);
            assertEq(list[i].staked, staked);
            assertEq(list[i].earned, nft.earned(list[i].id));
            assertEq(list[i].redeemQuote, pool.quote(list[i].id));
        }
        assertTrue(list[1].staked);
        assertGt(list[1].earned, 0);
        assertGt(list[0].redeemQuote, 0);
    }

    function test_NftsOfPagesThroughIds() public {
        for (uint256 i; i < 5; i++) {
            mintFor(alice, 1000e18);
        }
        assertEq(lens.nftsOf(alice, 2, 3).length, 2);
        assertEq(lens.nftsOf(alice, 2, 3)[0].id, 2);
        assertEq(lens.nftsOf(alice, 5, 100).length, 1);
        assertEq(lens.nftsOf(alice, 6, 100).length, 0);
        assertEq(lens.nftsOf(alice, 4, 3).length, 0);
        assertEq(lens.nftsOf(bob, 1, 5).length, 0);
    }

    function test_BondsOfMatchesTheDepository() public {
        vm.startPrank(alice);
        bonds.buy(address(kntq), 10_000e18, type(uint256).max);
        bonds.buy(address(kntq), 20_000e18, type(uint256).max);
        vm.stopPrank();
        vm.warp(block.timestamp + 2 days);
        ShidenLens.Bond[] memory list = lens.bondsOf(alice);
        assertEq(list.length, 2);
        for (uint256 i; i < 2; i++) {
            ShidenLens.Bond memory b = list[i];
            assertEq(b.id, i + 1);
            (
                ,
                uint256 payout,
                uint256 claimed,
                uint256 start,
                uint256 rebate,
                uint256 rebateClaimed
            ) = bonds.bonds(b.id);
            (uint256 claimable, uint256 rebateClaimable) = bonds.claimable(b.id);
            assertEq(b.payout, payout);
            assertEq(b.claimed, claimed);
            assertEq(b.start, start);
            assertEq(b.rebate, rebate);
            assertEq(b.rebateClaimed, rebateClaimed);
            assertEq(b.claimable, claimable);
            assertEq(b.rebateClaimable, rebateClaimable);
        }
        assertEq(list[1].payout, 20_000e18);
        assertGt(list[0].claimable, 0);
        assertEq(lens.bondsOf(bob).length, 0);
    }

    function test_MarketsShowsOpenAndClosedWithoutReverting() public {
        vm.prank(alice);
        bonds.buy(address(kntq), 10_000e18, type(uint256).max);
        vm.prank(multisig);
        bonds.closeMarket(address(other));

        address[] memory assets = new address[](3);
        assets[0] = address(kntq);
        assets[1] = address(other);
        assets[2] = makeAddr("never opened");
        ShidenLens.Market[] memory list = lens.markets(assets);

        assertEq(list[0].asset, address(kntq));
        assertEq(list[0].capacity, 1_000_000e18);
        assertEq(list[0].sold, 10_000e18);
        assertEq(list[0].roundEnd, block.timestamp + bonds.ROUND());
        assertEq(list[0].price, bonds.price(address(kntq)));
        for (uint256 i = 1; i < 3; i++) {
            assertEq(list[i].asset, assets[i]);
            assertEq(list[i].capacity, 0);
            assertEq(list[i].price, 0);
        }
    }

    function test_AnEndedRoundShowsNothingSold() public {
        vm.prank(alice);
        bonds.buy(address(kntq), 10_000e18, type(uint256).max);
        address[] memory assets = new address[](1);
        assets[0] = address(kntq);
        vm.warp(block.timestamp + bonds.ROUND() - 1);
        assertEq(lens.markets(assets)[0].sold, 10_000e18);
        vm.warp(block.timestamp + 1);
        assertEq(lens.markets(assets)[0].sold, 0);
        assertEq(lens.markets(assets)[0].price, bonds.price(address(kntq)));
    }
}
