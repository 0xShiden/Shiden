import { parseAbi } from "viem";

// Only what the site calls, copied from src/*.sol. Errors are listed so a revert shows its name.

export const erc20Abi = parseAbi([
  "function totalSupply() view returns (uint256)",
  "function balanceOf(address account) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 value) returns (bool)",
]);

export const nftAbi = parseAbi([
  "function mint(uint256 amount) returns (uint256 id)",
  "function stake(uint256 id)",
  "function unstake(uint256 id)",
  "function merge(uint256 keptId, uint256 burnedId)",
  "function claim(uint256 id)",
  "function approve(address to, uint256 id)",
  "function getApproved(uint256 id) view returns (address)",
  "function claimable(address account) view returns (uint256)",
  "function weightEverMinted() view returns (uint256)",
  "function lastId() view returns (uint256)",
  "function totalStakedWeight() view returns (uint256)",
  "function rewardRate() view returns (uint256)",
  "function streamSecondsLeft() view returns (uint256)",
  "function lastUpdate() view returns (uint256)",
  "error AmountTooSmall()",
  "error NotOwner()",
  "error AlreadyStaked()",
  "error NotStaked()",
  "error StakedNft()",
  "error SameNft()",
]);

export const bondAbi = parseAbi([
  "function buy(address asset, uint256 payout, uint256 maxPrice) returns (uint256 id, uint256 cost, uint256 rebate)",
  "function claim(uint256 id) returns (uint256 amount, uint256 rebate)",
  "function rebatePot() view returns (uint256)",
  "function owed() view returns (uint256)",
  "error MarketClosed()",
  "error ZeroPayout()",
  "error PriceTooHigh()",
  "error TooLarge()",
  "error SoldOut()",
  "error NotEnoughInventory()",
]);

export const redemptionAbi = parseAbi([
  "function redeem(uint256 id, uint256 minPayout) returns (uint256 payout)",
  "function totalWeight() view returns (uint256)",
  "error PayoutTooSmall()",
]);

// Read-only helper, src/ShidenLens.sol: each function answers a whole screen in one call.
export const lensAbi = parseAbi([
  "struct Nft { uint256 id; uint256 weight; bool staked; uint256 earned; uint256 redeemQuote; }",
  "struct Bond { uint256 id; uint256 payout; uint256 claimed; uint256 start; uint256 rebate; uint256 rebateClaimed; uint256 claimable; uint256 rebateClaimable; }",
  "struct Market { address asset; uint256 capacity; uint256 sold; uint256 roundEnd; uint256 price; }",
  "function nftsOf(address holder, uint256 from, uint256 to) view returns (Nft[])",
  "function bondsOf(address holder) view returns (Bond[])",
  "function markets(address[] assets) view returns (Market[])",
]);

// Multicall3, the same address on most chains. viem brings its own ABI for folding calls.
export const multicallAbi = parseAbi([
  "function getCurrentBlockTimestamp() view returns (uint256)",
  "function getEthBalance(address holder) view returns (uint256)",
]);

// WHYPE follows the WETH9 interface: send HYPE to `deposit` and receive the same amount.
export const wrappedNativeAbi = parseAbi(["function deposit() payable"]);

export const treasuryAbi = parseAbi(["function collectTradingFees()"]);
