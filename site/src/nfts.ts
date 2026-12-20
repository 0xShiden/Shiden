import { nftAbi } from "./abis.ts";
import { account, addresses, publicClient, send } from "./chain.ts";
import { dots, element } from "./dom.ts";
import { readOwnedNfts } from "./positions.ts";
import type { OwnedNft } from "./positions.ts";
import { act, format, nftName, startPage } from "./ui.ts";

const keptSelect = element<HTMLSelectElement>("kept");
const burnedSelect = element<HTMLSelectElement>("burned");
const mergeButton = element<HTMLButtonElement>("merge");
let unstaked: OwnedNft[] = [];
const FIELD_DOTS = 200n;

async function load(): Promise<void> {
  element("connect-prompt").hidden = account !== undefined;
  element("connected").hidden = account === undefined;
  if (!account) return;

  const [{ nfts, totalStakedWeight }, credited] = await Promise.all([
    readOwnedNfts(),
    publicClient.readContract({
      address: addresses.nft,
      abi: nftAbi,
      functionName: "claimable",
      args: [account],
    }),
  ]);
  const weight = nfts.reduce((sum, nft) => sum + nft.weight, 0n);
  const staked = nfts.reduce((sum, nft) => sum + (nft.staked ? nft.weight : 0n), 0n);
  // Credited rewards came from NFTs since unstaked or sent away. Any claim pays them too.
  const earned = nfts.reduce((sum, nft) => sum + nft.earned, credited);

  element("weight").textContent = format(weight);
  element("count").textContent = `Across ${nfts.length} NFT${nfts.length === 1 ? "" : "s"}`;
  element("staked").textContent = format(staked);
  element("share").textContent =
    totalStakedWeight === 0n
      ? "Nothing is staked yet"
      : `${(Number((staked * 10_000n) / totalStakedWeight) / 100).toFixed(2)}% of all staked weight`;
  element("earned").textContent = format(earned, 2);
  // Every staked weight in the protocol as one field of dots, with this wallet's part lit.
  const lit = totalStakedWeight === 0n ? 0 : Number((staked * FIELD_DOTS) / totalStakedWeight);
  element("share-dots").innerHTML = dots([
    [staked > 0n ? Math.max(lit, 1) : 0, "var(--lilac)"],
    [Number(FIELD_DOTS) - (staked > 0n ? Math.max(lit, 1) : 0), "var(--dark-grey)"],
  ]);

  element("empty").hidden = nfts.length > 0;
  element("rows").innerHTML = nfts
    .map((nft) => {
      const actions = nft.staked
        ? `<button class="button primary" data-call="claim" data-id="${nft.id}">Claim</button>` +
          `<button class="button" data-call="unstake" data-id="${nft.id}">Unstake</button>`
        : `<button class="button outline" data-call="stake" data-id="${nft.id}">Stake</button>`;
      const status = nft.staked
        ? '<span class="pill good">Staked</span>'
        : '<span class="pill">Not earning</span>';
      return (
        `<article class="card"><div class="between"><strong>${nftName(nft.id)}</strong>${status}</div>` +
        `<div><span class="figure number">${format(nft.weight)}</span> ` +
        `<span class="dim">weight</span></div><div class="facts small">` +
        `<div><span class="dim">Earned</span><span>${format(nft.earned, 2)} KNTQ</span></div>` +
        `<div><span class="dim">Pool pays now</span><span>${format(nft.poolPays, 2)} KNTQ</span>` +
        `</div></div><div class="between" style="justify-content: flex-start">${actions}</div>` +
        `</article>`
      );
    })
    .join("");

  unstaked = nfts.filter((nft) => !nft.staked);
  const options = unstaked
    .map(
      (nft) =>
        `<option value="${nft.id}">${nftName(nft.id)} · ${format(nft.weight)} weight</option>`,
    )
    .join("");
  keptSelect.innerHTML = options;
  burnedSelect.innerHTML = options;
  if (unstaked.length > 1) burnedSelect.selectedIndex = 1;
  renderMerge();
}

function renderMerge(): void {
  const kept = unstaked.find((nft) => nft.id.toString() === keptSelect.value);
  const burned = unstaked.find((nft) => nft.id.toString() === burnedSelect.value);
  const ready = kept !== undefined && burned !== undefined && kept !== burned;
  mergeButton.disabled = !ready;
  element("merge-result").textContent = ready
    ? `After merging, ${nftName(kept.id)} has ${format(kept.weight + burned.weight)} weight and ` +
      `${nftName(burned.id)} no longer exists.`
    : unstaked.length < 2
      ? "You need two unstaked NFTs to merge."
      : "Choose two different NFTs.";
}

// One listener for every row button: `data-call` names the contract function to send.
element("rows").onclick = (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>("button[data-call]");
  if (!button) return;
  const call = {
    address: addresses.nft,
    abi: nftAbi,
    functionName: button.dataset.call ?? "",
    args: [BigInt(button.dataset.id ?? 0)],
  };
  act(button, () => send(call), load);
};
keptSelect.onchange = renderMerge;
burnedSelect.onchange = renderMerge;
mergeButton.onclick = () =>
  act(
    mergeButton,
    () =>
      send({
        address: addresses.nft,
        abi: nftAbi,
        functionName: "merge",
        args: [BigInt(keptSelect.value), BigInt(burnedSelect.value)],
      }),
    load,
  );

await startPage("nfts", load);
