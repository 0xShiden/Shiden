// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Test} from "forge-std/Test.sol";
import {Shiden} from "src/Shiden.sol";
import {TeamLocker} from "src/TeamLocker.sol";

contract TeamLockerTest is Test {
    uint256 constant TEAM = 20_000_000e18;
    address team = makeAddr("teamMultisig");
    Shiden token = new Shiden(address(this));
    TeamLocker locker;
    uint256 deployedAt;

    function setUp() public {
        deployedAt = block.timestamp;
        locker = new TeamLocker(team);
        assertTrue(token.transfer(address(locker), TEAM));
    }

    function release() internal {
        vm.prank(makeAddr("anyone"));
        locker.release(address(token));
    }

    function test_Schedule() public view {
        assertEq(locker.start(), deployedAt + 182.5 days);
        assertEq(locker.duration(), 547.5 days);
        assertEq(locker.end(), deployedAt + 730 days); // Two years.
        assertEq(locker.owner(), team);
    }

    function test_NothingUnlocksForHalfAYear() public {
        skip(182.5 days);
        assertEq(locker.releasable(address(token)), 0);
        release();
        assertEq(token.balanceOf(team), 0);
        skip(1);
        assertEq(locker.releasable(address(token)), TEAM / 547.5 days);
    }

    function test_UnlocksEvenlyThenAll() public {
        skip(182.5 days + 547.5 days / 2);
        release();
        assertEq(token.balanceOf(team), TEAM / 2);
        skip(547.5 days / 2);
        release();
        assertEq(token.balanceOf(team), TEAM);
        assertEq(token.balanceOf(address(locker)), 0);
        skip(365 days);
        release();
        assertEq(token.balanceOf(team), TEAM);
    }

    /// Anyone can release; only the owner ever receives, even after ownership moves.
    function test_OwnershipMovesInTwoSteps() public {
        address next = makeAddr("nextMultisig");
        vm.prank(team);
        locker.transferOwnership(next);
        assertEq(locker.owner(), team); // Not yet accepted.
        vm.prank(next);
        locker.acceptOwnership();
        assertEq(locker.owner(), next);
        assertEq(locker.pendingOwner(), address(0)); // The old offer is used up.

        skip(730 days);
        release();
        assertEq(token.balanceOf(next), TEAM);
        assertEq(token.balanceOf(team), 0);
    }

    function test_OnlyTheOwnerMovesOwnership() public {
        address stranger = makeAddr("stranger");
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger)
        );
        vm.prank(stranger);
        locker.transferOwnership(stranger);
    }

    function test_RenounceIsDisabled() public {
        vm.expectRevert(TeamLocker.RenounceDisabled.selector);
        vm.prank(team);
        locker.renounceOwnership();
    }

    /// At any time, released plus held is exactly 20M, and released never runs ahead of the
    /// schedule.
    function testFuzz_NeverAheadOfSchedule(uint256 first, uint256 second) public {
        first = bound(first, 0, 800 days);
        second = bound(second, 0, 800 days);
        for (uint256 i; i < 2; i++) {
            skip(i == 0 ? first : second);
            release();
            uint256 elapsed = block.timestamp - deployedAt;
            uint256 vested = elapsed <= 182.5 days
                ? 0
                : elapsed >= 730 days ? TEAM : TEAM * (elapsed - 182.5 days) / 547.5 days;
            assertEq(token.balanceOf(team), vested);
            assertEq(token.balanceOf(team) + token.balanceOf(address(locker)), TEAM);
        }
    }
}
