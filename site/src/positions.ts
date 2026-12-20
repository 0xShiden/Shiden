import { lensAbi, nftAbi } from "./abis.ts";
import { account, addresses, publicClient } from "./chain.ts";

export type OwnedNft = {
  id: bigint;
  weight: bigint;
  staked: boolean;
  earned: bigint;
  poolPays: bigint;
};

/**
 * Ids one lens call covers. An id costs the call about 6,000 gas, or 24,000 if the wallet owns
 * it, so a page stays near 12 million gas. Check that against the launch RPC's call limit.
 */
const PAGE = 2_000n;

/** Every NFT the connected wallet owns, with what it has earned and what the pool would pay. */
export async function readOwnedNfts(): Promise<{ nfts: OwnedNft[]; totalStakedWeight: bigint }> {
  const nft = { address: addresses.nft, abi: nftAbi } as const;
  // The contract keeps no list per owner, so the lens checks who owns each id in the range.
  const page = async (from: bigint) =>
    account
      ? publicClient.readContract({
          address: addresses.lens,
          abi: lensAbi,
          functionName: "nftsOf",
          args: [account, from, from + PAGE - 1n],
        })
      : [];
  const [lastId, totalStakedWeight, first] = await Promise.all([
    publicClient.readContract({ ...nft, functionName: "lastId" }),
    publicClient.readContract({ ...nft, functionName: "totalStakedWeight" }),
    page(1n),
  ]);
  // Further pages exist only once more than `PAGE` NFTs have been minted.
  const starts: bigint[] = [];
  for (let from = PAGE + 1n; from <= lastId; from += PAGE) starts.push(from);
  const rest = await Promise.all(starts.map(page));
  const nfts = [first, ...rest].flat().map(({ id, weight, staked, earned, redeemQuote }) => ({
    id,
    weight,
    staked,
    earned,
    poolPays: redeemQuote,
  }));
  return { nfts, totalStakedWeight };
}
