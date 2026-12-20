// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {Script, console} from "forge-std/Script.sol";
import {BondDepository} from "src/BondDepository.sol";
import {Buyback} from "src/Buyback.sol";
import {IVolatilePairHook} from "src/interfaces/IVolatilePairHook.sol";
import {ISwapRouter} from "src/interfaces/ISwapRouter.sol";
import {Launcher} from "src/Launcher.sol";
import {MarketMaker} from "src/MarketMaker.sol";
import {RedemptionPool} from "src/RedemptionPool.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenLens} from "src/ShidenLens.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";
import {TeamLocker} from "src/TeamLocker.sol";
import {Treasury} from "src/Treasury.sol";
import {UniswapV4Strategy} from "src/UniswapV4Strategy.sol";
import {Float} from "src/Float.sol";

/// @notice Stands in for Arbitrum's ArbSys in local runs only.
contract ArbSysStandIn {
    function arbBlockNumber() external view returns (uint256) {
        return block.number;
    }
}

/// @notice Deploys and launches the whole protocol on Elysium from one deployer wallet.
///
/// Settings, all required:
///   MULTISIG      owner of every contract, and the hook's fee-settings manager
///   TEAM          receives the locked 20M and the team's fee share
///   OPERATOR      runs the market maker and the buyback (the multisig can change it later)
///   LAUNCH_PRICE  KNTQ per Shiden, 18 decimals (0.001 KNTQ = 1000000000000000)
///
///   forge script script/Deploy.s.sol:Deploy --rpc-url elysium --broadcast --skip-simulation \
///     --account <deployer>
///
/// `--skip-simulation` is required: forge's second simulation runs without the ArbSys
/// stand-in below and estimates about 1.4B gas for the hook. Skipping it lets the Elysium node
/// estimate each transaction itself (the hook needs about 4.2M).
///
/// Every contract is owned by the multisig from its constructor, so the deployer keeps no
/// power. The multisig then sends the calls this script prints.
contract Deploy is Script {
    // Elysium, each checked onchain 2026-12-19.
    uint256 constant ELYSIUM = 99_901;
    address constant ARB_SYS = address(0x64);
    IPoolManager constant POOL_MANAGER = IPoolManager(0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1);
    IPositionManager constant POSITION_MANAGER =
        IPositionManager(0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518);
    ISwapRouter constant SWAP_ROUTER = ISwapRouter(0x2d01411773c8C24805306E89A41F7855C3c4Fe65);
    IERC20 constant KNTQ = IERC20(0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0);

    /// Elysium blocks are about 0.18 s, so this is about 0.9 s.
    uint256 constant MAX_TEMP_FEE_BLOCK_GAP = 5;
    uint256 constant TEAM_SHIDEN = 20_000_000e18;
    uint256 constant INVENTORY_SHIDEN = 30_000_000e18;

    struct Deployment {
        Shiden shiden;
        TeamLocker locker;
        Float float;
        BondDepository bonds;
        ShidenNFT nft;
        RedemptionPool redemptionPool;
        Treasury treasury;
        Buyback buyback;
        MarketMaker marketMaker;
        UniswapV4Strategy strategy;
        IVolatilePairHook hook;
        Launcher launcher;
        ShidenLens lens;
    }

    function run() external returns (Deployment memory d) {
        require(block.chainid == ELYSIUM, "not Elysium");
        address multisig = vm.envAddress("MULTISIG");
        address team = vm.envAddress("TEAM");
        address operator = vm.envAddress("OPERATOR");
        int24 shidenPriceTick = priceTick(vm.envUint("LAUNCH_PRICE"));

        // Elysium's Arbitrum block counter at 0x64 is built into its nodes, so a local copy
        // finds only an invalid opcode there. This stand-in exists only in the local run that
        // forge checks before sending, so the hook behaves there as it will onchain.
        vm.etch(ARB_SYS, type(ArbSysStandIn).runtimeCode);

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        d = deploy(deployer, multisig, team, operator, shidenPriceTick);
        vm.stopBroadcast();

        check(d, deployer, multisig, team, operator);
        report(d, shidenPriceTick);
    }

    /// @notice The launch price's tick, rounded down to the tick spacing, so the pool opens at
    /// or just below the price asked for (by under 0.6%).
    function priceTick(uint256 kntqPerShiden) public pure returns (int24) {
        uint160 sqrtPrice = uint160(Math.sqrt(Math.mulDiv(kntqPerShiden, 1 << 192, 1e18)));
        int24 tick = TickMath.getTickAtSqrtPrice(sqrtPrice);
        int24 spacing = 60;
        int24 down = tick / spacing * spacing;
        return tick < 0 && down != tick ? down - spacing : down;
    }

    /// @dev Order matters: the bond depository stores the treasury's address and the treasury
    /// stores the buyback's, both computed from the deployer's nonce before they exist. The
    /// hook names the Launcher as its admin and pool initializer the same way.
    function deploy(
        address deployer,
        address multisig,
        address team,
        address operator,
        int24 shidenPriceTick
    ) internal returns (Deployment memory d) {
        d.shiden = new Shiden(deployer);
        d.locker = new TeamLocker(team);
        d.float = new Float(multisig);

        uint256 nonce = vm.getNonce(deployer);
        address predictedTreasury = vm.computeCreateAddress(deployer, nonce + 3);
        address predictedBuyback = vm.computeCreateAddress(deployer, nonce + 4);
        d.bonds = new BondDepository(multisig, d.shiden, KNTQ, predictedTreasury);
        d.nft = new ShidenNFT(multisig, d.shiden, KNTQ, address(d.bonds));
        d.redemptionPool = new RedemptionPool(d.nft, KNTQ);
        d.treasury = new Treasury(
            multisig,
            d.shiden,
            KNTQ,
            d.nft,
            address(d.redemptionPool),
            team,
            predictedBuyback,
            address(d.bonds),
            address(d.float),
            POSITION_MANAGER,
            SWAP_ROUTER
        );
        d.buyback = new Buyback(multisig, operator, d.treasury, POOL_MANAGER);
        require(address(d.treasury) == predictedTreasury, "treasury address");
        require(address(d.buyback) == predictedBuyback, "buyback address");
        d.marketMaker = new MarketMaker(multisig, operator, d.treasury, d.float, POOL_MANAGER);
        d.strategy = new UniswapV4Strategy(d.treasury);

        address predictedLauncher;
        (d.hook, predictedLauncher) = deployHook(deployer, multisig);

        // One transaction: pool, launch position and the hook's roles given up.
        d.shiden.approve(predictedLauncher, d.shiden.balanceOf(deployer));
        d.launcher = new Launcher(d.hook, d.treasury, shidenPriceTick);
        require(address(d.launcher) == predictedLauncher, "launcher address");

        d.shiden.transfer(address(d.locker), TEAM_SHIDEN);
        // 30M, plus the few wei the launch mint did not use.
        d.shiden.transfer(address(d.bonds), d.shiden.balanceOf(deployer));
        // Read-only, for the website. Redeployable at any time.
        d.lens = new ShidenLens(d.nft, d.bonds, d.redemptionPool);
    }

    /// @dev Uniswap's unchanged hook, built with its own compiler settings, behind a mined
    /// proxy that names the Launcher as admin and pool initializer.
    function deployHook(address deployer, address multisig)
        internal
        returns (IVolatilePairHook hook, address predictedLauncher)
    {
        address implementation = deployCode(
            "VolatilePairHook.sol:VolatilePairHook",
            abi.encode(POOL_MANAGER, MAX_TEMP_FEE_BLOCK_GAP)
        );
        // The proxy and the Shiden approval each use one nonce before the Launcher is created.
        predictedLauncher = vm.computeCreateAddress(deployer, vm.getNonce(deployer) + 2);
        bytes memory init = abi.encodeCall(
            IVolatilePairHook.initialize, (predictedLauncher, predictedLauncher, multisig)
        );
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_INITIALIZE_FLAG
            | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG;
        (address mined, bytes32 salt) = HookMiner.find(
            CREATE2_FACTORY,
            flags,
            type(ERC1967Proxy).creationCode,
            abi.encode(implementation, init)
        );
        hook = IVolatilePairHook(address(new ERC1967Proxy{salt: salt}(implementation, init)));
        require(address(hook) == mined, "hook address");
    }

    /// @notice Reverts unless the deployment is exactly as intended.
    function check(
        Deployment memory d,
        address deployer,
        address multisig,
        address team,
        address operator
    ) public view {
        require(d.shiden.totalSupply() == 100_000_000e18, "supply");
        require(d.shiden.balanceOf(deployer) == 0, "deployer kept Shiden");
        require(d.shiden.balanceOf(address(d.launcher)) == 0, "launcher kept Shiden");
        require(d.shiden.balanceOf(address(d.locker)) == TEAM_SHIDEN, "locker");
        uint256 inventory = d.shiden.balanceOf(address(d.bonds));
        require(inventory >= INVENTORY_SHIDEN && inventory < INVENTORY_SHIDEN + 1e18, "inventory");
        require(d.locker.owner() == team, "locker owner");

        require(d.bonds.owner() == multisig, "bonds owner");
        require(d.treasury.owner() == multisig, "treasury owner");
        require(d.buyback.owner() == multisig, "buyback owner");
        require(d.float.owner() == multisig, "float owner");
        require(d.marketMaker.owner() == multisig, "market maker owner");
        require(d.buyback.operator() == operator, "buyback operator");
        require(d.marketMaker.operator() == operator, "market maker operator");
        require(d.nft.inventory() == address(d.bonds), "NFT inventory");
        require(d.lens.nft() == d.nft && d.lens.bonds() == d.bonds, "lens wiring");
        require(d.lens.redemptionPool() == d.redemptionPool, "lens pool");
        require(d.nft.owner() == multisig, "NFT owner");
        require(d.treasury.inventory() == address(d.bonds), "treasury inventory");
        require(d.bonds.treasury() == address(d.treasury), "bonds treasury");
        require(d.treasury.buyback() == address(d.buyback), "treasury buyback");

        bytes32 initializer = d.hook.POOL_INITIALIZER_ROLE();
        address[3] memory everyone = [address(d.launcher), deployer, multisig];
        for (uint256 i; i < everyone.length; i++) {
            require(!d.hook.hasRole(0x00, everyone[i]), "hook admin left");
            require(!d.hook.hasRole(initializer, everyone[i]), "hook initializer left");
        }
        require(d.hook.hasRole(d.hook.CONFIG_MANAGER_ROLE(), multisig), "hook settings");

        uint256 positionId = d.launcher.positionId();
        require(
            IERC721(address(POSITION_MANAGER)).ownerOf(positionId) == address(d.treasury),
            "launch position owner"
        );
        require(KNTQ.balanceOf(address(d.launcher)) == 0, "launcher holds KNTQ");
    }

    function report(Deployment memory d, int24 shidenPriceTick) internal view {
        console.log("Shiden           ", address(d.shiden));
        console.log("TeamLocker       ", address(d.locker));
        console.log("Float            ", address(d.float));
        console.log("BondDepository   ", address(d.bonds));
        console.log("ShidenNFT        ", address(d.nft));
        console.log("RedemptionPool   ", address(d.redemptionPool));
        console.log("Treasury         ", address(d.treasury));
        console.log("Buyback          ", address(d.buyback));
        console.log("MarketMaker      ", address(d.marketMaker));
        console.log("UniswapV4Strategy", address(d.strategy));
        console.log("Hook             ", address(d.hook));
        console.log("Launcher         ", address(d.launcher));
        console.log("ShidenLens       ", address(d.lens));
        console.log("Launch tick (KNTQ per Shiden):", shidenPriceTick);
        console.log("Launch position id:", d.launcher.positionId());
        console.log("");
        console.log("Multisig, send as one batch:");
        console.log("1. to", address(d.treasury));
        console.logBytes(abi.encodeCall(Treasury.setLaunchPosition, (d.launcher.positionId())));
        console.log("2. to", address(d.float), "(the market maker goes live 24h later)");
        console.logBytes(abi.encodeCall(Float.approveMarketMaker, (address(d.marketMaker))));
        console.log("3. to", address(d.treasury), "(the strategy goes live 24h later)");
        console.logBytes(abi.encodeCall(Treasury.approveStrategy, (address(d.strategy))));
        console.log("Bond markets open separately, at the pool price: BondDepository.openMarket.");
    }
}
