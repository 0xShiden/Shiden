// Keeps a table of who owns each Shiden NFT, so the site can list a wallet's NFTs without
// asking the chain about every id. It follows one event, ERC-721 `Transfer`, which covers a
// mint (from the zero address), a sale or gift, and a burn by merge (to the zero address).
//
// The table only says which ids to look at. Weights, earnings and payouts are still read
// from the chain, so a stale row can hide or show an NFT for a minute but never a wrong sum.

interface Env {
  DB: D1Database;
  RPC_URL: string;
  /** The ShidenNFT contract. */
  NFT: string;
  /** The block ShidenNFT was deployed in. Scanning starts here. */
  START_BLOCK: string;
}

type Log = { blockNumber: string; logIndex: string; topics: string[] };

// keccak256("Transfer(address,address,uint256)").
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef";
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";
// Blocks per `eth_getLogs` request. Check it against the launch RPC's range limit.
const CHUNK_BLOCKS = 5_000;
// A run stops after this many requests and the next run carries on, so one run stays short.
// Elysium makes about 330 blocks a minute, so 20 chunks a minute also catches up a backlog.
const MAX_CHUNKS = 20;

async function rpc<Result>(env: Env, method: string, params: unknown[]): Promise<Result> {
  const response = await fetch(env.RPC_URL, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const body = await response.json<{ result?: Result; error?: { message: string } }>();
  if (body.result === undefined) throw new Error(`${method}: ${body.error?.message}`);
  return body.result;
}

/** Applies every transfer since the cursor, oldest first, and moves the cursor forward. */
async function scan(env: Env): Promise<void> {
  const cursor = await env.DB.prepare("SELECT block FROM cursor").first<{ block: number }>();
  let from = cursor ? cursor.block + 1 : Number(env.START_BLOCK);
  // ponytail: reads up to the newest block. Elysium has one sequencer and does not reorganise
  // in normal running. If that changes, stop a few blocks short of the newest.
  const latest = Number(await rpc<string>(env, "eth_blockNumber", []));

  for (let chunk = 0; chunk < MAX_CHUNKS && from <= latest; chunk++) {
    const to = Math.min(from + CHUNK_BLOCKS - 1, latest);
    const logs = await rpc<Log[]>(env, "eth_getLogs", [
      { address: env.NFT, topics: [TRANSFER], fromBlock: toHex(from), toBlock: toHex(to) },
    ]);
    // An NFT can move twice in one block, so order decides who ends up owning it.
    logs.sort(
      (a, b) =>
        Number(a.blockNumber) - Number(b.blockNumber) || Number(a.logIndex) - Number(b.logIndex),
    );
    const statements = logs.map((log) => {
      // Topics are 32 bytes: the address is the last 20, the id is the whole word.
      const owner = `0x${log.topics[2].slice(26)}`;
      const id = Number(BigInt(log.topics[3]));
      return owner === ZERO_ADDRESS
        ? env.DB.prepare("DELETE FROM nfts WHERE id = ?").bind(id)
        : env.DB.prepare(
            "INSERT INTO nfts (id, owner) VALUES (?, ?) " +
              "ON CONFLICT (id) DO UPDATE SET owner = excluded.owner",
          ).bind(id, owner);
    });
    statements.push(
      env.DB.prepare(
        "INSERT INTO cursor (id, block) VALUES (1, ?) " +
          "ON CONFLICT (id) DO UPDATE SET block = excluded.block",
      ).bind(to),
    );
    // One transaction: the rows and the cursor move together, so a failed run is simply
    // repeated by the next one and applying the same transfers twice changes nothing.
    await env.DB.batch(statements);
    from = to + 1;
  }
}

function toHex(block: number): string {
  return `0x${block.toString(16)}`;
}

export default {
  async scheduled(_event: ScheduledController, env: Env): Promise<void> {
    await scan(env);
  },

  /** `GET /nfts?owner=0x…` answers with that wallet's NFT ids and the block they are true at. */
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const owner = url.searchParams.get("owner")?.toLowerCase() ?? "";
    if (request.method !== "GET" || url.pathname !== "/nfts") {
      return new Response("Not found", { status: 404 });
    }
    // Checked before it reaches the database, although the query is bound either way.
    if (!/^0x[0-9a-f]{40}$/.test(owner)) return new Response("Bad owner", { status: 400 });
    const [owned, cursor] = await env.DB.batch<{ id: number; block: number }>([
      env.DB.prepare("SELECT id FROM nfts WHERE owner = ? ORDER BY id").bind(owner),
      env.DB.prepare("SELECT block FROM cursor"),
    ]);
    return Response.json(
      { ids: owned.results.map((row) => row.id), block: cursor.results[0]?.block ?? null },
      // Ownership is public, so any page may read it.
      { headers: { "access-control-allow-origin": "*" } },
    );
  },
};
