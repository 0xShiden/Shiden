# Shiden

Protocol-owned liquidity on Elysium. SHIDEN trades against KNTQ in a Uniswap v4 pool whose launch position belongs to the treasury and can never be withdrawn. Trading fees are protocol income, paid in KNTQ to holders who burn SHIDEN for staked NFTs.

1. The protocol owns the liquidity SHIDEN trades in. Its trading fees are income.
2. Bonds sell SHIDEN from inventory for outside assets, which the treasury puts to work.
3. Burning SHIDEN mints an NFT. Staked NFTs are the only claim on income.
4. Half of every burn is destroyed. The other half returns to inventory for the next bonds.

There is no mint function, no backing value and no guaranteed redemption price.

## Deployments (Elysium, chain id 99901)

All contracts are verified on the [Elysium explorer](https://elysium.kinetiq.xyz).

| Contract | Address |
|---|---|
| Shiden (SHIDEN token) | [`0x987faC0c0cf9360C0E9eB8701f3FfCe815f61D6a`](https://elysium.kinetiq.xyz/address/0x987faC0c0cf9360C0E9eB8701f3FfCe815f61D6a) |
| ShidenNFT | [`0xc0dC77E7b945Dc5924CD4c6F41CbD97D2BdEb3Aa`](https://elysium.kinetiq.xyz/address/0xc0dC77E7b945Dc5924CD4c6F41CbD97D2BdEb3Aa) |
| Treasury | [`0xD148556fA04eBaBF69401E7e22e3e6Baff818482`](https://elysium.kinetiq.xyz/address/0xD148556fA04eBaBF69401E7e22e3e6Baff818482) |
| BondDepository | [`0x0B74ddA033e53CCba474d118A6Cf36f2d3608f55`](https://elysium.kinetiq.xyz/address/0x0B74ddA033e53CCba474d118A6Cf36f2d3608f55) |
| RedemptionPool | [`0x9A2A3932eFb13120F1b1857967dB3848700BdE6c`](https://elysium.kinetiq.xyz/address/0x9A2A3932eFb13120F1b1857967dB3848700BdE6c) |
| Buyback | [`0x1A45bA770CCC9032d33ae1c439CE7e3F0eC6f3b0`](https://elysium.kinetiq.xyz/address/0x1A45bA770CCC9032d33ae1c439CE7e3F0eC6f3b0) |
| Float | [`0xEE87B6d4a89a60fa30240461727Cfd74c656f3a3`](https://elysium.kinetiq.xyz/address/0xEE87B6d4a89a60fa30240461727Cfd74c656f3a3) |
| MarketMaker | [`0xE00b0CD3B8BEA3e702cB1A1146A1dDB549502Bf7`](https://elysium.kinetiq.xyz/address/0xE00b0CD3B8BEA3e702cB1A1146A1dDB549502Bf7) |
| UniswapV4Strategy | [`0x1e0Acb82f5a2D2D0C1B0925A15714033A8877169`](https://elysium.kinetiq.xyz/address/0x1e0Acb82f5a2D2D0C1B0925A15714033A8877169) |
| TeamLocker | [`0x80F382c40B48B21745057cD836387E354EAC1fAD`](https://elysium.kinetiq.xyz/address/0x80F382c40B48B21745057cD836387E354EAC1fAD) |
| Launcher | [`0xb6D2deB714218D9bAa8C3DD75240749C91909A85`](https://elysium.kinetiq.xyz/address/0xb6D2deB714218D9bAa8C3DD75240749C91909A85) |
| ShidenLens (read-only views) | [`0x340034E2933B265e12A8C0FF5250abB4e8CDC73A`](https://elysium.kinetiq.xyz/address/0x340034E2933B265e12A8C0FF5250abB4e8CDC73A) |
| VolatilePair hook (proxy) | [`0xbA7fcd307FF70f925144D313A8Ff1b6C9Ce73cC0`](https://elysium.kinetiq.xyz/address/0xbA7fcd307FF70f925144D313A8Ff1b6C9Ce73cC0) |
| VolatilePair hook (implementation) | [`0x22Cc7C4f86e9ccf9FC680Ca22Fe1FfA7448FA24b`](https://elysium.kinetiq.xyz/address/0x22Cc7C4f86e9ccf9FC680Ca22Fe1FfA7448FA24b) |
| Multisig (Safe) | [`0x434B9F472B3Bb57Af9186Bdce39eaFFa7e97f5Dc`](https://elysium.kinetiq.xyz/address/0x434B9F472B3Bb57Af9186Bdce39eaFFa7e97f5Dc) |

Launch pool: SHIDEN/KNTQ on the Uniswap v4 PoolManager, dynamic fee (`0x800000`), tick spacing 60, hooked by the VolatilePair proxy above. The treasury's launch position is PositionManager token id `433496`.

External contracts:

| | Address |
|---|---|
| Uniswap v4 PoolManager | [`0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1`](https://elysium.kinetiq.xyz/address/0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1) |
| KNTQ | [`0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0`](https://elysium.kinetiq.xyz/address/0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0) |
| WHYPE | [`0xbA876237B0F021A6c6D852d6c26E107997cC5E81`](https://elysium.kinetiq.xyz/address/0xbA876237B0F021A6c6D852d6c26E107997cC5E81) |

## Supply

100,000,000 SHIDEN, minted once at deploy. Plain ERC-20: no owner, no pause, no blacklist, no transfer tax.

- 50M in the one-sided launch position, owned by the treasury, covering every price from launch upward
- 30M opening bond inventory
- 20M team allocation in TeamLocker: 6-month cliff, then linear over 18 months

## Fee split

| Launch position fees in KNTQ | |
|---|---|
| NFT stakers | 64.8% |
| Buybacks | 9% |
| Team | 9% |
| Redemption pool | 7.2% |
| Bond rebates | 5% |
| Float | 5% |

Fees earned in SHIDEN: 45% destroyed, 45% to bond inventory, 10% to the float. Treasury strategy income: 90% to stakers, 10% to the redemption pool.

## Contracts

| | |
|---|---|
| [`Shiden`](src/Shiden.sol) | The token. Fixed supply, burnable. |
| [`ShidenNFT`](src/ShidenNFT.sol) | Burn SHIDEN to mint weighted NFTs; stake them to earn streamed KNTQ. |
| [`Treasury`](src/Treasury.sol) | Holds the launch position and bonded assets. Pays out income only, never principal. |
| [`BondDepository`](src/BondDepository.sol) | Sells inventory for outside assets through a rising/decaying auction, 5-day vesting. |
| [`RedemptionPool`](src/RedemptionPool.sol) | Buys NFTs back for KNTQ pro rata to weight and destroys them. |
| [`Buyback`](src/Buyback.sol) | Buys SHIDEN in the launch pool with its KNTQ share. |
| [`Float`](src/Float.sol) / [`MarketMaker`](src/MarketMaker.sol) | Separate stock that makes markets at or above the launch price. |
| [`UniswapV4Strategy`](src/UniswapV4Strategy.sol) | Treasury strategy that provides liquidity in other v4 pools. |
| [`TeamLocker`](src/TeamLocker.sol) | Vesting lock for the team allocation. |
| [`Launcher`](src/Launcher.sol) | One-shot: creates the pool, seeds the launch position, renounces the hook admin. |
| [`ShidenLens`](src/ShidenLens.sol) | Stateless batched reads for the site. |

The hook is Uniswap Labs' [VolatilePair hook](https://github.com/Uniswap/v4-hooks-public), unmodified. Nobody holds its admin role, so it cannot be upgraded.

## Build and test

Requires [Foundry](https://getfoundry.sh).

```bash
git clone --recursive https://github.com/0xShiden/Shiden.git
cd Shiden
forge build
forge test
```

Fork tests against Elysium run with `FORK_TESTS=true forge test`. `script/Deploy.s.sol` is the script that produced the deployment above.

`site/` is the web app and `indexer/` is a Cloudflare Worker that indexes protocol events.

## Risks

- The hook and launch liquidity are permanent. A bug in the hook cannot be patched.
- The protocol places no bids below the launch price.
- Burns are final. The redemption pool only pays with the KNTQ it holds; it is not a floor.
- The multisig can change pool fees within Uniswap's limits, open bond markets, and approve strategies and the market maker (live after 24 hours).

None of this is financial advice. Check every address against this repository before signing anything.
