// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {ShidenNFT} from "src/ShidenNFT.sol";

/// @notice Buys NFTs for KNTQ at their share of the pool, first come first served.
contract RedemptionPool is ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    error PayoutTooSmall();

    event Redeemed(address indexed seller, uint256 indexed id, uint256 weight, uint256 payout);

    ShidenNFT public immutable nft;
    IERC20 public immutable kntq;

    /// Weight this pool has destroyed. Weight owners destroy themselves is not counted, so the
    /// total below can only be too high, which makes payouts err low.
    uint256 public weightRedeemed;

    constructor(ShidenNFT nft_, IERC20 kntq_) {
        nft = nft_;
        kntq = kntq_;
    }

    /// @notice Sells NFT `id` for `pool × weight / total weight` KNTQ. Approve this pool first.
    /// @dev The transfer in unstakes the NFT and credits its earned rewards to the seller.
    /// nonReentrant because the payout depends on this contract's KNTQ balance, and KNTQ is
    /// upgradeable, so it could one day call back into the seller mid-transfer.
    function redeem(uint256 id, uint256 minPayout) external nonReentrant returns (uint256 payout) {
        (uint256 weight,,) = nft.positions(id);
        payout = quote(id);
        if (payout < minPayout) revert PayoutTooSmall();

        weightRedeemed += weight;
        emit Redeemed(msg.sender, id, weight, payout);

        // Reverts unless the caller owns `id` and has approved this pool.
        nft.transferFrom(msg.sender, address(this), id);
        nft.burn(id);
        kntq.safeTransfer(msg.sender, payout);
    }

    /// @notice KNTQ that NFT `id` would sell for right now. `redeem` pays exactly this.
    function quote(uint256 id) public view returns (uint256) {
        (uint256 weight,,) = nft.positions(id);
        // Rounds down, in the protocol's favor.
        return kntq.balanceOf(address(this)) * weight / totalWeight();
    }

    /// @notice Weight still able to share the pool.
    function totalWeight() public view returns (uint256) {
        return nft.weightEverMinted() - weightRedeemed;
    }
}
