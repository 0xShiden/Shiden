// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";

/// @notice Shiden token. All 100M are minted at deployment, so supply can only fall.
contract Shiden is ERC20Burnable {
    constructor(address launch) ERC20("Shiden", "SHIDEN") {
        _mint(launch, 100_000_000e18);
    }
}
