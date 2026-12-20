// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {ActionConstants} from "@uniswap/v4-periphery/src/libraries/ActionConstants.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

/// @notice Opens, closes and collects fees on Uniswap v4 positions through Uniswap's own
/// PositionManager, which holds every position as an NFT owned by this contract.
abstract contract LiquidityPositions {
    using SafeERC20 for IERC20;

    IPositionManager public immutable positionManager;

    constructor(IPositionManager positionManager_) {
        positionManager = positionManager_;
    }

    /// @dev Pays for the position from the PositionManager's own balance, so no Permit2 approval
    /// is needed. Whatever the position does not use goes to `refundTo`.
    function _mint(
        PoolKey memory key,
        int24 tickLower,
        int24 tickUpper,
        uint256 liquidity,
        uint128 amount0Max,
        uint128 amount1Max,
        uint256 deadline,
        address refundTo
    ) internal returns (uint256 tokenId) {
        tokenId = positionManager.nextTokenId();
        IERC20(Currency.unwrap(key.currency0)).safeTransfer(address(positionManager), amount0Max);
        IERC20(Currency.unwrap(key.currency1)).safeTransfer(address(positionManager), amount1Max);

        bytes[] memory params = new bytes[](5);
        params[0] = abi.encode(
            key, tickLower, tickUpper, liquidity, amount0Max, amount1Max, address(this), ""
        );
        params[1] = abi.encode(key.currency0, ActionConstants.OPEN_DELTA, false);
        params[2] = abi.encode(key.currency1, ActionConstants.OPEN_DELTA, false);
        params[3] = abi.encode(key.currency0, refundTo);
        params[4] = abi.encode(key.currency1, refundTo);
        bytes memory actions = abi.encodePacked(
            uint8(Actions.MINT_POSITION),
            uint8(Actions.SETTLE),
            uint8(Actions.SETTLE),
            uint8(Actions.SWEEP),
            uint8(Actions.SWEEP)
        );
        positionManager.modifyLiquidities(abi.encode(actions, params), deadline);
    }

    /// @dev Removes all liquidity, with any fees not yet collected, and destroys the position.
    function _burn(
        uint256 tokenId,
        uint128 amount0Min,
        uint128 amount1Min,
        uint256 deadline,
        address recipient
    ) internal {
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(tokenId);
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, amount0Min, amount1Min, "");
        params[1] = abi.encode(key.currency0, key.currency1, recipient);
        bytes memory actions =
            abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        positionManager.modifyLiquidities(abi.encode(actions, params), deadline);
    }

    /// @dev Removing zero liquidity pays out only the fees earned so far.
    function _collect(uint256 tokenId, address recipient) internal {
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(tokenId);
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint256(0), uint128(0), uint128(0), "");
        params[1] = abi.encode(key.currency0, key.currency1, recipient);
        bytes memory actions =
            abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        positionManager.modifyLiquidities(abi.encode(actions, params), block.timestamp);
    }
}
