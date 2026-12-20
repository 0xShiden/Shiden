import type { Address } from "viem";
import { bondAbi, erc20Abi, lensAbi, wrappedNativeAbi } from "./abis.ts";
import {
  account,
  addresses,
  bondAssets,
  chainTime,
  publicClient,
  readNativeBalance,
  send,
} from "./chain.ts";
import { dots, element } from "./dom.ts";
import { bondCost, VESTING_SECONDS } from "./math.ts";
import { act, duration, format, groupWhileTyping, parse, startPage } from "./ui.ts";

type Market = {
  symbol: string;
  address: Address;
  wrapsNative: boolean;
  /** The wallet's balance of the paying token. Zero with no wallet. */
  held: bigint;
  capacity: bigint;
  left: bigint;
  price: bigint;
  endsIn: bigint;
};

const depository = { address: addresses.bondDepository, abi: bondAbi } as const;
const payoutInput = element<HTMLInputElement>("payout");
const buyButton = element<HTMLButtonElement>("buy");
let markets: Market[] = [];
let selected: Market | undefined;
let rebatePot = 0n;
let nativeBalance = 0n;
const ROUND_DOTS = 200n;

async function load(): Promise<void> {
  const lens = { address: addresses.lens, abi: lensAbi } as const;
  // Nothing here depends on another answer, so it all travels in one request.
  const [now, pot, native, list, held, bonds] = await Promise.all([
    chainTime(),
    publicClient.readContract({ ...depository, functionName: "rebatePot" }),
    account ? readNativeBalance(account) : 0n,
    publicClient.readContract({
      ...lens,
      functionName: "markets",
      args: [bondAssets.map((asset) => asset.address)],
    }),
    Promise.all(
      bondAssets.map(({ address }) =>
        account
          ? publicClient.readContract({
              address,
              abi: erc20Abi,
              functionName: "balanceOf",
              args: [account],
            })
          : 0n,
      ),
    ),
    account ? publicClient.readContract({ ...lens, functionName: "bondsOf", args: [account] }) : [],
  ]);
  rebatePot = pot;
  nativeBalance = native;
  markets = bondAssets.flatMap((asset, index) => {
    const { capacity, sold, roundEnd, price } = list[index];
    if (capacity === 0n) return []; // Closed.
    // The lens reports nothing sold once a round has ended: the next purchase starts a new one.
    return {
      ...asset,
      held: held[index],
      capacity,
      price,
      left: capacity - sold,
      endsIn: now < roundEnd ? roundEnd - now : 0n,
    };
  });
  selected = markets.find((market) => market.address === selected?.address) ?? markets[0];
  element("no-markets").hidden = markets.length > 0;
  element("buy-panel").hidden = selected === undefined;
  render();
  if (!account) return;

  const rows = bonds.map(({ id, payout, claimed, start, claimable, rebateClaimable }) => {
    // Fully claimed bonds have nothing left to show or do.
    if (claimed === payout) return "";
    const elapsed = now - start < VESTING_SECONDS ? now - start : VESTING_SECONDS;
    const percent = Number((elapsed * 100n) / VESTING_SECONDS);
    const vested =
      percent === 100 ? "100%, done" : `${percent}%, ${duration(VESTING_SECONDS - elapsed)} left`;
    return (
      `<tr><td>#${id}</td><td>${format(payout)}</td><td>${vested}</td>` +
      `<td>${format(claimable, 2)}</td><td>${format(rebateClaimable, 2)}</td>` +
      `<td><button class="button primary" data-id="${id}">Claim</button></td></tr>`
    );
  });
  element("bonds").innerHTML = rows.join("");
  element("no-bonds").textContent = "You have no bonds vesting.";
  element("no-bonds").hidden = rows.some((row) => row !== "");
}

/** Redraws the market table and the purchase preview. Reads nothing from the chain. */
function render(): void {
  element("markets").innerHTML = markets
    .map(
      (market) =>
        `<button class="choice" data-asset="${market.address}" ` +
        `aria-pressed="${market === selected}"><span class="between">` +
        `<strong>${market.symbol}</strong><strong>${format(market.price, 6)}</strong></span>` +
        `<span class="between small dim"><span>${format(market.left)} left</span><span>` +
        `${market.endsIn === 0n ? "Ended, next buy restarts it" : `ends in ${duration(market.endsIn)}`}` +
        `</span></span></button>`,
    )
    .join("");
  if (!selected) return;

  const payout = parse(payoutInput.value) ?? 0n;
  const most = selected.capacity / 10n;
  const toWrap = wrapNeeded(selected, payout);
  // With a wallet connected, the purchase must be payable at the price limit.
  const canPay = selected.wrapsNative
    ? toWrap <= nativeBalance
    : bondCost(payout, maxPrice(selected)) <= selected.held;
  const problem =
    payout === 0n
      ? "Enter how much SHIDEN to buy."
      : payout > most
        ? `One purchase can be at most ${format(most)} SHIDEN, 10% of the round.`
        : payout > selected.left
          ? `Only ${format(selected.left)} SHIDEN is left this round.`
          : account && !canPay
            ? `You do not hold enough ${selected.symbol} for this purchase.`
            : "";
  element("problem").textContent = problem;
  element("problem").hidden = problem === "";
  buyButton.disabled = problem !== "" || !account;
  buyButton.textContent = account ? "Buy bond" : "Connect a wallet to buy";

  element("asset").textContent = selected.symbol;
  element("most").textContent = format(most);
  element("cost").textContent = `${format(bondCost(payout, selected.price), 4)} ${selected.symbol}`;
  element("price").textContent = `${format(selected.price, 6)} ${selected.symbol}`;
  element("max-price").textContent = `${format(maxPrice(selected), 6)} ${selected.symbol}`;
  // Same formula as `buy`: a share of the pot equal to this purchase's share of the round.
  element("rebate").textContent = `${format((rebatePot * payout) / selected.capacity, 4)} KNTQ`;
  element("left").textContent = format(selected.left);
  element("portion").textContent =
    `${(Number((payout * 10_000n) / selected.capacity) / 100).toFixed(2)}%`;
  // The round as one field of dots: already sold, this purchase, and what is left after it.
  const dot = (amount: bigint) => Number((amount * ROUND_DOTS) / selected!.capacity);
  const sold = dot(selected.capacity - selected.left);
  const mine = Math.min(payout > 0n ? Math.max(dot(payout), 1) : 0, Number(ROUND_DOTS) - sold);
  element("round-dots").innerHTML = dots([
    [sold, "var(--line)"],
    [mine, "var(--lilac)"],
    [Number(ROUND_DOTS) - sold - mine, "var(--grey)"],
  ]);
  // Vesting is linear, so each day unlocks a fifth.
  element("days").innerHTML = [1n, 2n, 3n, 4n, 5n]
    .map(
      (day) =>
        `<div class="choice reached"><span class="small dim">After ${day} day${day === 1n ? "" : "s"}` +
        `</span><strong>${format((payout * day) / 5n)}</strong>` +
        `<span class="small dim">SHIDEN claimable</span></div>`,
    )
    .join("");
  element("wrap-row").hidden = toWrap === 0n;
  element("wrap").textContent = `${format(toWrap, 4)} HYPE`;
}

/**
 * HYPE to wrap before buying: what the purchase can cost at the price limit, less the WHYPE
 * already held. Zero for other markets. Any WHYPE the purchase does not spend stays in the wallet.
 */
function wrapNeeded(market: Market, payout: bigint): bigint {
  const mostCost = bondCost(payout, maxPrice(market));
  return market.wrapsNative && mostCost > market.held ? mostCost - market.held : 0n;
}

/** The price limit sent with a purchase: 1% above the price shown, rounded up. */
function maxPrice(market: Market): bigint {
  return (market.price * 101n + 99n) / 100n;
}

/** Wraps HYPE if the wallet is short of WHYPE, approves exactly the most this can cost, then buys. */
async function buy(): Promise<void> {
  const payout = parse(payoutInput.value);
  if (!selected || payout === undefined || !account) return;
  const limit = maxPrice(selected);
  const mostCost = bondCost(payout, limit);
  const toWrap = wrapNeeded(selected, payout);
  if (toWrap > 0n) {
    await send({
      address: selected.address,
      abi: wrappedNativeAbi,
      functionName: "deposit",
      args: [],
      value: toWrap,
    });
  }
  const allowance = await publicClient.readContract({
    address: selected.address,
    abi: erc20Abi,
    functionName: "allowance",
    args: [account, addresses.bondDepository],
  });
  if (allowance < mostCost) {
    await send({
      address: selected.address,
      abi: erc20Abi,
      functionName: "approve",
      args: [addresses.bondDepository, mostCost],
    });
  }
  await send({ ...depository, functionName: "buy", args: [selected.address, payout, limit] });
}

groupWhileTyping(payoutInput, render);
element("markets").onclick = (event) => {
  const button = (event.target as HTMLElement).closest<HTMLElement>("[data-asset]");
  if (!button) return;
  selected = markets.find((market) => market.address === button.dataset.asset);
  render();
};
element("bonds").onclick = (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>("button[data-id]");
  if (!button) return;
  const id = BigInt(button.dataset.id ?? 0);
  act(button, () => send({ ...depository, functionName: "claim", args: [id] }), load);
};
buyButton.onclick = () => act(buyButton, buy, load);

await startPage("bonds", load);
