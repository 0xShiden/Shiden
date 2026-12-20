import assert from "node:assert/strict";
import { test } from "node:test";
import {
  bondCost,
  mintCost,
  mintWeight,
  ONE,
  regroup,
  streamedSeconds,
  sqrt,
  tierIndex,
} from "./math.ts";

test("sqrt rounds down", () => {
  assert.equal(sqrt(0n), 0n);
  assert.equal(sqrt(15n), 3n);
  assert.equal(sqrt(16n), 4n);
  const large = 2n ** 255n + 12345n;
  const root = sqrt(large);
  assert.ok(root * root <= large && (root + 1n) * (root + 1n) > large);
});

test("tiers change exactly at their minimums", () => {
  assert.equal(tierIndex(1_000n * ONE - 1n), -1);
  assert.equal(tierIndex(1_000n * ONE), 0);
  assert.equal(tierIndex(10_000n * ONE - 1n), 0);
  assert.equal(tierIndex(10_000n * ONE), 1);
  assert.equal(tierIndex(100_000n * ONE), 2);
  assert.equal(tierIndex(1_000_000n * ONE), 3);
});

test("mint weight follows the curve", () => {
  assert.equal(mintWeight(999n * ONE, 0n), 0n);
  // SPEC example scale: 120,000 at Epic with 10M weight already minted gives about 174,745.
  assert.equal(mintWeight(120_000n * ONE, 10_000_000n * ONE) / ONE, 174_745n);
  // Spending W + W^2 / (2 * CURVE_SCALE) from zero buys W: 50M weight costs 75M at 1.00x.
  const weight = mintWeight((75_000_000n * ONE * 10_000n) / 25_000n, 0n);
  assert.ok(weight <= 50_000_000n * ONE && weight > 49_999_999n * ONE);
});

test("mint cost starts at 1 and doubles at 50M weight", () => {
  assert.equal(mintCost(0n), ONE);
  assert.equal(mintCost(10_000_000n * ONE), (12n * ONE) / 10n);
  assert.equal(mintCost(50_000_000n * ONE), 2n * ONE);
});

test("rewards stream only above the minimum staked weight", () => {
  const stream = {
    rewardRate: ONE,
    streamSecondsLeft: 100n,
    lastUpdate: 1_000n,
    totalStakedWeight: 2_000_000n * ONE,
  };
  assert.equal(streamedSeconds(stream, 1_050n), 50n);
  assert.equal(streamedSeconds(stream, 9_999n), 100n);
  assert.equal(streamedSeconds({ ...stream, totalStakedWeight: ONE }, 1_050n), 0n);
});

test("bond cost rounds up", () => {
  assert.equal(bondCost(ONE, 3n), 3n);
  assert.equal(bondCost(ONE / 2n, 3n), 2n);
  assert.equal(bondCost(50_000n * ONE, 4_400_000_000_000_000n), 220n * ONE);
});

test("amount fields regroup their commas", () => {
  assert.equal(regroup("1,000000"), "1,000,000");
  assert.equal(regroup("1000.5"), "1,000.5");
  assert.equal(regroup("12,34"), "1,234");
  assert.equal(regroup(""), "");
  assert.equal(regroup("abc"), "abc");
});
