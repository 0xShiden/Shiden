// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {VestingWallet} from "@openzeppelin/contracts/finance/VestingWallet.sol";

/// @notice Holds the team's 20M Shiden. Nothing unlocks for half a year after deployment, then
/// it unlocks evenly over the next year and a half. Anyone may call `release`, which pays only
/// the owner, the team multisig. OpenZeppelin's audited VestingWallet does all of it; this adds
/// only two-step ownership and blocks renouncing it.
contract TeamLocker is VestingWallet, Ownable2Step {
    error RenounceDisabled();

    uint64 public constant LOCK = 365 days / 2;
    uint64 public constant VESTING = 365 days * 3 / 2;

    constructor(address team) VestingWallet(team, uint64(block.timestamp) + LOCK, VESTING) {}

    /// @notice Disabled: with no owner, releases would go nowhere and the tokens would be stuck.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    function transferOwnership(address newOwner) public override(Ownable, Ownable2Step) {
        super.transferOwnership(newOwner);
    }

    function _transferOwnership(address newOwner) internal override(Ownable, Ownable2Step) {
        super._transferOwnership(newOwner);
    }
}
