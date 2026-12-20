// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Imported only so the artifact is built: tests deploy it by name. Unlike PositionManager it
// compiles without via-IR, as Uniswap ships it.
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
