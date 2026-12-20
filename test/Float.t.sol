// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";
import {Shiden} from "src/Shiden.sol";
import {Float} from "src/Float.sol";

contract FloatTest is Test {
    address multisig = makeAddr("multisig");
    address maker = makeAddr("maker");
    Shiden token = new Shiden(address(this));
    Float float = new Float(multisig);

    function setUp() public {
        assertTrue(token.transfer(address(float), 1000e18));
    }

    function approve(address who) internal {
        vm.prank(multisig);
        float.approveMarketMaker(who);
    }

    function release(address who, uint256 amount) internal {
        vm.prank(who);
        float.release(IERC20(address(token)), amount);
    }

    function test_MarketMakerGoesLiveAfter24Hours() public {
        approve(maker);
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(maker, 1);
        skip(24 hours - 1);
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(maker, 1);
        skip(1);
        release(maker, 400e18);
        assertEq(token.balanceOf(maker), 400e18);
        assertEq(token.balanceOf(address(float)), 600e18);
    }

    function test_OnlyApprovedMarketMakersTakeTokens() public {
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(multisig, 1); // Not even the multisig.
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(maker, 1);
    }

    function test_RemovalIsImmediate() public {
        approve(maker);
        skip(24 hours);
        vm.prank(multisig);
        float.removeMarketMaker(maker);
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(maker, 1);
    }

    function test_ReapprovalRestartsTheDelay() public {
        approve(maker);
        skip(24 hours);
        approve(maker);
        vm.expectRevert(Float.NotLiveMarketMaker.selector);
        release(maker, 1);
    }

    function test_OnlyTheMultisigManagesMarketMakers() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, maker));
        vm.prank(maker);
        float.approveMarketMaker(maker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, maker));
        vm.prank(maker);
        float.removeMarketMaker(maker);
    }

    function test_RenounceIsDisabled() public {
        vm.expectRevert(Float.RenounceDisabled.selector);
        vm.prank(multisig);
        float.renounceOwnership();
    }

    function testFuzz_ReleaseNeverExceedsTheBalance(uint256 amount) public {
        approve(maker);
        skip(24 hours);
        amount = bound(amount, 1000e18 + 1, type(uint128).max);
        vm.expectRevert();
        release(maker, amount);
    }
}
