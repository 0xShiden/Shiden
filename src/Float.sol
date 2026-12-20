// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Holds the protocol's market-making stock of Shiden and KNTQ. Only a market maker the
/// multisig approved at least 24 hours ago can take tokens out, and only to itself. The multisig
/// cannot withdraw.
contract Float is Ownable2Step {
    using SafeERC20 for IERC20;

    error NotLiveMarketMaker();
    error RenounceDisabled();

    event MarketMakerApproved(address indexed marketMaker, uint256 liveAt);
    event MarketMakerRemoved(address indexed marketMaker);
    event Released(address indexed marketMaker, address indexed token, uint256 amount);

    uint256 public constant MARKET_MAKER_DELAY = 24 hours;

    /// Time a market maker can take tokens. 0 means not approved.
    mapping(address marketMaker => uint256) public liveAt;

    constructor(address multisig) Ownable(multisig) {}

    /// @notice Approves a market maker. It can take tokens after 24 hours.
    function approveMarketMaker(address marketMaker) external onlyOwner {
        liveAt[marketMaker] = block.timestamp + MARKET_MAKER_DELAY;
        emit MarketMakerApproved(marketMaker, liveAt[marketMaker]);
    }

    /// @notice Removes a market maker at once. Tokens it holds are returned by its own code.
    function removeMarketMaker(address marketMaker) external onlyOwner {
        delete liveAt[marketMaker];
        emit MarketMakerRemoved(marketMaker);
    }

    /// @notice Sends `amount` of `token` to the calling market maker.
    function release(IERC20 token, uint256 amount) external {
        uint256 live = liveAt[msg.sender];
        if (live == 0 || block.timestamp < live) revert NotLiveMarketMaker();
        emit Released(msg.sender, address(token), amount);
        token.safeTransfer(msg.sender, amount);
    }

    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }
}
