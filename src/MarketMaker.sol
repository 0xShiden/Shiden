// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {PositionInfo} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {LiquidityPositions} from "src/LiquidityPositions.sol";
import {Treasury} from "src/Treasury.sol";
import {Float} from "src/Float.sol";

/// @notice Puts float Shiden and KNTQ into the launch pool as up to two liquidity positions,
/// all at or above the launch price, and moves them as the price moves. Tokens only ever move
/// between the float and the pool. Fees earned go back to the float with the principal.
contract MarketMaker is Ownable2Step, LiquidityPositions {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    error NotOperator();
    error PriceMoved();
    error BelowLaunch();
    error TooManyRanges();
    error RenounceDisabled();

    event OperatorSet(address indexed operator);
    event Rebalanced(uint256 positions);
    event Closed();

    /// A range of the launch pool and the float tokens to put in it.
    struct Range {
        int24 tickLower;
        int24 tickUpper;
        uint128 shiden;
        uint128 kntq;
    }

    uint256 public constant MAX_RANGES = 2;
    /// The pool price may differ from the operator's expected price by at most 1%.
    uint256 public constant MAX_PRICE_MOVE_PERCENT = 1;

    IERC20 public immutable token;
    IERC20 public immutable kntq;
    Treasury public immutable treasury;
    Float public immutable float;
    IPoolManager public immutable poolManager;

    address public operator;
    /// Open positions, as PositionManager token ids.
    uint256[] public positions;

    constructor(
        address multisig,
        address operator_,
        Treasury treasury_,
        Float float_,
        IPoolManager poolManager_
    ) Ownable(multisig) LiquidityPositions(treasury_.positionManager()) {
        token = IERC20(address(treasury_.token()));
        kntq = treasury_.kntq();
        treasury = treasury_;
        float = float_;
        poolManager = poolManager_;
        operator = operator_;
        emit OperatorSet(operator_);
    }

    modifier onlyOperatorOrOwner() {
        if (msg.sender != operator && msg.sender != owner()) revert NotOperator();
        _;
    }

    function setOperator(address operator_) external onlyOwner {
        operator = operator_;
        emit OperatorSet(operator_);
    }

    /// @notice Closes every position, then opens one per range with float tokens. Tokens a
    /// range cannot use go straight back to the float.
    /// @param expectedSqrtPrice The pool price the caller expects, against front-running.
    function rebalance(Range[] calldata ranges, uint160 expectedSqrtPrice)
        external
        onlyOperatorOrOwner
    {
        if (ranges.length > MAX_RANGES) revert TooManyRanges();
        (PoolKey memory key, int24 launchTick, bool shidenIsZero) = _launchPool();
        uint160 sqrtPrice = _checkPrice(key, expectedSqrtPrice);
        _closeAll();

        for (uint256 i; i < ranges.length; i++) {
            Range calldata r = ranges[i];
            // Shiden's price rises with the tick when it is currency0, and falls when it is
            // currency1, so "at or above the launch price" means opposite sides of the tick.
            if (shidenIsZero ? r.tickLower < launchTick : r.tickUpper > launchTick) {
                revert BelowLaunch();
            }
            float.release(token, r.shiden);
            float.release(kntq, r.kntq);
            (uint128 amount0, uint128 amount1) =
                shidenIsZero ? (r.shiden, r.kntq) : (r.kntq, r.shiden);
            uint256 liquidity = LiquidityAmounts.getLiquidityForAmounts(
                sqrtPrice,
                TickMath.getSqrtPriceAtTick(r.tickLower),
                TickMath.getSqrtPriceAtTick(r.tickUpper),
                amount0,
                amount1
            );
            if (liquidity == 0) {
                // Too little, or only the token this range cannot hold: send it all back.
                token.safeTransfer(address(float), r.shiden);
                kntq.safeTransfer(address(float), r.kntq);
                continue;
            }
            positions.push(
                _mint(
                    key,
                    r.tickLower,
                    r.tickUpper,
                    liquidity,
                    amount0,
                    amount1,
                    block.timestamp,
                    address(float)
                )
            );
        }
        emit Rebalanced(positions.length);
    }

    /// @notice Closes every position and returns everything to the float. Works even after
    /// the float has removed this market maker.
    function close(uint160 expectedSqrtPrice) external onlyOperatorOrOwner {
        (PoolKey memory key,,) = _launchPool();
        _checkPrice(key, expectedSqrtPrice);
        _closeAll();
        emit Closed();
    }

    function positionCount() external view returns (uint256) {
        return positions.length;
    }

    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    /// @dev The launch pool, its launch tick and the token order, read from the treasury's
    /// launch position.
    function _launchPool()
        internal
        view
        returns (PoolKey memory key, int24 launchTick, bool shidenIsZero)
    {
        PositionInfo info;
        (key, info) = positionManager.getPoolAndPositionInfo(treasury.launchPositionId());
        shidenIsZero = Currency.unwrap(key.currency0) == address(token);
        // The launch position spans every price from launch upward.
        launchTick = shidenIsZero ? info.tickLower() : info.tickUpper();
    }

    /// @dev Reverts unless (high / low)² ≤ 1.01, comparing squared prices without overflow.
    function _checkPrice(PoolKey memory key, uint160 expected)
        internal
        view
        returns (uint160 sqrtPrice)
    {
        (sqrtPrice,,,) = poolManager.getSlot0(key.toId());
        (uint256 high, uint256 low) =
            sqrtPrice > expected ? (sqrtPrice, expected) : (expected, sqrtPrice);
        if (low == 0 || Math.mulDiv(high, high, low) * 100 > low * (100 + MAX_PRICE_MOVE_PERCENT)) {
            revert PriceMoved();
        }
    }

    /// @dev Burns every position, sending principal and fees to the float.
    function _closeAll() internal {
        for (uint256 i; i < positions.length; i++) {
            _burn(positions[i], 0, 0, block.timestamp, address(float));
        }
        delete positions;
    }
}
