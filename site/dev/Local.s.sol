// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Script, console} from "forge-std/Script.sol";
import {BondDepository} from "src/BondDepository.sol";
import {RedemptionPool} from "src/RedemptionPool.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenLens} from "src/ShidenLens.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

contract TestToken is ERC20 {
    constructor(string memory symbol) ERC20(symbol, symbol) {
        _mint(msg.sender, 10_000_000e18);
    }
}

/// @dev Stands in for WHYPE: send HYPE to `deposit` and receive the same amount, like WETH9.
contract TestWrappedNative is ERC20 {
    constructor() ERC20("WHYPE", "WHYPE") {}

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }
}

/// @notice Local chain only: deploys what the site reads and gives the sender a few NFTs.
/// @dev Not the production deploy. There is no treasury or pool, so "Collect pool fees"
/// cannot be tried here, and the sender stands in as the treasury that bond payments go to.
contract Local is Script {
    function run() external {
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        TestToken kntq = new TestToken("KNTQ");
        TestWrappedNative whype = new TestWrappedNative();
        Shiden token = new Shiden(sender);
        BondDepository depository = new BondDepository(sender, token, kntq, sender);
        ShidenNFT nft = new ShidenNFT(sender, token, kntq, address(depository));
        RedemptionPool pool = new RedemptionPool(nft, kntq);
        ShidenLens lens = new ShidenLens(nft, depository, pool);

        token.transfer(address(depository), 33_000_000e18);
        depository.openMarket(address(kntq), 1_250_000e18, 0.0044e18);
        depository.openMarket(address(whype), 1_250_000e18, 0.0001e18);
        kntq.transfer(address(depository), 2_000e18); // The rebate pot.
        kntq.transfer(address(pool), 50_000e18);

        token.approve(address(nft), type(uint256).max);
        nft.mint(1_500_000e18);
        nft.mint(120_000e18);
        nft.mint(12_400e18);
        nft.mint(8_100e18);
        nft.stake(1);
        nft.stake(2);
        token.approve(address(nft), 0);
        kntq.approve(address(nft), 12_600e18);
        nft.addRewards(12_600e18);
        // One bond, so "My bonds" has a row to show and claim.
        kntq.approve(address(depository), 50e18);
        depository.buy(address(kntq), 10_000e18, 0.0045e18);
        vm.stopBroadcast();

        console.log("VITE_SHIDEN=%s", address(token));
        console.log("VITE_NFT=%s", address(nft));
        console.log("VITE_BOND_DEPOSITORY=%s", address(depository));
        console.log("VITE_REDEMPTION_POOL=%s", address(pool));
        console.log("VITE_LENS=%s", address(lens));
        console.log("VITE_TREASURY=%s", sender);
        console.log("VITE_KNTQ=%s", address(kntq));
        console.log("VITE_WHYPE=%s", address(whype));
    }
}
