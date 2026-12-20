// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {BondDepository} from "src/BondDepository.sol";
import {RedemptionPool} from "src/RedemptionPool.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

/// @title ShidenLens
/// @notice Read-only views for the website: one eth_call per screen instead of one per id.
/// @dev Holds no state and nothing calls it, so it can be redeployed at any time.
contract ShidenLens {
    struct Nft {
        uint256 id;
        uint256 weight;
        bool staked;
        uint256 earned; // Not yet credited; the holder's `claimable` balance is extra.
        uint256 redeemQuote; // KNTQ the redemption pool would pay for it now.
    }

    struct Bond {
        uint256 id;
        uint256 payout;
        uint256 claimed;
        uint256 start;
        uint256 rebate;
        uint256 rebateClaimed;
        uint256 claimable;
        uint256 rebateClaimable;
    }

    struct Market {
        address asset;
        uint256 capacity; // 0 means closed.
        uint256 sold; // In this round. 0 once the round has ended: the next buy starts a new one.
        uint256 roundEnd;
        uint256 price; // 0 when closed.
    }

    ShidenNFT public immutable nft;
    BondDepository public immutable bonds;
    RedemptionPool public immutable redemptionPool;

    constructor(ShidenNFT nft_, BondDepository bonds_, RedemptionPool redemptionPool_) {
        nft = nft_;
        bonds = bonds_;
        redemptionPool = redemptionPool_;
    }

    /// @notice `holder`'s NFTs among ids `from` to `to`, inclusive. Burned ids are skipped.
    /// @dev ponytail: scans ownerOf at about 6,000 gas per id, so page through ids in chunks of
    /// about 5,000 to stay under a node's eth_call gas cap. An event indexer can replace it.
    function nftsOf(address holder, uint256 from, uint256 to)
        external
        view
        returns (Nft[] memory list)
    {
        to = to < nft.lastId() ? to : nft.lastId();
        list = new Nft[](to >= from ? to - from + 1 : 0);
        uint256 n;
        for (uint256 id = from; id <= to; id++) {
            try nft.ownerOf(id) returns (address owner) {
                if (owner != holder) continue;
            } catch {
                continue;
            }
            (uint256 weight, bool staked,) = nft.positions(id);
            list[n++] = Nft(id, weight, staked, nft.earned(id), redemptionPool.quote(id));
        }
        assembly {
            mstore(list, n)
        }
    }

    /// @notice Every bond `holder` has bought, oldest first, with what each can claim now.
    function bondsOf(address holder) external view returns (Bond[] memory list) {
        uint256[] memory ids = bonds.bondsOf(holder);
        list = new Bond[](ids.length);
        for (uint256 i; i < ids.length; i++) {
            Bond memory b = list[i];
            b.id = ids[i];
            (, b.payout, b.claimed, b.start, b.rebate, b.rebateClaimed) = bonds.bonds(b.id);
            (b.claimable, b.rebateClaimable) = bonds.claimable(b.id);
        }
    }

    /// @notice State of each market in `assets`. Never reverts for a closed one.
    function markets(address[] calldata assets) external view returns (Market[] memory list) {
        list = new Market[](assets.length);
        uint256 round = bonds.ROUND();
        for (uint256 i; i < assets.length; i++) {
            Market memory m = list[i];
            m.asset = assets[i];
            uint256 roundStart;
            (m.capacity, roundStart,, m.sold,,) = bonds.markets(m.asset);
            if (m.capacity == 0) continue;
            m.roundEnd = roundStart + round;
            if (block.timestamp >= m.roundEnd) m.sold = 0;
            m.price = bonds.price(m.asset);
        }
    }
}
