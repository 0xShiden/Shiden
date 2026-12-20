# Shiden indexer

A Cloudflare worker that keeps a table of who owns each Shiden NFT, so the site can list a
wallet's NFTs without asking the chain about every id.

- Every minute it reads new ERC-721 `Transfer` events from the NFT contract and updates the
  table. A mint is a transfer from the zero address and a merge burns to it, so this one
  event covers mints, sales, gifts and burns.
- `GET /nfts?owner=0x…` answers `{ "ids": [1, 4], "block": 123 }`: the wallet's NFT ids and
  the last block the table has read.
- The table only says which ids to look at. Weights, earnings and payouts stay on chain.

## Try it on a local chain

Start anvil and deploy as `site/README.md` describes, then from this folder:

    printf 'RPC_URL=http://127.0.0.1:8545\nNFT=<the VITE_NFT address>\nSTART_BLOCK=0\n' > .dev.vars
    npx wrangler d1 execute DB --local --file=schema.sql
    npx wrangler dev --local --test-scheduled

Each visit to `http://localhost:8787/__scheduled?cron=*+*+*+*+*` runs one scan.

## Launch

Needs the contracts deployed first. Check `npx wrangler whoami` shows the right account, then:

1. `npx wrangler d1 create shiden-indexer`, and put the id it prints in `wrangler.jsonc`.
2. `npx wrangler d1 execute DB --remote --file=schema.sql`.
3. Fill `NFT` and `START_BLOCK` (the block ShidenNFT was deployed in) in `wrangler.jsonc`.
4. `npx wrangler secret put RPC_URL`.
5. `npx wrangler deploy`.

`CHUNK_BLOCKS` in `src/index.ts` must fit the RPC's `eth_getLogs` range limit.
