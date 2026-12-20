// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @notice The part of Uniswap's SwapRouter02 the treasury uses.
interface ISwapRouter {
    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    function exactInput(ExactInputParams calldata params)
        external
        payable
        returns (uint256 amountOut);
}
