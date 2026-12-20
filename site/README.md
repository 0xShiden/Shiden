# Shiden site

The landing page and the app, in plain TypeScript and CSS. `viem` is the only runtime
dependency. It follows `../STYLE.md` wherever that applies to a website.

## Run it

    npm install
    npm run dev      # http://localhost:5173
    npm test         # the bigint math that mirrors the contracts
    npm run build    # type-checks, then writes dist/
    npm run format   # prettier at 100 characters

Addresses, chain id and RPC URL come from `.env.local`. Copy `.env.example` to start.

## Try it on a local chain

Nothing is deployed yet, so `dev/Local.s.sol` deploys the contracts to anvil with a few NFTs
and two bond markets:

    anvil --hardfork osaka
    forge script site/dev/Local.s.sol:Local --rpc-url http://127.0.0.1:8545 --broadcast \
      --private-key <an anvil test key>
    cast rpc anvil_setCode 0xcA11bde05977b3631167028862bE2a173976CA11 \
      $(cast code 0xcA11bde05977b3631167028862bE2a173976CA11 --rpc-url elysium)

The last command copies Multicall3 from Elysium, because a fresh anvil does not have it and
every read goes through it.

Run the script from the repository root, then copy the `VITE_` lines it prints into
`site/.env.development.local` with `VITE_CHAIN_ID=31337`, `VITE_CHAIN_NAME=Local`,
`VITE_RPC_URL=http://127.0.0.1:8545` and the `VITE_MULTICALL3` line from `.env.example`.

## Layout

- `index.html` is the landing page and `docs.html` is the documentation, written from
  `SPEC.md` and read without a chain. The other five HTML files are one screen each.
- `src/chain.ts` holds addresses, the clients and `send`, the only place a transaction is made.
- `src/abis.ts` lists exactly the contract functions the site calls.
- `src/math.ts` mirrors contract formulas for previews. `src/math.test.ts` checks it.
- `src/positions.ts` reads the wallet's NFTs. `src/ui.ts` and `src/dom.ts` are shared helpers.

## Where it differs from STYLE.md

- Errors are caught in two places in `src/ui.ts`: `act`, because a wallet can refuse a request,
  and `startPage`, because the RPC can be unreachable. Both only tell the user. Nothing on
  chain is left half done.
- A few lines pass 100 characters where a string cannot be split: ABI signatures and some
  template strings.

## Deploying

`npm run deploy` builds the site and uploads `dist/` to Cloudflare, which serves it at
shiden.tech and www.shiden.tech (see `wrangler.jsonc`). Sign in first with `npx wrangler login`
and check the account with `npx wrangler whoami`.
