// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IStrategy} from "src/interfaces/IStrategy.sol";
import {LiquidityPositions} from "src/LiquidityPositions.sol";
import {Treasury} from "src/Treasury.sol";

/// @notice Treasury strategy that holds principal as Uniswap v4 liquidity. The treasury's owner
/// opens and closes positions in any pool, except ones holding Shiden or whose hook could take a
/// cut of liquidity or block its removal. Fees are collected apart from principal, and only fees
/// are ever harvested.
contract UniswapV4Strategy is IStrategy, LiquidityPositions {
    using SafeERC20 for IERC20;

    error NotTreasury();
    error NotManager();
    error NotPrincipal();
    error PoolNotAllowed();
    error UnknownPosition();

    event Opened(uint256 indexed tokenId);
    event Closed(uint256 indexed tokenId);
    event FeesCollected(uint256 indexed tokenId, uint256 amount0, uint256 amount1);

    /// Hook permissions that let a hook take part of the liquidity added or removed, or revert
    /// when liquidity is removed.
    uint160 public constant FORBIDDEN_HOOK_FLAGS = Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;

    Treasury public immutable treasury;
    address public immutable token;

    /// Collected fees per asset, waiting to be harvested. Never principal.
    mapping(address asset => uint256) public fees;
    /// Open positions, as PositionManager token ids.
    uint256[] public positions;

    constructor(Treasury treasury_) LiquidityPositions(treasury_.positionManager()) {
        treasury = treasury_;
        token = address(treasury_.token());
    }

    modifier onlyTreasury() {
        if (msg.sender != address(treasury)) revert NotTreasury();
        _;
    }

    /// The treasury's owner, so control follows the treasury's two-step ownership transfers.
    modifier onlyManager() {
        if (msg.sender != treasury.owner()) revert NotManager();
        _;
    }

    /// @notice Principal arrives idle. The manager decides where it goes.
    function deposit(address, uint256) external onlyTreasury {}

    /// @notice Sends idle principal back to the treasury. Close positions first to free more.
    function withdraw(address asset, uint256 amount) external onlyTreasury {
        if (amount > principal(asset)) revert NotPrincipal();
        IERC20(asset).safeTransfer(address(treasury), amount);
    }

    /// @notice Collects every position's fees, then sends all fees in `asset` to the treasury.
    function harvest(address asset) external onlyTreasury {
        for (uint256 i; i < positions.length; i++) {
            _collectFees(positions[i]);
        }
        uint256 amount = fees[asset];
        fees[asset] = 0;
        IERC20(asset).safeTransfer(address(treasury), amount);
    }

    /// @notice Opens a position from idle principal. `liquidity` and the maximum amounts come
    /// from the caller, so a moved price makes it revert instead of paying more.
    function open(
        PoolKey calldata key,
        int24 tickLower,
        int24 tickUpper,
        uint256 liquidity,
        uint128 amount0Max,
        uint128 amount1Max,
        uint256 deadline
    ) external onlyManager returns (uint256 tokenId) {
        address currency0 = Currency.unwrap(key.currency0);
        address currency1 = Currency.unwrap(key.currency1);
        // Native currency is never principal: bonds take only ERC-20s.
        if (
            currency0 == address(0) || currency0 == token || currency1 == token
                || uint160(address(key.hooks)) & FORBIDDEN_HOOK_FLAGS != 0
        ) revert PoolNotAllowed();
        if (amount0Max > principal(currency0) || amount1Max > principal(currency1)) {
            revert NotPrincipal();
        }

        tokenId = _mint(
            key, tickLower, tickUpper, liquidity, amount0Max, amount1Max, deadline, address(this)
        );
        positions.push(tokenId);
        emit Opened(tokenId);
    }

    /// @notice Collects a position's fees, then removes all its liquidity as idle principal.
    function close(uint256 tokenId, uint128 amount0Min, uint128 amount1Min, uint256 deadline)
        external
        onlyManager
    {
        uint256 last = positions.length;
        uint256 i;
        while (i < last && positions[i] != tokenId) i++;
        if (i == last) revert UnknownPosition();
        positions[i] = positions[last - 1];
        positions.pop();

        _collectFees(tokenId);
        _burn(tokenId, amount0Min, amount1Min, deadline, address(this));
        emit Closed(tokenId);
    }

    /// @notice Idle `asset` held here that is principal, not fees.
    function principal(address asset) public view returns (uint256) {
        return IERC20(asset).balanceOf(address(this)) - fees[asset];
    }

    function positionCount() external view returns (uint256) {
        return positions.length;
    }

    /// @dev Fees are taken apart from principal before any liquidity leaves, and recorded as the
    /// exact balance change.
    function _collectFees(uint256 tokenId) internal {
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(tokenId);
        IERC20 c0 = IERC20(Currency.unwrap(key.currency0));
        IERC20 c1 = IERC20(Currency.unwrap(key.currency1));
        uint256 before0 = c0.balanceOf(address(this));
        uint256 before1 = c1.balanceOf(address(this));
        _collect(tokenId, address(this));
        uint256 amount0 = c0.balanceOf(address(this)) - before0;
        uint256 amount1 = c1.balanceOf(address(this)) - before1;
        fees[address(c0)] += amount0;
        fees[address(c1)] += amount1;
        emit FeesCollected(tokenId, amount0, amount1);
    }
}
