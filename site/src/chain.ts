import { createPublicClient, createWalletClient, custom, defineChain, http } from "viem";
import type { Abi, Address, WalletClient } from "viem";
import { multicallAbi } from "./abis.ts";

const env = import.meta.env;

/** False until the contracts are deployed and the build is given a chain to read. */
export const configured = Boolean(env.VITE_RPC_URL);

export const chain = defineChain({
  id: Number(env.VITE_CHAIN_ID),
  name: env.VITE_CHAIN_NAME,
  nativeCurrency: { name: "HYPE", symbol: "HYPE", decimals: 18 },
  // viem refuses to start without a URL, which would stop the header from drawing. The
  // placeholder is never called: `startPage` reads nothing while the site is not configured.
  rpcUrls: { default: { http: [env.VITE_RPC_URL || "http://not-configured.invalid"] } },
  contracts: { multicall3: { address: env.VITE_MULTICALL3 as Address } },
});

export const addresses = {
  shiden: env.VITE_SHIDEN as Address,
  nft: env.VITE_NFT as Address,
  bondDepository: env.VITE_BOND_DEPOSITORY as Address,
  redemptionPool: env.VITE_REDEMPTION_POOL as Address,
  lens: env.VITE_LENS as Address,
  treasury: env.VITE_TREASURY as Address,
  kntq: env.VITE_KNTQ as Address,
  whype: env.VITE_WHYPE as Address,
};

/**
 * Bond markets the site lists. Both pay with 18-decimal tokens (SPEC.md section 6). Bonds take
 * only standard tokens, so HYPE is paid as WHYPE and the site wraps what the buyer is short.
 */
export const bondAssets = [
  { symbol: "KNTQ", address: addresses.kntq, wrapsNative: false },
  { symbol: "HYPE", address: addresses.whype, wrapsNative: true },
];

// Reads started together are folded into one call to Multicall3, so a screen costs one RPC
// call however many values it shows. The transport batches whatever cannot be folded.
export const publicClient = createPublicClient({
  chain,
  batch: { multicall: true },
  transport: http(undefined, { batch: true }),
});

const multicall = { address: env.VITE_MULTICALL3 as Address, abi: multicallAbi } as const;

let wallet: WalletClient | undefined;
export let account: Address | undefined;

/** Picks up a wallet that already trusts this site, without opening a prompt. */
export async function restoreWallet(): Promise<void> {
  if (!window.ethereum) return;
  wallet = createWalletClient({ chain, transport: custom(window.ethereum) });
  [account] = await wallet.getAddresses();
  // A different account or network changes every number on screen, so start again.
  window.ethereum.on("accountsChanged", () => location.reload());
  window.ethereum.on("chainChanged", () => location.reload());
}

/** Asks the wallet for an address. Sharing an address spends nothing. */
export async function connectWallet(): Promise<void> {
  // Some wallets inject themselves after the page has loaded, so look again.
  if (!wallet) await restoreWallet();
  if (!wallet) throw new Error("No wallet found. Install a browser wallet, then reload.");
  [account] = await wallet.requestAddresses();
}

export type Call = {
  address: Address;
  abi: Abi;
  functionName: string;
  args: readonly unknown[];
  /** Native HYPE sent with the call. Only wrapping uses it. */
  value?: bigint;
};

/** Simulates `call`, sends it from the connected wallet and waits for it to be mined. */
export async function send(call: Call): Promise<void> {
  if (!wallet || !account) throw new Error("Connect a wallet first.");
  // Refuse the wrong network: the same address there could be someone else's contract.
  if ((await wallet.getChainId()) !== chain.id) {
    // Adding first covers a wallet that has never seen this network. Known ones just switch.
    await wallet.addChain({ chain });
    await wallet.switchChain({ id: chain.id });
  }
  // A call that would revert stops here, with the contract's error, before the wallet opens.
  // The gas estimate starts with it, so both travel in one request.
  const [{ request }, gasEstimate] = await Promise.all([
    publicClient.simulateContract({ ...call, account }),
    publicClient.estimateContractGas({ ...call, account }),
  ]);
  // Twice the estimate. Reward math writes more storage once a second has passed, so a call
  // estimated in the same second as someone else's can need half as much gas again when it
  // lands. Unused gas is refunded, so the margin costs nothing.
  const hash = await wallet.writeContract({ ...request, gas: gasEstimate * 2n });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error("The transaction was reverted.");
}

/** Chain time in seconds. The user's clock can be wrong, so previews use the block's. */
export function chainTime(): Promise<bigint> {
  // Asked of Multicall3 rather than the node, so it folds into the screen's one call.
  return publicClient.readContract({ ...multicall, functionName: "getCurrentBlockTimestamp" });
}

/** Native HYPE held by `holder`. Asked of Multicall3 for the same reason as `chainTime`. */
export function readNativeBalance(holder: Address): Promise<bigint> {
  return publicClient.readContract({ ...multicall, functionName: "getEthBalance", args: [holder] });
}
