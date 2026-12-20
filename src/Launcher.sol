// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {ActionConstants} from "@uniswap/v4-periphery/src/libraries/ActionConstants.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {FeeConfig, IVolatilePairHook} from "src/interfaces/IVolatilePairHook.sol";
import {Treasury} from "src/Treasury.sol";

/// @notice Launches the pool in one transaction, all in its constructor: creates the pool
/// through the hook, mints the one-sided launch position to the treasury, then gives up the
/// hook's admin and pool-creation roles. Afterwards it holds nothing and can do nothing.
/// @dev The hook must name this contract as its admin and pool initializer, and the deployer
/// must approve it for LAUNCH_SHIDEN first.
contract Launcher {
    using SafeERC20 for IERC20;

    error OffSpacing();

    int24 public constant TICK_SPACING = 60;
    uint256 public constant LAUNCH_SHIDEN = 50_000_000e18;
    bytes32 private constant DEFAULT_ADMIN_ROLE = 0x00;

    uint256 public immutable positionId;

    /// @param shidenPriceTick Tick of the launch price in KNTQ per Shiden.
    constructor(IVolatilePairHook hook, Treasury treasury, int24 shidenPriceTick) {
        if (shidenPriceTick % TICK_SPACING != 0) revert OffSpacing();
        Currency shiden = Currency.wrap(address(treasury.token()));
        bool shidenIsZero = address(treasury.token()) < address(treasury.kntq());
        PoolKey memory key;
        {
            Currency kntq = Currency.wrap(address(treasury.kntq()));
            key = PoolKey(
                shidenIsZero ? shiden : kntq,
                shidenIsZero ? kntq : shiden,
                LPFeeLibrary.DYNAMIC_FEE_FLAG,
                TICK_SPACING,
                IHooks(address(hook))
            );
        }

        // Every price from launch upward, holding Shiden only. Pool prices are currency1 per
        // currency0, so the tick flips when Shiden is currency1.
        bytes[] memory params = new bytes[](3);
        {
            int24 launchTick = shidenIsZero ? shidenPriceTick : -shidenPriceTick;
            hook.initializePool(key, TickMath.getSqrtPriceAtTick(launchTick), launchConfig());
            (int24 lower, int24 upper) = shidenIsZero
                ? (launchTick, TickMath.maxUsableTick(TICK_SPACING))
                : (TickMath.minUsableTick(TICK_SPACING), launchTick);
            uint128 liquidity = shidenIsZero
                ? LiquidityAmounts.getLiquidityForAmount0(
                    TickMath.getSqrtPriceAtTick(lower),
                    TickMath.getSqrtPriceAtTick(upper),
                    LAUNCH_SHIDEN
                )
                : LiquidityAmounts.getLiquidityForAmount1(
                    TickMath.getSqrtPriceAtTick(lower),
                    TickMath.getSqrtPriceAtTick(upper),
                    LAUNCH_SHIDEN
                );
            // KNTQ max is 0, so the mint can never take KNTQ.
            params[0] = abi.encode(
                key,
                lower,
                upper,
                uint256(liquidity),
                shidenIsZero ? LAUNCH_SHIDEN : 0,
                shidenIsZero ? 0 : LAUNCH_SHIDEN,
                treasury,
                ""
            );
        }

        IPositionManager positionManager = treasury.positionManager();
        positionId = positionManager.nextTokenId();
        IERC20(Currency.unwrap(shiden))
            .safeTransferFrom(msg.sender, address(positionManager), LAUNCH_SHIDEN);
        params[1] = abi.encode(shiden, ActionConstants.OPEN_DELTA, false);
        // Rounding leaves a few wei unused. They go back to the deployer.
        params[2] = abi.encode(shiden, msg.sender);
        positionManager.modifyLiquidities(
            abi.encode(
                abi.encodePacked(
                    uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE), uint8(Actions.SWEEP)
                ),
                params
            ),
            block.timestamp
        );

        hook.renounceRole(hook.POOL_INITIALIZER_ROLE(), address(this));
        hook.renounceRole(DEFAULT_ADMIN_ROLE, address(this));
    }

    /// @notice Launch fee settings (option C). Each side rests at 1% and leans up to 2% (the
    /// other side down to 0%) after moves. Within the block of a move, a trade chasing it pays
    /// up to 1% more, so no fee exceeds 3%. Backrun capture and restore are off (audit L-01).
    function launchConfig() public pure returns (FeeConfig memory) {
        return FeeConfig({
            restingSpreadE6: 20_000,
            backrunCaptureFractionE6: 0,
            midFadeRateE6: 1_000_000,
            maxMidFadeE6: 10_000,
            skewRateE6: 1_000_000,
            maxSkewStepE6: 2500,
            maxSkewE6: 20_000,
            backrunThresholdE6: 10_000,
            restoreFractionE6: 0,
            restoreThresholdE6: 10_000
        });
    }
}
