# Shiden: read this before launch

Every time a token trades, somebody collects a fee. Usually that somebody is a liquidity provider who showed up for the launch and will be gone by the weekend.

We built Shiden so the protocol collects it instead, and passes most of it on to the people who commit.

This is the whole design in one read: how it works, where every percent goes, what we control, and what can hurt you. We'd rather you hear the uncomfortable parts from us, so they're in here too.

**Launch: [DATE TBD]. Launch price: [TBD]. Contracts: [TBD].**

## The loop

Here's the whole machine in five lines.

1. Shiden owns the liquidity SHIDEN trades in. Trading fees are protocol income.
2. Bonds sell SHIDEN from the protocol's inventory for outside assets, which the treasury keeps and puts to work.
3. You burn SHIDEN to mint an NFT. Staked NFTs are the only claim on that income, paid in KNTQ.
4. Half of every burn is destroyed. The other half goes back to inventory, to be sold as the next bonds.
5. Repeat. Supply only ever goes down.

Now the things Shiden is not, because you'll see people claim otherwise. There's no backing value. No guaranteed redemption price. No APY target. And no mint function, anywhere.

## 100 million, and that's it

100,000,000 SHIDEN are created once, when the token deploys. It's a plain ERC-20: no owner, no pause, no blacklist, no transfer tax. We left out everything that would let us mess with it.

Where the supply starts:

- 50M sits in the launch pool, owned by the treasury
- 30M is the opening bond inventory
- 20M is the team's, locked on-chain

About that team allocation. Nothing unlocks for six months. After that it drips out second by second for another eighteen. The lock is OpenZeppelin's VestingWallet and the dates are fixed at deploy. We can't speed it up, pause it or claw anything back, and neither can anyone else. Locked tokens can't be burned for NFTs either, so the team can't mint early weight with them.

## A pool nobody can pull

SHIDEN trades against KNTQ, Kinetiq's governance token, in a Uniswap v4 pool on Elysium.

The pool launches one-sided: 50M SHIDEN, zero KNTQ, covering every price from launch upward. The treasury owns that position and there is no function to remove it. Not a timelock, not a promise. The function doesn't exist. Only fees can be collected.

The flip side, and we want this to be loud: **the protocol puts no bids below the launch price.** If SHIDEN trades under launch, we are not there catching it.

Because the position is a fixed curve, you can read off how much supply leaves the pool as price climbs:

- 2x launch: 14.6M SHIDEN bought out of the pool
- 4x: 25.0M
- 10x: 34.2M
- 100x: 45.0M

Anyone can add their own liquidity too. Worth knowing: outside positions (and the protocol's own float, more on that below) earn their slice of each trade's fee directly. Only what the treasury's launch position earns flows into the revenue split.

## Fees that lean

We didn't write the fee logic. The pool runs Uniswap Labs' VolatilePair hook with zero code changes. It needs no oracle, only the pool's own price.

At rest it's simple: 1% to buy, 1% to sell.

When price moves, the fees lean. One side climbs to as much as 2% and the other drops toward 0%, so the two still add up to 2%. Chase a move inside the same block and you pay up to 1% more. At launch settings, nothing goes above 3% per side.

"At launch settings" is doing real work in that sentence. The hook itself can never be upgraded, but the team multisig can change the fee settings instantly, and Uniswap's limits are wide: roughly 100% per side. The 3% ceiling is how we're launching. It isn't a law of the contract.

## Burn it, and it's gone

This is the heart of it, so slow down here.

Burning SHIDEN mints an NFT with a fixed weight. Half of what you burn is destroyed forever. The other half goes to bond inventory.

**There is no way back. An NFT can never be turned into tokens again.** If you aren't sure, don't burn.

**Weight gets more expensive.** The first weight costs 1 SHIDEN. Every mint nudges the price up, and it reaches 2 SHIDEN once 50M weight exists. It's priced on weight *ever* minted, so it never comes back down, and a big mint pays its way up the curve instead of getting the starting price. Being early is cheaper. That's deliberate.

**Size buys rarity.** No dice, no reveals. The amount you burn in a single mint decides it:

- Common: 1,000+ SHIDEN, 1.00x weight
- Rare: 10,000+, 1.25x
- Epic: 100,000+, 1.75x
- Legendary: 1,000,000+, 2.50x

1,000 SHIDEN is the minimum.

**There's a ceiling.** However the supply gets burned, recycled and burned again, total weight can never pass 179.13M. We proved it, then tried to break it with simulations, and couldn't.

Your weight never fades. You can transfer the NFT or sell it. You can merge two into one and the weights add exactly. You can't split one.

## Getting paid

Only staked NFTs earn, and they earn in KNTQ, in proportion to weight.

Staking doesn't take the NFT anywhere. It stays in your wallet, with no lockup and no cooldown. Unstake whenever you like.

Rewards don't land in lumps. They stream, spread over at most 7 days from the latest deposit. You earn from the moment you stake and not a second before. If less than 1,000,000 weight is staked, the stream simply waits.

Sell or transfer an NFT and it unstakes itself. What it already earned stays with you. The buyer gets the future, you keep the past.

One thing existing stakers should know: a new NFT shares income from the second it's staked. Early burns dilute earlier burners. The rising mint price is what pushes back on that.

## Where every percent goes

When the launch position earns fees in KNTQ:

- 64.8% to NFT stakers
- 7.2% to the redemption pool
- 9% to buybacks
- 9% to the team
- 5% to bond rebates
- 5% to the float

When it earns fees in SHIDEN: 45% destroyed, 45% to bond inventory, 10% to the float.

When the treasury earns on bonded assets: 90% to NFT stakers, 10% to the redemption pool. The team takes none of that.

Nobody has to wait for us to push a button. Anyone can collect the launch position's fees, and the split happens in the same transaction.

## Bonds

A bond is you buying SHIDEN directly from the protocol with an outside asset. Bonds never mint. They can only sell what's sitting in inventory.

The price is a running auction. Every purchase pushes it up. Every quiet hour lets it slide back down in a straight line. Nobody sets a discount. The auction finds the price, which means a bond can be cheaper than the market or more expensive. Check before you buy.

The rest of the rules:

- Your SHIDEN unlocks evenly over 5 days.
- A round lasts 5 days and sells a fixed capacity. One purchase can take at most 10% of it.
- Within a round, the price can't fall below half of where the round started. With no buyers at all, it gets there in 2.5 days.
- After the 5 days, the next purchase opens a new round at whatever price it pays. So if nobody competes, the price can halve every 5 days. That's the market setting the minimum, and it's intended.
- You name the highest price you'll accept. If someone gets in first and pushes past it, your purchase reverts.

Bond buyers also get a kickback. 5% of KNTQ trading fees fill a rebate pot, and every bond takes a share based on how much of the round it buys. It vests with your bond and arrives when you claim. The pot is shared across all markets, so whoever buys first takes the bigger bite, and you can't set a minimum rebate.

Two markets open at launch: KNTQ and HYPE. The app wraps your HYPE for you.

Whatever you pay goes straight to the treasury. It is principal from that moment on.

## The treasury

The treasury holds the locked launch position and everything bonds bring in. One rule runs through it: **principal is never paid out. Only what it earns is.**

"Earns" is strict here. Income means fees and rewards a strategy actually pays. If a position's price goes up on paper, that isn't income, and nobody gets paid from it.

Capital can only go into approved strategies. A new one goes live 24 hours after approval, so you always get a day to look at it and react. Removing one is instant. There's no borrowing at launch.

Two honest caveats. First, inside the Uniswap v4 strategy the multisig picks the pools freely, so principal there is protected by trust in us, not by code. Second, there may be no strategy income at all on day one. The first strategy has no deep pool it can use yet, and income earned in HYPE has to wait until it can be swapped to KNTQ. At launch, trading fees are the income.

## Buybacks and the float

9% of KNTQ fees buy SHIDEN back in the launch pool. Every token bought is treated like a burn: half destroyed, half to inventory. The buyback contract has no withdraw function, and no single buyback can move the price more than 2%.

The float is a separate stock of SHIDEN and KNTQ that market-makes in the launch pool, only at or above the launch price. What it earns goes back into it. It can lose money too.

## The exit, such as it is

If you want out of an NFT, you can sell it to someone, or sell it to the protocol's redemption pool for KNTQ. The pool destroys the NFT.

The pool is fed by 10% of the stakers' share of revenue, and the price is plain arithmetic: the KNTQ in the pool, times your weight, divided by total weight. First come, first served. Your sale doesn't change the price per weight for the next person. You set a minimum payout so a mint landing ahead of you can't shortchange you.

One practical warning. Always use redeem in the app. If you transfer an NFT straight to the pool's address, you get nothing for it.

And the important one: **this is not a floor.** The pool can only pay with the KNTQ it actually holds. On day one that's zero.

## What we control

We'd rather you know exactly how much you're trusting us. The team multisig can:

- Change trading fees within Uniswap's limits (about 100% per side), with no delay
- Open and close bond markets, and set their capacity and opening price
- Approve treasury strategies (live after 24 hours) and move principal between them
- Approve the float's market maker (live after 24 hours)
- Name the operators that run buybacks and market-making

It can't mint SHIDEN. It can't withdraw the launch liquidity. It can't withdraw bond inventory. It can't speed up the team lock.

Right now that multisig is a Safe with a single signer. [SIGNER PLAN TBD] Strategy choices and the float operator run on trust in the team, not only on code. If that's a dealbreaker for you, better to know today.

## How this can go wrong

No sugar on these.

- **Audit status.** The hook is Uniswap's code, audited by OpenZeppelin, with one setting added after that audit. Shiden's own contracts: [AUDIT STATUS TBD].
- **The hook is forever.** The pool can't swap its hook and the liquidity can't move. A bug in it could not be patched.
- **Nothing under launch.** Below the launch price, the protocol has no bids.
- **Burns are final.** Your only exits are a buyer or the redemption pool, at whatever that pool can afford.
- **Income follows volume.** Launch-week volume won't last. There's no yield target. Anyone quoting you an APY is making it up.
- **KNTQ risk.** Rewards, rebates and the pool all run on KNTQ, which its issuer can upgrade. Same for wrapped HYPE.
- **Dilution.** Every new mint shares the income right away.
- **Us.** See the section above.

## Links

- App: [TBD]
- Docs: [TBD]
- Contracts: [TBD]

None of this is financial advice. Check every address against the official docs before you sign anything.
