// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Shiden} from "src/Shiden.sol";
import {Treasury} from "src/Treasury.sol";

/// @notice Spends its KNTQ buying Shiden in the launch pool. Half of what it buys is destroyed
/// and half goes to Inventory. It has no withdrawal.
contract Buyback is Ownable2Step, IUnlockCallback {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    error NotOperator();
    error NotPoolManager();
    error TooLittleOut();
    error PriceImpactTooHigh();
    error RenounceDisabled();

    event OperatorSet(address indexed operator);
    event BoughtBack(uint256 kntqSpent, uint256 shidenOut, uint256 burned, uint256 recycled);

    /// A buyback may raise the Shiden price by at most 2%.
    uint256 public constant MAX_IMPACT_PERCENT = 2;

    Shiden public immutable token;
    IERC20 public immutable kntq;
    Treasury public immutable treasury;
    IPoolManager public immutable poolManager;

    address public operator;

    constructor(address multisig, address operator_, Treasury treasury_, IPoolManager poolManager_)
        Ownable(multisig)
    {
        token = treasury_.token();
        kntq = treasury_.kntq();
        treasury = treasury_;
        poolManager = poolManager_;
        operator = operator_;
        emit OperatorSet(operator_);
    }

    function setOperator(address operator_) external onlyOwner {
        operator = operator_;
        emit OperatorSet(operator_);
    }

    /// @notice Buys Shiden with `kntqIn` KNTQ in the launch pool, then splits it 50/50.
    /// @param minOut The least Shiden to accept, against front-running.
    function buy(uint256 kntqIn, uint256 minOut) external returns (uint256 shidenOut) {
        if (msg.sender != operator) revert NotOperator();
        (PoolKey memory key,) =
            treasury.positionManager().getPoolAndPositionInfo(treasury.launchPositionId());
        (uint160 before,,,) = poolManager.getSlot0(key.toId());

        uint256 kntqSpent;
        (kntqSpent, shidenOut) =
            abi.decode(poolManager.unlock(abi.encode(key, kntqIn)), (uint256, uint256));
        if (shidenOut < minOut) revert TooLittleOut();

        // Compares squared prices without overflow: (high / low)² ≤ 1.02.
        (uint160 afterSwap,,,) = poolManager.getSlot0(key.toId());
        (uint256 high, uint256 low) = afterSwap > before ? (afterSwap, before) : (before, afterSwap);
        if (Math.mulDiv(high, high, low) * 100 > low * (100 + MAX_IMPACT_PERCENT)) {
            revert PriceImpactTooHigh();
        }

        uint256 recycled = shidenOut / 2; // Rounds down, so at least half is destroyed.
        emit BoughtBack(kntqSpent, shidenOut, shidenOut - recycled, recycled);
        token.burn(shidenOut - recycled);
        IERC20(address(token)).safeTransfer(treasury.inventory(), recycled);
    }

    /// @dev Called by the PoolManager inside `unlock`: swaps exactly `kntqIn` KNTQ for Shiden,
    /// pays the KNTQ and takes the Shiden.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (PoolKey memory key, uint256 kntqIn) = abi.decode(data, (PoolKey, uint256));
        bool kntqIsZero = Currency.unwrap(key.currency0) == address(kntq);

        BalanceDelta delta = poolManager.swap(
            key,
            SwapParams(
                kntqIsZero,
                -SafeCast.toInt256(kntqIn),
                kntqIsZero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            ""
        );
        (int128 kntqDelta, int128 shidenDelta) =
            kntqIsZero ? (delta.amount0(), delta.amount1()) : (delta.amount1(), delta.amount0());

        (Currency kntqCurrency, Currency shidenCurrency) =
            kntqIsZero ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        uint256 kntqSpent = uint256(uint128(-kntqDelta));
        uint256 shidenOut = uint256(uint128(shidenDelta));
        poolManager.sync(kntqCurrency);
        kntq.safeTransfer(address(poolManager), kntqSpent);
        poolManager.settle();
        poolManager.take(shidenCurrency, address(this), shidenOut);
        return abi.encode(kntqSpent, shidenOut);
    }

    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }
}
