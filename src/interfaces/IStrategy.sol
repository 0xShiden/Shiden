// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @notice A treasury strategy. Each is audited and approved before it can hold principal.
interface IStrategy {
    /// @notice Puts `amount` of `asset`, already sent by the treasury, to work.
    function deposit(address asset, uint256 amount) external;

    /// @notice Sends `amount` of `asset` principal back to the treasury.
    function withdraw(address asset, uint256 amount) external;

    /// @notice Sends the fees and rewards earned in `asset` to the treasury. Never principal.
    function harvest(address asset) external;
}
