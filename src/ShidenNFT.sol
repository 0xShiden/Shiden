// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721Burnable} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721Burnable.sol";
import {ERC2981} from "@openzeppelin/contracts/token/common/ERC2981.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Shiden} from "src/Shiden.sol";

/// @notice Burn Shiden for an NFT with weight. Staked NFTs share Kinetiq rewards by weight.
/// @dev `owner` has no power here. Marketplaces read it to decide who manages the collection's
/// page and creator fee, and ERC-2981 tells them to pay that fee to the same multisig.
contract ShidenNFT is ERC721Burnable, ERC2981 {
    using SafeERC20 for IERC20;

    error AmountTooSmall();
    error NotOwner();
    error AlreadyStaked();
    error NotStaked();
    error StakedNft();
    error SameNft();

    event Minted(address indexed owner, uint256 indexed id, uint256 tokensBurned, uint256 weight);
    event Staked(uint256 indexed id, uint256 weight);
    event Unstaked(uint256 indexed id, address indexed owner, uint256 rewardsCredited);
    event Merged(uint256 indexed keptId, uint256 indexed burnedId, uint256 weight);
    event RewardsAdded(address indexed from, uint256 amount, uint256 rewardRate);
    event Claimed(address indexed account, uint256 amount);

    uint256 public constant MIN_MINT = 1000e18;
    /// Weight ever minted at which the cost per weight has doubled.
    uint256 public constant CURVE_SCALE = 50_000_000e18;
    uint256 public constant STREAM_SECONDS = 7 days;
    /// Rewards only stream while at least this much weight is staked.
    uint256 public constant MIN_STAKED_WEIGHT = 1_000_000e18;
    uint256 private constant PRECISION = 1e18;
    /// Suggested creator fee on resales, 10%: OpenSea's maximum. Marketplaces may ignore it.
    uint96 public constant ROYALTY_BPS = 1000;

    /// The multisig. It receives creator fees and manages the marketplace listing only.
    address public immutable owner;

    Shiden public immutable token;
    IERC20 public immutable rewardToken;
    /// Bond depository. Its token balance is the bond inventory.
    address public immutable inventory;

    struct Position {
        uint256 weight;
        bool staked;
        uint256 rewardPerWeightPaid;
    }

    mapping(uint256 id => Position) public positions;
    mapping(address account => uint256) public claimable;
    uint256 public lastId;
    uint256 public weightEverMinted;
    uint256 public totalStakedWeight;
    uint256 public rewardPerWeight;
    uint256 public rewardRate;
    uint256 public streamSecondsLeft;
    uint256 public lastUpdate;

    constructor(address multisig, Shiden token_, IERC20 rewardToken_, address inventory_)
        ERC721("Shiden NFT", "SHNFT")
    {
        owner = multisig;
        _setDefaultRoyalty(multisig, ROYALTY_BPS);
        token = token_;
        rewardToken = rewardToken_;
        inventory = inventory_;
    }

    /// @notice Burns `amount` Shiden: half is destroyed, half goes to bond inventory.
    function mint(uint256 amount) external returns (uint256 id) {
        if (amount < MIN_MINT) revert AmountTooSmall();

        uint256 multiplierBps = 10_000;
        if (amount >= 1_000_000e18) multiplierBps = 25_000;
        else if (amount >= 100_000e18) multiplierBps = 17_500;
        else if (amount >= 10_000e18) multiplierBps = 12_500;

        // Price along the curve: solving W + W^2 / (2 * CURVE_SCALE) = spend from the current
        // weight gives sqrt(base^2 + 2 * CURVE_SCALE * spend) - base. Both roundings go down,
        // in the protocol's favor.
        uint256 spend = amount * multiplierBps / 10_000;
        uint256 base = CURVE_SCALE + weightEverMinted;
        uint256 weight = Math.sqrt(base * base + 2 * CURVE_SCALE * spend) - base;

        weightEverMinted += weight;
        id = ++lastId;
        positions[id].weight = weight;
        // _mint, not _safeMint: no receiver callback in the middle of a mint.
        _mint(msg.sender, id);
        emit Minted(msg.sender, id, amount, weight);

        uint256 recycled = amount / 2; // Rounds down, so at least half is destroyed.
        token.burnFrom(msg.sender, amount - recycled);
        token.transferFrom(msg.sender, inventory, recycled);
    }

    /// @notice Starts earning rewards on an NFT you own. It stays in your wallet.
    function stake(uint256 id) external {
        if (ownerOf(id) != msg.sender) revert NotOwner();
        Position storage position = positions[id];
        if (position.staked) revert AlreadyStaked();

        _streamRewards();
        position.staked = true;
        position.rewardPerWeightPaid = rewardPerWeight;
        totalStakedWeight += position.weight;
        emit Staked(id, position.weight);
    }

    /// @notice Stops earning on an NFT you own and credits what it earned to you.
    function unstake(uint256 id) external {
        if (ownerOf(id) != msg.sender) revert NotOwner();
        if (!positions[id].staked) revert NotStaked();

        _streamRewards();
        _unstake(id, msg.sender);
    }

    /// @notice Adds `burnedId`'s weight to `keptId` and destroys `burnedId`.
    /// Both must be yours and unstaked.
    function merge(uint256 keptId, uint256 burnedId) external {
        if (keptId == burnedId) revert SameNft();
        if (ownerOf(keptId) != msg.sender || ownerOf(burnedId) != msg.sender) revert NotOwner();
        if (positions[keptId].staked || positions[burnedId].staked) revert StakedNft();

        uint256 added = positions[burnedId].weight;
        _burn(burnedId);
        positions[keptId].weight += added;
        emit Merged(keptId, burnedId, positions[keptId].weight);
    }

    /// @notice Adds Kinetiq rewards. Everything unpaid streams to stakers until a new end time:
    /// the time left and 7 days, averaged by the unpaid amount and the new deposit. So a first
    /// deposit streams over 7 days, a zero deposit changes nothing, and a dust deposit moves the
    /// end time only by its share of the total.
    /// @dev Anyone may call. The end time never comes sooner and is never more than 7 days away.
    function addRewards(uint256 amount) external {
        _streamRewards();
        uint256 remaining = streamSecondsLeft * rewardRate;
        uint256 total = amount + remaining;
        if (total != 0) {
            // At least 1: remaining > 0 needs streamSecondsLeft >= 1, and STREAM_SECONDS > 0.
            uint256 duration = (remaining * streamSecondsLeft + amount * STREAM_SECONDS) / total;
            // Rounds down, in the protocol's favor: the remainder stays in the contract unpaid.
            rewardRate = total / duration;
            streamSecondsLeft = duration;
        }
        emit RewardsAdded(msg.sender, amount, rewardRate);

        rewardToken.safeTransferFrom(msg.sender, address(this), amount);
    }

    /// @notice What staked NFT `id` has earned right now and not yet credited. Its holder can
    /// claim this plus `claimable[holder]`. 0 if not staked.
    function earned(uint256 id) external view returns (uint256) {
        if (!positions[id].staked) return 0;
        (uint256 perWeight,) = _streamedSince();
        return _owed(positions[id], perWeight);
    }

    /// @notice Settles `id` for its owner if staked, then pays the caller's claimable balance.
    /// @dev Settling only credits the NFT's owner, so anyone may pass any id. A holder with no
    /// staked NFT can pass any id to collect what they were credited on transfer or unstake.
    function claim(uint256 id) external {
        _streamRewards();
        if (positions[id].staked) _settle(id, _ownerOf(id));
        uint256 amount = claimable[msg.sender];
        claimable[msg.sender] = 0;
        emit Claimed(msg.sender, amount);

        rewardToken.safeTransfer(msg.sender, amount);
    }

    /// @dev Unstakes any staked NFT on transfer or burn, crediting the seller, and clears the
    /// position on burn. No outside call, so rewards can never block a transfer.
    function _update(address to, uint256 id, address auth) internal override returns (address) {
        address from = super._update(to, id, auth);
        if (positions[id].staked) {
            _streamRewards();
            _unstake(id, from);
        }
        if (to == address(0)) delete positions[id];
        return from;
    }

    /// @dev Shared by `unstake` and `_update`, so the two unstake paths can never drift apart.
    function _unstake(uint256 id, address holder) internal {
        uint256 owed = _settle(id, holder);
        positions[id].staked = false;
        totalStakedWeight -= positions[id].weight;
        emit Unstaked(id, holder, owed);
    }

    /// @dev Credits a staked NFT's earnings to `owner`. Shared by `claim` and `_unstake`, so
    /// reward math lives in one place.
    function _settle(uint256 id, address holder) internal returns (uint256 owed) {
        Position storage position = positions[id];
        owed = _owed(position, rewardPerWeight);
        position.rewardPerWeightPaid = rewardPerWeight;
        claimable[holder] += owed;
    }

    /// @dev Moves the stream forward to now. Used before every change to staked weight or the
    /// rate.
    function _streamRewards() internal {
        (uint256 perWeight, uint256 streamed) = _streamedSince();
        lastUpdate = block.timestamp;
        streamSecondsLeft -= streamed;
        rewardPerWeight = perWeight;
    }

    /// @dev Reward per weight as of now, and the stream seconds that adds. Shared by
    /// `_streamRewards` and `earned`, so the view always matches what is paid. Time below
    /// MIN_STAKED_WEIGHT does not count, so the stream pauses instead of paying no one. Divides
    /// only when staked weight is at least the minimum, so it never reverts.
    function _streamedSince() internal view returns (uint256 perWeight, uint256 streamed) {
        perWeight = rewardPerWeight;
        if (totalStakedWeight < MIN_STAKED_WEIGHT) return (perWeight, 0);
        streamed = Math.min(block.timestamp - lastUpdate, streamSecondsLeft);
        // Rounds down, in the protocol's favor.
        perWeight += streamed * rewardRate * PRECISION / totalStakedWeight;
    }

    /// @dev What a position has earned up to `perWeight`. Shared by `_settle` and `earned`.
    function _owed(Position memory position, uint256 perWeight) internal pure returns (uint256) {
        // Rounds down, in the protocol's favor.
        return position.weight * (perWeight - position.rewardPerWeightPaid) / PRECISION;
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC721, ERC2981)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }
}
