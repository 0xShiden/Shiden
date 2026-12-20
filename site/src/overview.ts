import { bondAbi, erc20Abi, nftAbi, redemptionAbi, treasuryAbi } from "./abis.ts";
import { addresses, chainTime, publicClient, send } from "./chain.ts";
import { dots, element } from "./dom.ts";
import { MIN_STAKED_WEIGHT, mintCost, ONE, streamedSeconds } from "./math.ts";
import { act, duration, format, startPage } from "./ui.ts";

const INITIAL_SUPPLY = 100_000_000n * ONE;
const STREAM_DOTS = 50;
const STREAM_SECONDS = 7n * 86_400n;

async function load(): Promise<void> {
  const nft = { address: addresses.nft, abi: nftAbi } as const;
  const [
    supply,
    held,
    owed,
    weightEverMinted,
    totalStakedWeight,
    rewardRate,
    streamSecondsLeft,
    lastUpdate,
    poolBalance,
    totalWeight,
    now,
  ] = await Promise.all([
    publicClient.readContract({
      address: addresses.shiden,
      abi: erc20Abi,
      functionName: "totalSupply",
    }),
    publicClient.readContract({
      address: addresses.shiden,
      abi: erc20Abi,
      functionName: "balanceOf",
      args: [addresses.bondDepository],
    }),
    publicClient.readContract({
      address: addresses.bondDepository,
      abi: bondAbi,
      functionName: "owed",
    }),
    publicClient.readContract({ ...nft, functionName: "weightEverMinted" }),
    publicClient.readContract({ ...nft, functionName: "totalStakedWeight" }),
    publicClient.readContract({ ...nft, functionName: "rewardRate" }),
    publicClient.readContract({ ...nft, functionName: "streamSecondsLeft" }),
    publicClient.readContract({ ...nft, functionName: "lastUpdate" }),
    publicClient.readContract({
      address: addresses.kntq,
      abi: erc20Abi,
      functionName: "balanceOf",
      args: [addresses.redemptionPool],
    }),
    publicClient.readContract({
      address: addresses.redemptionPool,
      abi: redemptionAbi,
      functionName: "totalWeight",
    }),
    chainTime(),
  ]);

  element("supply").textContent = format(supply);
  element("destroyed").textContent = format(INITIAL_SUPPLY - supply);
  // Shiden sold as bonds but not yet claimed still sits in the depository and is not for sale.
  element("inventory").textContent = format(held - owed);
  element("weight-minted").textContent = format(weightEverMinted);
  element("weight-staked").textContent = format(totalStakedWeight);

  const stream = {
    rewardRate,
    streamSecondsLeft,
    lastUpdate,
    totalStakedWeight,
  };
  const secondsLeft = streamSecondsLeft - streamedSeconds(stream, now);
  const paused = totalStakedWeight < MIN_STAKED_WEIGHT;
  const state = element("stream-state");
  state.textContent = secondsLeft === 0n ? "Empty" : paused ? "Paused" : "Streaming";
  state.classList.toggle("good", secondsLeft > 0n && !paused);
  element("stream-left").textContent = format(secondsLeft * rewardRate);
  element("stream-ends").textContent =
    secondsLeft === 0n
      ? "Nothing is streaming. The next deposit starts a new 7 days."
      : paused
        ? "Paused until at least 1,000,000 weight is staked."
        : `Ends in ${duration(secondsLeft)} unless topped up`;
  const lit = Number((secondsLeft * BigInt(STREAM_DOTS)) / STREAM_SECONDS);
  element("stream-dots").innerHTML = dots([
    [lit, "var(--lilac)"],
    [STREAM_DOTS - lit, "var(--line)"],
  ]);

  element("pool").textContent = format(poolBalance);
  element("pool-price").textContent =
    totalWeight === 0n ? "No weight yet" : `${format((poolBalance * ONE) / totalWeight, 6)} KNTQ`;
  element("mint-cost").textContent = format(mintCost(weightEverMinted), 4);
}

// SPEC.md section 4. One dot is one percent, so 64.8% and 7.2% show as 65 and 7.
element("fee-dots").innerHTML = dots([
  [65, "var(--cream)"],
  [7, "var(--lilac)"],
  [9, "var(--grey)"],
  [9, "var(--dark-grey)"],
  [5, "var(--violet)"],
  [5, "var(--deep-violet)"],
]);
element("strategy-dots").innerHTML = dots([
  [90, "var(--cream)"],
  [10, "var(--lilac)"],
]);

const collect = element<HTMLButtonElement>("collect");
collect.onclick = () =>
  act(
    collect,
    () =>
      send({
        address: addresses.treasury,
        abi: treasuryAbi,
        functionName: "collectTradingFees",
        args: [],
      }),
    load,
  );

await startPage("overview", load);
