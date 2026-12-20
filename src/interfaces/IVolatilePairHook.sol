// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// Same ABI as Uniswap's VolatileFeeConfig. Their struct is compiled with Solidity 0.8.26.
struct FeeConfig {
    uint24 restingSpreadE6;
    uint24 backrunCaptureFractionE6;
    uint24 midFadeRateE6;
    uint24 maxMidFadeE6;
    uint24 skewRateE6;
    uint24 maxSkewStepE6;
    uint24 maxSkewE6;
    uint24 backrunThresholdE6;
    uint24 restoreFractionE6;
    uint24 restoreThresholdE6;
}

/// @notice The parts of Uniswap's VolatilePairHook the launch and tests call.
interface IVolatilePairHook {
    function initialize(address admin, address poolInitializer, address configManager) external;
    function initializePool(PoolKey calldata key, uint160 sqrtPriceX96, FeeConfig calldata config)
        external
        returns (int24);
    function getFee(PoolKey calldata key)
        external
        view
        returns (uint24 zeroForOne, uint24 oneForZero);
    function updateFeeConfig(PoolId poolId, FeeConfig calldata config) external;
    function renounceRole(bytes32 role, address account) external;
    function grantRole(bytes32 role, address account) external;
    function hasRole(bytes32 role, address account) external view returns (bool);
    function upgradeToAndCall(address implementation, bytes calldata data) external payable;
    function POOL_INITIALIZER_ROLE() external view returns (bytes32);
    function CONFIG_MANAGER_ROLE() external view returns (bytes32);
}
