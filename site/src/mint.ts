import { formatUnits } from "viem";
import { erc20Abi, nftAbi } from "./abis.ts";
import { account, addresses, publicClient, send } from "./chain.ts";
import { element } from "./dom.ts";
import { MIN_MINT, mintCost, mintWeight, tierIndex, TIERS } from "./math.ts";
import { act, format, groupWhileTyping, parse, startPage } from "./ui.ts";

const amountInput = element<HTMLInputElement>("amount");
const mintButton = element<HTMLButtonElement>("mint");
let balance = 0n;
let weightEverMinted = 0n;

async function load(): Promise<void> {
  // Started together, so both reads travel in one request.
  [weightEverMinted, balance] = await Promise.all([
    publicClient.readContract({
      address: addresses.nft,
      abi: nftAbi,
      functionName: "weightEverMinted",
    }),
    account
      ? publicClient.readContract({
          address: addresses.shiden,
          abi: erc20Abi,
          functionName: "balanceOf",
          args: [account],
        })
      : 0n,
  ]);
  element("balance").textContent = account ? format(balance) : "–";
  render();
}

/** The tiers are fixed, so they are drawn before the chain answers. */
function drawTiers(selected: number): void {
  element("tiers").innerHTML = TIERS.map(
    (each, index) =>
      // Every tier up to the chosen one is marked, so the row reads as a ladder being climbed.
      `<button class="choice${index <= selected ? " reached" : ""}" ` +
      `data-minimum="${each.minimum}" aria-pressed="${index === selected}">` +
      `<span class="small dim">${each.name}</span>` +
      `<strong>${(Number(each.multiplierBps) / 10_000).toFixed(2)}x</strong>` +
      `<span class="small dim">${format(each.minimum)}+ SHIDEN</span></button>`,
  ).join("");
}

/** Redraws the preview from the typed amount. Reads nothing from the chain. */
function render(): void {
  const amount = parse(amountInput.value) ?? 0n;
  const tier = tierIndex(amount);
  const weight = mintWeight(amount, weightEverMinted);
  const recycled = amount / 2n; // Rounds down, as the contract does, so at least half is destroyed.

  const problem =
    amount < MIN_MINT
      ? "The minimum burn is 1,000 SHIDEN."
      : account && amount > balance
        ? "That is more than your balance."
        : "";
  element("problem").textContent = problem;
  element("problem").hidden = problem === "";
  mintButton.disabled = problem !== "" || !account;
  mintButton.textContent = account ? "Burn and mint" : "Connect a wallet to mint";

  drawTiers(tier);
  element("weight").textContent = format(weight);
  element("multiplier").textContent =
    tier < 0
      ? "None"
      : `${TIERS[tier].name} ${(Number(TIERS[tier].multiplierBps) / 10_000).toFixed(2)}x`;
  element("cost").textContent =
    `${format(mintCost(weightEverMinted), 4)} → ${format(mintCost(weightEverMinted + weight), 4)}`;
  element("destroyed").textContent = format(amount - recycled);
  element("recycled").textContent = format(recycled);
}

/** Approves exactly `amount` if the allowance is short, then mints. */
async function mint(): Promise<void> {
  const amount = parse(amountInput.value);
  if (amount === undefined || !account) return;
  const allowance = await publicClient.readContract({
    address: addresses.shiden,
    abi: erc20Abi,
    functionName: "allowance",
    args: [account, addresses.nft],
  });
  if (allowance < amount) {
    // The exact amount, never unlimited: a later bug could then spend no more than this burn.
    await send({
      address: addresses.shiden,
      abi: erc20Abi,
      functionName: "approve",
      args: [addresses.nft, amount],
    });
  }
  await send({ address: addresses.nft, abi: nftAbi, functionName: "mint", args: [amount] });
}

groupWhileTyping(amountInput, render);
element("max").onclick = () => {
  amountInput.value = formatUnits(balance, 18);
  render();
};
element("tiers").onclick = (event) => {
  const choice = (event.target as HTMLElement).closest<HTMLElement>("[data-minimum]");
  if (!choice) return;
  amountInput.value = format(BigInt(choice.dataset.minimum ?? 0));
  render();
};
mintButton.onclick = () => act(mintButton, mint, load);

drawTiers(tierIndex(parse(amountInput.value) ?? 0n));
await startPage("mint", load);
