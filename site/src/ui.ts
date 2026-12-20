import { BaseError, ContractFunctionRevertedError, formatUnits, parseUnits } from "viem";
import { account, configured, connectWallet, restoreWallet } from "./chain.ts";
import { element, logoSvg } from "./dom.ts";
import { regroup } from "./math.ts";

const PAGES = [
  ["overview", "Overview"],
  ["mint", "Mint"],
  ["nfts", "My NFTs"],
  ["redeem", "Redeem"],
  ["bonds", "Bonds"],
  ["docs", "Docs"],
];

/** Restores the wallet, draws the header and loads the screen. Call once per screen. */
export async function startPage(current: string, load: () => Promise<void>): Promise<void> {
  await restoreWallet();
  const links = PAGES.map(
    ([page, label]) =>
      `<a href="${page}.html"${page === current ? ' aria-current="page"' : ""}>${label}</a>`,
  ).join("");
  const drawHeader = () => {
    const short = account ? `${account.slice(0, 6)}…${account.slice(-4)}` : "Connect wallet";
    element("header").innerHTML =
      `<a class="logo" href="index.html">${logoSvg(30)}Shiden</a><nav>${links}</nav>` +
      `<button id="connect" class="button">${short}</button>`;
    const connect = element<HTMLButtonElement>("connect");
    connect.disabled = account !== undefined;
    connect.onclick = () => act(connect, connectWallet, () => (drawHeader(), load()));
  };
  drawHeader();
  // Until the first read succeeds, the stylesheet mutes placeholders and hides empty parts.
  document.body.classList.add("unloaded");
  if (!configured) {
    element("status").textContent = "Shiden is not live yet. The app opens at launch.";
    return;
  }
  // A wrong address or an unreachable RPC would otherwise leave a screen of dashes.
  await load().then(
    () => document.body.classList.remove("unloaded"),
    (error) => {
      element("status").className = "status failed";
      element("status").textContent = `Could not read from the chain. ${explain(error)}`;
    },
  );
}

let doneTimer: ReturnType<typeof setTimeout> | undefined;

/** Runs a wallet action from `button`, reports how it went, then runs `after` on success. */
export async function act(
  button: HTMLButtonElement,
  action: () => Promise<void>,
  after: () => unknown,
): Promise<void> {
  const status = element("status");
  button.disabled = true;
  clearTimeout(doneTimer);
  status.className = "status";
  status.textContent = "Waiting for your wallet…";
  // The one try/catch in the site: a wallet can refuse and a simulation can revert, and the
  // user has to be told which. Nothing on chain is left half done by catching here.
  try {
    await action();
    await after();
    status.textContent = "Done.";
    // The confirmation clears itself so it never sits on top of a button.
    clearTimeout(doneTimer);
    doneTimer = setTimeout(() => (status.textContent = ""), 4_000);
  } catch (error) {
    status.className = "status failed";
    status.textContent = explain(error);
  }
  button.disabled = false;
}

function explain(error: unknown): string {
  if (!(error instanceof BaseError)) return error instanceof Error ? error.message : String(error);
  const revert = error.walk((cause) => cause instanceof ContractFunctionRevertedError);
  if (revert instanceof ContractFunctionRevertedError && revert.data) {
    return `The contract refused: ${revert.data.errorName}.`;
  }
  return error.shortMessage;
}

/** `value` in whole tokens with thousands separators, rounded down to `fractionDigits`. */
export function format(value: bigint, fractionDigits = 0): string {
  const step = 10n ** BigInt(18 - fractionDigits);
  const [whole, fraction = ""] = formatUnits((value / step) * step, 18).split(".");
  const grouped = BigInt(whole).toLocaleString("en-US");
  return fractionDigits ? `${grouped}.${fraction.padEnd(fractionDigits, "0")}` : grouped;
}

/** Reads a typed token amount. Returns undefined for anything that is not a plain number. */
export function parse(text: string): bigint | undefined {
  const plain = text.replaceAll(",", "").trim();
  return /^\d+(\.\d{0,18})?$/.test(plain) ? parseUnits(plain, 18) : undefined;
}

/** Keeps the commas of an amount field right while it is typed in, then runs `after`. */
export function groupWhileTyping(input: HTMLInputElement, after: () => void): void {
  input.oninput = () => {
    // The caret stays after the same digit: count what is right of it, commas aside.
    const right = input.value.slice(input.selectionStart ?? 0).replaceAll(",", "").length;
    input.value = regroup(input.value);
    let caret = input.value.length;
    for (let seen = 0; seen < right; caret--) if (input.value[caret - 1] !== ",") seen++;
    input.setSelectionRange(caret, caret);
    after();
  };
}

/** "4d 8h", "3h 12m" or "5m". */
export function duration(seconds: bigint): string {
  const minutes = seconds / 60n;
  const hours = minutes / 60n;
  if (hours >= 24n) return `${hours / 24n}d ${hours % 24n}h`;
  return hours > 0n ? `${hours}h ${minutes % 60n}m` : `${minutes}m`;
}

/** NFT ids are shown as "#0042". */
export function nftName(id: bigint): string {
  return `#${id.toString().padStart(4, "0")}`;
}
