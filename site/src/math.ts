// Mirrors of contract math, for previews only. Every transaction is simulated before it is
// sent, so the chain has the last word. All amounts are bigint with 18 decimals.

export const ONE = 10n ** 18n;
export const MIN_MINT = 1_000n * ONE;
export const CURVE_SCALE = 50_000_000n * ONE;
export const MIN_STAKED_WEIGHT = 1_000_000n * ONE;
export const VESTING_SECONDS = 5n * 86_400n;

export const TIERS = [
  { name: "Common", minimum: 1_000n * ONE, multiplierBps: 10_000n },
  { name: "Rare", minimum: 10_000n * ONE, multiplierBps: 12_500n },
  { name: "Epic", minimum: 100_000n * ONE, multiplierBps: 17_500n },
  { name: "Legendary", minimum: 1_000_000n * ONE, multiplierBps: 25_000n },
];

/** Square root rounded down, like OpenZeppelin's `Math.sqrt`. */
export function sqrt(value: bigint): bigint {
  if (value < 2n) return value;
  let root = 1n << BigInt(Math.ceil(value.toString(2).length / 2));
  // Newton's method from above reaches the floor in under 300 steps for any uint256.
  for (let step = 0; step < 300; step++) {
    const next = (root + value / root) / 2n;
    if (next >= root) return root;
    root = next;
  }
  return root;
}

/** Index into TIERS for a burn of `amount`, or -1 below the minimum. */
export function tierIndex(amount: bigint): number {
  return TIERS.findLastIndex((tier) => amount >= tier.minimum);
}

/** Weight `ShidenNFT.mint(amount)` would give. Same formula and rounding as the contract. */
export function mintWeight(amount: bigint, weightEverMinted: bigint): bigint {
  const tier = tierIndex(amount);
  if (tier < 0) return 0n;
  const spend = (amount * TIERS[tier].multiplierBps) / 10_000n;
  const base = CURVE_SCALE + weightEverMinted;
  return sqrt(base * base + 2n * CURVE_SCALE * spend) - base;
}

/** Shiden per weight for the next sliver of weight, scaled by 1e18. */
export function mintCost(weightEverMinted: bigint): bigint {
  return ONE + (weightEverMinted * ONE) / CURVE_SCALE;
}

export type Stream = {
  rewardRate: bigint;
  streamSecondsLeft: bigint;
  lastUpdate: bigint;
  totalStakedWeight: bigint;
};

/** Seconds of the stream that have run since `lastUpdate`. Zero while it is paused. */
export function streamedSeconds(stream: Stream, nowSeconds: bigint): bigint {
  if (stream.totalStakedWeight < MIN_STAKED_WEIGHT) return 0n;
  const elapsed = nowSeconds - stream.lastUpdate;
  return elapsed < stream.streamSecondsLeft ? elapsed : stream.streamSecondsLeft;
}

/** Bond cost in the asset's smallest units. Rounds up, like `BondDepository.buy`. */
export function bondCost(payout: bigint, price: bigint): bigint {
  return (payout * price + ONE - 1n) / ONE;
}

/** Regroups the thousands commas of `text`: "1,000000" becomes "1,000,000". */
export function regroup(text: string): string {
  const [whole, ...fraction] = text.replaceAll(",", "").split(".");
  // Anything but digits is left as typed, for `parse` to refuse.
  const grouped = /^\d+$/.test(whole) ? BigInt(whole).toLocaleString("en-US") : whole;
  return [grouped, ...fraction].join(".");
}
