# 5. Check the odds with the provider on every bet

## Context
The odds service is the source of truth, and prices change many times per second. But bets must be answered in 400 ms with 99.95% availability. Depending on the provider puts both targets at risk.

## Options considered
| Option | For | Against |
|---|---|---|
| **Ask the provider for each bet** | Always the current price | Its latency and failures become ours |
| Trust a signed price from the client | No call needed | A signature proves origin, not that the price is current |
| Short cache in each instance's memory | Far fewer calls | Accepts prices up to 500 ms old, which matters most after a goal |
| Redis cache | Shared by all instances | Another component in the critical path |

For a changed price we compared accepting only an exact match, accepting equal or better, and letting users set a tolerance.

## Choice
We ask the provider before opening the database transaction, with a 200 ms limit. If it does not answer, the bet is rejected.

The bet is accepted only if the current price **equals** the one the user clicked. Any change rejects it, even one that is better for the user, because the brief makes the provider the source of truth for prices. The user sees the new price and decides again.

**Note:** we recommend accepting a price that is better for the user, if Draftea agrees. It would mean fewer rejections.

The in-memory cache is designed but **off**. We decide on it, and on a lower time limit, only after measuring the provider's real latency and errors.

## What we give up
- When the provider is down, nobody can bet.
- More rejected bets when prices move quickly.
- The price can still change in the short time between the check and the commit.

## What would change our mind
- The provider cannot serve 12,000 calls/s, or its latency uses too much of the 400 ms.
- The provider offers a continuous price feed that we could keep locally.
