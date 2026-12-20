// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IStrategy} from "src/interfaces/IStrategy.sol";
import {ISwapRouter} from "src/interfaces/ISwapRouter.sol";
import {Shiden} from "src/Shiden.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

/// @notice Holds the locked launch position and bonded principal, and splits income.
contract Treasury is Ownable2Step {
    using SafeERC20 for IERC20;

    error PositionAlreadySet();
    error WrongPosition();
    error UnknownStrategy();
    error StrategyNotLive();
    error NotPrincipal();
    error BadPath();
    error TooLittleOut();
    error RenounceDisabled();

    event LaunchPositionSet(uint256 indexed positionId);
    event TradingFeesSplit(uint256 kntq, uint256 shiden);
    event StrategyApproved(address indexed strategy, uint256 liveAt);
    event StrategyRemoved(address indexed strategy);
    event Deposited(address indexed strategy, address indexed asset, uint256 amount);
    event Withdrawn(address indexed strategy, address indexed asset, uint256 amount);
    event Harvested(address indexed strategy, address indexed asset, uint256 amount);
    event IncomeSplit(address indexed asset, uint256 amountIn, uint256 kntq);

    uint256 public constant STRATEGY_DELAY = 24 hours;
    /// Marks a removed strategy: it takes no deposits but can still be emptied. Approving it
    /// again restarts the 24 hours, like a new strategy.
    uint256 private constant REMOVED = type(uint256).max;

    Shiden public immutable token;
    IERC20 public immutable kntq;
    ShidenNFT public immutable nft;
    address public immutable redemptionPool;
    address public immutable team;
    address public immutable buyback;
    /// Bond depository. Its Shiden balance is the bond inventory and its KNTQ is the rebate pot.
    address public immutable inventory;
    /// Holds the protocol's market-making stock.
    address public immutable float;
    IPositionManager public immutable positionManager;
    ISwapRouter public immutable swapRouter;

    /// Time a strategy can take deposits. 0 is never approved, REMOVED is removed.
    mapping(address strategy => uint256) public liveAt;
    /// Harvested income per asset, waiting to be swapped and split. Never principal.
    mapping(address asset => uint256) public income;
    uint256 public launchPositionId;

    constructor(
        address multisig,
        Shiden token_,
        IERC20 kntq_,
        ShidenNFT nft_,
        address redemptionPool_,
        address team_,
        address buyback_,
        address inventory_,
        address float_,
        IPositionManager positionManager_,
        ISwapRouter swapRouter_
    ) Ownable(multisig) {
        token = token_;
        kntq = kntq_;
        nft = nft_;
        redemptionPool = redemptionPool_;
        team = team_;
        buyback = buyback_;
        inventory = inventory_;
        float = float_;
        positionManager = positionManager_;
        swapRouter = swapRouter_;
    }

    /// @notice Records the launch position. It can be set once, and only to a Shiden/KNTQ
    /// position this treasury already owns.
    function setLaunchPosition(uint256 positionId) external onlyOwner {
        if (launchPositionId != 0) revert PositionAlreadySet();
        if (IERC721(address(positionManager)).ownerOf(positionId) != address(this)) {
            revert WrongPosition();
        }
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(positionId);
        address currency0 = Currency.unwrap(key.currency0);
        address currency1 = Currency.unwrap(key.currency1);
        bool shidenKntq = currency0 == address(token) && currency1 == address(kntq);
        bool kntqShiden = currency0 == address(kntq) && currency1 == address(token);
        if (!shidenKntq && !kntqShiden) revert WrongPosition();

        launchPositionId = positionId;
        emit LaunchPositionSet(positionId);
    }

    /// @notice Collects the launch position's trading fees and splits them. Anyone may call.
    /// @dev Removes zero liquidity, which collects fees only. No function here can remove
    /// liquidity or move the position, so its principal is locked forever.
    function collectTradingFees() external {
        uint256 kntqBefore = kntq.balanceOf(address(this));
        uint256 shidenBefore = token.balanceOf(address(this));
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(launchPositionId);
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(launchPositionId, uint256(0), uint128(0), uint128(0), "");
        params[1] = abi.encode(key.currency0, key.currency1, address(this));
        bytes memory actions =
            abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        positionManager.modifyLiquidities(abi.encode(actions, params), block.timestamp);
        uint256 kntqFees = kntq.balanceOf(address(this)) - kntqBefore;
        uint256 shidenFees = token.balanceOf(address(this)) - shidenBefore;
        emit TradingFeesSplit(kntqFees, shidenFees);

        // The protocol's cut comes off the top: 5% to bond rebates, 5% to the float.
        // Every share rounds down, and stakers get the remainder.
        uint256 rebateShare = kntqFees / 20;
        uint256 floatShare = kntqFees / 20;
        uint256 rest = kntqFees - rebateShare - floatShare;
        uint256 teamShare = rest / 10;
        uint256 buybackShare = rest / 10;
        uint256 redemptionShare = rest * 8 / 100;
        kntq.safeTransfer(inventory, rebateShare);
        kntq.safeTransfer(float, floatShare);
        kntq.safeTransfer(team, teamShare);
        kntq.safeTransfer(buyback, buybackShare);
        kntq.safeTransfer(redemptionPool, redemptionShare);
        _rewardStakers(rest - teamShare - buybackShare - redemptionShare);

        // Shiden fees: 10% to the float, then the rest is split like buybacks.
        uint256 shidenToFloat = shidenFees / 10;
        uint256 shidenRest = shidenFees - shidenToFloat;
        uint256 recycled = shidenRest / 2; // Rounds down, so at least half is destroyed.
        token.burn(shidenRest - recycled);
        token.transfer(float, shidenToFloat);
        token.transfer(inventory, recycled);
    }

    /// @notice Approves a strategy. It can take deposits after 24 hours.
    function approveStrategy(address strategy) external onlyOwner {
        liveAt[strategy] = block.timestamp + STRATEGY_DELAY;
        emit StrategyApproved(strategy, liveAt[strategy]);
    }

    /// @notice Removes a strategy at once. It takes no more deposits but can still be emptied.
    function removeStrategy(address strategy) external onlyOwner {
        if (liveAt[strategy] == 0) revert UnknownStrategy();
        liveAt[strategy] = REMOVED;
        emit StrategyRemoved(strategy);
    }

    /// @notice Moves `amount` of principal into a live strategy.
    function deposit(address strategy, address asset, uint256 amount) external onlyOwner {
        if (liveAt[strategy] == 0 || block.timestamp < liveAt[strategy]) revert StrategyNotLive();
        // Income waiting to be split must never be deposited, or it would later be paid out
        // of principal.
        if (amount > IERC20(asset).balanceOf(address(this)) - income[asset]) revert NotPrincipal();
        emit Deposited(strategy, asset, amount);

        IERC20(asset).safeTransfer(strategy, amount);
        IStrategy(strategy).deposit(asset, amount);
    }

    /// @notice Brings `amount` of principal back from a strategy, removed or not.
    function withdraw(address strategy, address asset, uint256 amount) external onlyOwner {
        if (liveAt[strategy] == 0) revert UnknownStrategy();
        emit Withdrawn(strategy, asset, amount);

        IStrategy(strategy).withdraw(asset, amount);
    }

    /// @notice Collects a strategy's fees and rewards in `asset` and records them as income.
    function harvest(address strategy, address asset) external onlyOwner {
        if (liveAt[strategy] == 0) revert UnknownStrategy();

        uint256 before = IERC20(asset).balanceOf(address(this));
        IStrategy(strategy).harvest(asset);
        uint256 earned = IERC20(asset).balanceOf(address(this)) - before;
        income[asset] += earned;
        emit Harvested(strategy, asset, earned);
    }

    /// @notice Swaps `amountIn` of harvested `asset` income to KNTQ and splits it.
    /// KNTQ income is split without a swap, and `path` and `minOut` are then ignored.
    /// @dev The swap's recipient is always this treasury, so income can go nowhere else.
    function splitIncome(address asset, uint256 amountIn, bytes calldata path, uint256 minOut)
        external
        onlyOwner
    {
        income[asset] -= amountIn;
        uint256 received = amountIn;
        if (asset != address(kntq)) {
            if (
                path.length < 40 || address(bytes20(path[:20])) != asset
                    || address(bytes20(path[path.length - 20:])) != address(kntq)
            ) revert BadPath();
            uint256 before = kntq.balanceOf(address(this));
            IERC20(asset).forceApprove(address(swapRouter), amountIn);
            swapRouter.exactInput(
                ISwapRouter.ExactInputParams(path, address(this), amountIn, minOut)
            );
            received = kntq.balanceOf(address(this)) - before;
            if (received < minOut) revert TooLittleOut();
        }
        emit IncomeSplit(asset, amountIn, received);

        uint256 redemptionShare = received / 10; // Rounds down. Stakers get the remainder.
        kntq.safeTransfer(redemptionPool, redemptionShare);
        _rewardStakers(received - redemptionShare);
    }

    /// @notice Disabled: giving up ownership would freeze principal held in strategies.
    /// Ownership can still be transferred in two steps.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    /// @dev Shared by both income paths, so stakers are always paid the same way.
    function _rewardStakers(uint256 amount) internal {
        kntq.forceApprove(address(nft), amount);
        nft.addRewards(amount);
    }
}
