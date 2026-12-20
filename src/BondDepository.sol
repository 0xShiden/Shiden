// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Sells Inventory for other tokens in 5-day Dutch auction rounds, vesting over 5 days.
/// Inventory is this contract's own Shiden balance. It never mints. Its KNTQ is the rebate pot,
/// paid to bond buyers alongside their Shiden.
contract BondDepository is Ownable2Step {
    using SafeERC20 for IERC20;

    error BadMarket();
    error MarketOpen();
    error MarketClosed();
    error ZeroPayout();
    error PriceTooHigh();
    error TooLarge();
    error SoldOut();
    error NotEnoughInventory();
    error RenounceDisabled();

    event MarketOpened(address indexed asset, uint256 capacity, uint256 startPrice);
    event MarketEnded(address indexed asset);
    event Bonded(
        uint256 indexed id,
        address indexed buyer,
        address indexed asset,
        uint256 payout,
        uint256 price,
        uint256 cost,
        uint256 rebate
    );
    event Claimed(uint256 indexed id, address indexed owner, uint256 amount, uint256 rebate);

    uint256 public constant ROUND = 5 days;
    uint256 public constant VESTING = 5 days;

    /// Prices are in the asset's smallest units per whole Shiden (1e18).
    struct Market {
        uint256 capacity; // Shiden sold per round at most. Zero means closed.
        uint256 roundStart;
        uint256 roundPrice;
        uint256 sold;
        uint256 debt;
        uint256 lastUpdate;
    }

    struct Bond {
        address owner;
        uint256 payout;
        uint256 claimed;
        uint256 start;
        uint256 rebate; // KNTQ, vesting alongside the Shiden.
        uint256 rebateClaimed;
    }

    IERC20 public immutable token;
    IERC20 public immutable kntq;
    address public immutable treasury;

    mapping(address asset => Market) public markets;
    mapping(uint256 id => Bond) public bonds;
    uint256 public lastBondId;
    /// Every bond each buyer has bought, oldest first. Bonds cannot change owner.
    mapping(address owner => uint256[]) private bondIds;
    /// Shiden sold but not yet claimed. Never available to sell again.
    uint256 public owed;
    /// KNTQ rebates promised but not yet claimed. The rest of this contract's KNTQ is the pot.
    uint256 public rebatesOwed;

    /// @param treasury_ Deployed after this contract, so the deploy script computes it in advance.
    constructor(address multisig, IERC20 token_, IERC20 kntq_, address treasury_)
        Ownable(multisig)
    {
        token = token_;
        kntq = kntq_;
        treasury = treasury_;
    }

    /// @notice Opens a market. Its first round starts now, at `startPrice`.
    function openMarket(address asset, uint256 capacity, uint256 startPrice) external onlyOwner {
        // capacity >= 10 so the 10% purchase limit is never zero.
        if (asset == address(token) || capacity < 10 || startPrice == 0) revert BadMarket();
        if (markets[asset].capacity != 0) revert MarketOpen();
        markets[asset] = Market(capacity, block.timestamp, startPrice, 0, capacity, block.timestamp);
        emit MarketOpened(asset, capacity, startPrice);
    }

    /// @notice Closes a market. Bonds already sold keep vesting and stay claimable.
    function closeMarket(address asset) external onlyOwner {
        if (markets[asset].capacity == 0) revert MarketClosed();
        delete markets[asset];
        emit MarketEnded(asset);
    }

    /// @notice Buys `payout` Shiden, vesting over 5 days, paying at most `maxPrice` per Shiden.
    /// Payment goes straight to the treasury. The buyer also earns a KNTQ rebate of
    /// `pot × payout / capacity`, which vests with the bond.
    function buy(address asset, uint256 payout, uint256 maxPrice)
        external
        returns (uint256 id, uint256 cost, uint256 rebate)
    {
        Market storage m = markets[asset];
        if (m.capacity == 0) revert MarketClosed();
        if (payout == 0) revert ZeroPayout();

        uint256 debt = currentDebt(asset);
        uint256 p = price(asset);
        // The first purchase after a round ends starts the next one at the price it pays.
        if (block.timestamp >= m.roundStart + ROUND) {
            m.roundStart = block.timestamp;
            m.roundPrice = p;
            m.sold = 0;
            debt = m.capacity;
        }

        if (p > maxPrice) revert PriceTooHigh();
        if (payout > m.capacity / 10) revert TooLarge();
        if (m.sold + payout > m.capacity) revert SoldOut();
        if (token.balanceOf(address(this)) - owed < payout) revert NotEnoughInventory();

        // Rounds up, in the protocol's favor.
        cost = Math.mulDiv(payout, p, 1e18, Math.Rounding.Ceil);
        // Rounds down. payout <= capacity, so a rebate never exceeds the pot.
        rebate = rebatePot() * payout / m.capacity;
        m.sold += payout;
        m.debt = debt + payout;
        m.lastUpdate = block.timestamp;
        owed += payout;
        rebatesOwed += rebate;
        id = ++lastBondId;
        bonds[id] = Bond(msg.sender, payout, 0, block.timestamp, rebate, 0);
        bondIds[msg.sender].push(id);
        emit Bonded(id, msg.sender, asset, payout, p, cost, rebate);

        IERC20(asset).safeTransferFrom(msg.sender, treasury, cost);
    }

    /// @notice Pays bond `id`'s vested Shiden and KNTQ rebate to its owner. Anyone may call it.
    function claim(uint256 id) external returns (uint256 amount, uint256 rebate) {
        Bond storage b = bonds[id];
        (amount, rebate) = claimable(id);
        b.claimed += amount;
        b.rebateClaimed += rebate;
        owed -= amount;
        rebatesOwed -= rebate;
        emit Claimed(id, b.owner, amount, rebate);
        token.safeTransfer(b.owner, amount);
        kntq.safeTransfer(b.owner, rebate);
    }

    /// @notice Vested Shiden and KNTQ rebate of bond `id` not yet paid. Both round down.
    function claimable(uint256 id) public view returns (uint256 amount, uint256 rebate) {
        Bond memory b = bonds[id];
        uint256 elapsed = Math.min(block.timestamp - b.start, VESTING);
        amount = b.payout * elapsed / VESTING - b.claimed;
        rebate = b.rebate * elapsed / VESTING - b.rebateClaimed;
    }

    /// @notice Ids of every bond `owner` has bought, oldest first, claimed or not.
    function bondsOf(address owner) external view returns (uint256[] memory) {
        return bondIds[owner];
    }

    /// @notice KNTQ available for new rebates.
    function rebatePot() public view returns (uint256) {
        return kntq.balanceOf(address(this)) - rebatesOwed;
    }

    /// @notice Price per whole Shiden a purchase would pay right now. Rounds up.
    function price(address asset) public view returns (uint256) {
        Market memory m = markets[asset];
        if (m.capacity == 0) revert MarketClosed();
        return Math.mulDiv(m.roundPrice, currentDebt(asset), m.capacity, Math.Rounding.Ceil);
    }

    /// @notice Debt after linear decay, never below half the capacity (the 50% price floor).
    function currentDebt(address asset) public view returns (uint256) {
        Market memory m = markets[asset];
        // Rounds the decay down and the floor up, so the price errs high.
        uint256 decay = m.capacity * (block.timestamp - m.lastUpdate) / ROUND;
        uint256 floor = m.capacity - m.capacity / 2;
        return m.debt > floor + decay ? m.debt - decay : floor;
    }

    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }
}
