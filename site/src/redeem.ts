import { erc20Abi, nftAbi, redemptionAbi } from "./abis.ts";
import { addresses, publicClient, send } from "./chain.ts";
import { element } from "./dom.ts";
import { ONE } from "./math.ts";
import { readOwnedNfts } from "./positions.ts";
import type { OwnedNft } from "./positions.ts";
import { act, format, nftName, groupWhileTyping, parse, startPage } from "./ui.ts";

const minimumInput = element<HTMLInputElement>("minimum");
const understood = element<HTMLInputElement>("understood");
const sellButton = element<HTMLButtonElement>("sell");
let nfts: OwnedNft[] = [];
let selected: OwnedNft | undefined;
let poolBalance = 0n;
let totalWeight = 0n;

/** The pool is drawn as this many dots, in columns of `DOTS_PER_COLUMN`. */
const POOL_DOTS = 400n;
const DOTS_PER_COLUMN = 10n;

async function load(): Promise<void> {
  const pool = { address: addresses.redemptionPool, abi: redemptionAbi } as const;
  // The pool reads start with the NFT reads, so they share its first request.
  let owned;
  [poolBalance, totalWeight, owned] = await Promise.all([
    publicClient.readContract({
      address: addresses.kntq,
      abi: erc20Abi,
      functionName: "balanceOf",
      args: [addresses.redemptionPool],
    }),
    publicClient.readContract({ ...pool, functionName: "totalWeight" }),
    readOwnedNfts(),
  ]);
  nfts = owned.nfts;
  element("empty").hidden = nfts.length > 0;
  element("pool-balance").textContent = format(poolBalance);
  element("per-dot").textContent = format(poolBalance / POOL_DOTS);
  choose(nfts[0]);
}

/** Selects `nft` and suggests a minimum 1% under the quote, which the seller can change. */
function choose(nft: OwnedNft | undefined): void {
  selected = nft;
  understood.checked = false;
  minimumInput.value = nft ? format((nft.poolPays * 99n) / 100n, 2) : "";
  render();
}

/** Lights `lit` of the pool's dots, filling whole columns from the left and then part of one. */
function drawShare(lit: bigint): void {
  const field = element("share-dots");
  // A share too small for one dot still shows one, so a real payout never looks like nothing.
  const count = selected && lit === 0n ? 1n : lit;
  field.style.setProperty("--full-columns", (count / DOTS_PER_COLUMN).toString());
  field.style.setProperty("--extra-dots", (count % DOTS_PER_COLUMN).toString());
}

function render(): void {
  element("choices").innerHTML = nfts
    .map(
      (nft) =>
        `<button class="choice" data-id="${nft.id}" aria-pressed="${nft === selected}">` +
        `<span class="between"><strong>${nftName(nft.id)}</strong>` +
        `<strong>${format(nft.weight)}</strong></span>` +
        `<span class="between small dim"><span>${nft.staked ? "Staked" : "Not staked"}</span>` +
        `<span>weight</span></span></button>`,
    )
    .join("");

  const minimum = parse(minimumInput.value);
  sellButton.disabled = !selected || minimum === undefined || !understood.checked;
  // With no NFT chosen the panel has nothing to show, so it is muted like an unloaded screen.
  sellButton.closest("section")?.classList.toggle("unloaded", !selected);
  drawShare(selected && totalWeight > 0n ? (selected.weight * POOL_DOTS) / totalWeight : 0n);
  if (!selected) return;
  const name = nftName(selected.id);
  const perWeight = format((poolBalance * ONE) / totalWeight, 6);
  element("understood-name").textContent = name;
  element("staked-note").textContent = selected.staked
    ? `${name} is staked, so it is unstaked first and the ${format(selected.earned, 2)} KNTQ ` +
      "it has earned is added to your claimable balance."
    : "";
  element("taker").textContent = name;
  // Tenths of a percent, rounded down like the payout.
  element("share").textContent = `${format((selected.weight * 100n * ONE) / totalWeight, 1)}%`;
  element("payout").textContent = format(selected.poolPays, 2);
  element("payout-line").textContent =
    `${format(selected.weight)} weight × ${perWeight} KNTQ per weight`;
  element("pool-after").textContent =
    `${format(poolBalance)} → ${format(poolBalance - selected.poolPays)} KNTQ`;
  element("weight-after").textContent =
    `${format(totalWeight)} → ${format(totalWeight - selected.weight)}`;
  element("price").textContent = `${perWeight}, unchanged`;
  sellButton.textContent = `Sell ${name} for ${format(selected.poolPays, 2)} KNTQ`;
}

/** Approves the pool for this one NFT if needed, then sells it for at least the minimum. */
async function sell(): Promise<void> {
  const minimum = parse(minimumInput.value);
  if (!selected || minimum === undefined) return;
  const approved = await publicClient.readContract({
    address: addresses.nft,
    abi: nftAbi,
    functionName: "getApproved",
    args: [selected.id],
  });
  if (approved !== addresses.redemptionPool) {
    // This NFT only, not setApprovalForAll: the pool can then never take another one.
    await send({
      address: addresses.nft,
      abi: nftAbi,
      functionName: "approve",
      args: [addresses.redemptionPool, selected.id],
    });
  }
  await send({
    address: addresses.redemptionPool,
    abi: redemptionAbi,
    functionName: "redeem",
    args: [selected.id, minimum],
  });
}

element("choices").onclick = (event) => {
  const choice = (event.target as HTMLElement).closest<HTMLElement>("[data-id]");
  if (choice) choose(nfts.find((nft) => nft.id.toString() === choice.dataset.id));
};
groupWhileTyping(minimumInput, render);
understood.onchange = render;
sellButton.onclick = () => act(sellButton, sell, load);

await startPage("redeem", load);
