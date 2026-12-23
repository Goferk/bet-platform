# Operations

Numbers marked * are not measured and must be tested on AWS. The full calculation is in [capacity](../specs/capacity.md).

## 1. Capacity

| Load | Rate |
|---|---|
| New bets | 4,000/s at peak, 12,000/s for 60 s |
| Settlement | 10,000 bets/s, our own base limit. Higher when few bets arrive |
| Balance reads | 80,000/s at peak, 240,000/s in a burst |
| Events | 22,000/s, about 13 MB/s |

| Part | Size | Reasoning |
|---|---|---|
| Bet shards | 4, each with 8 vCPUs, a standby and 2 replicas | 3,000 new and 2,500 settled bets/s per shard used about 3.3 cores on a laptop, or 40%* |
| Balance reads | 30,000/s per replica* | 240,000 over 8 replicas. The least certain number |
| Kafka | 3 brokers, 64 partitions | Each partition settles 156 bets/s at the base limit, so workers share it without coordination |
| Services | 116 vCPUs* | 5,000 requests/s per vCPU at 50% use, plus workers |
| Storage | About 4 TB in PostgreSQL | 3 months of bets, holds and ledger, 7 days of outbox, 5 years of deposits and withdrawals* |

**Time budget for a bet:** 20 ms to receive it, 200 ms for the odds provider, 130 ms for the database and 50 ms of margin.

**Time budget for settlement:** 2 s to close, 3 s to create jobs, 48 s for 95% of the bets and 7 s of margin.

**Laptop results.** With new bets at 3,000/s and settlement at 2,500/s, the typical wait was 2 to 9 ms. The slowest 1% waited 313 to 393 ms, but one run without settlement also reached 334 ms, for a reason we did not find. That is above our 130 ms database budget, and with a slow odds answer it would miss 400 ms. In one of three rounds settlement ran at 2,090/s, which means about 62 s for the largest market. **Neither target is proven**, and the AWS benchmark must pass before any user moves.

## 2. SLOs

| SLO | Target | Measured |
|---|---|---|
| Betting available during live events | 99.95% | Valid requests without a system error. Low balance and changed prices are not errors. Odds provider failures are also shown separately |
| Bet latency | p99 under 400 ms | At the API, per shard |
| Settlement | 95% in 60 s, all in 5 min | From receiving the result to the last commit. Late-bet refunds count in the 5 minutes |
| Money | 0 mismatches | Ledger against wallet, continuously |

**99.95% is a small budget.** With 30 live hours a month, it allows 54 seconds without service. AWS says a failover typically takes 60 to 120 seconds, so one large database would miss the target with a single failure. With four shards, a failure affects a quarter of users and uses 15 to 30 seconds of the budget.

**Someone is paged for:** any money mismatch, the availability budget running out too fast, a settlement that will miss 60 s, events or jobs waiting over 1 minute, holds not released on time, and conflicting results.

## 3. When something fails

| Failure | Effect | Recovery |
|---|---|---|
| A bet shard | A quarter of users cannot bet for 60 to 120 s | Automatic failover. Retries are safe |
| Market database | Betting continues. Results and releases wait | Automatic failover |
| Kafka | Betting continues. Settlement stops and misses its target | Jobs and events resume |
| Odds provider | Bets are rejected | Pause calls, then test with a few |
| Payment provider | Withdrawals wait as `sent` | Retry with the same ID. Never refunded on a timeout |
| Results provider is silent | Stakes stay in play | Alert on markets closed too long |
| A read replica | The other one is enough at peak (20,000/s), but not in a burst (60,000/s), when some balance reads fail | Accepted. Redis is the next step if it happens often. Reads never move to the primary |
| Too much load | Bet history is dropped first, then balance reads. Bets above capacity are rejected early | Returns to normal on its own |
| Wrong result | Winnings are still held | Correction, or administrator action |
| Wallet and ledger differ | Bets and withdrawals are blocked for that user. Risk is informed | An engineer first proves which one is wrong, then a second person approves the fix |
| The AWS region | Everything stops | Accepted risk |

In every case except the last, committed money stays safe.

## 4. Rollout

This is about which users move to the new system. How code is deployed depends on Draftea.

| Phase | Users | Before continuing |
|---|---|---|
| 0 | None | AWS benchmark meets the targets, and a failover is tested |
| 1 | Employees | A correction, a void and a withdrawal completed |
| 2 | 1% | Two weeks, one large live event, 0 mismatches |
| 3 | 10%, compared with the other 90% | No unexplained difference in existing metrics |
| 4 | 50%, then 100% | One week within SLOs |

Phase 3 applies if a previous system exists. It finds silent problems, but held winnings may change behaviour by design, and rare money errors need the ledger checks instead.

To go back, stop new bets for those users, wait for open bets to finish, and transfer their balances. There are no deployments or maintenance during large live events.

**Second currency:** add its decimals to the configuration and open wallets in it. No tables change.

## 5. Monthly cost

AWS Mexico, on-demand prices from 23 December 2026, in USD, assuming 30 peak hours a month.

| Item | Cost |
|---|---|
| Bet shards, compute and storage | 13,660 |
| Market database | 280 |
| Services* | 3,510 |
| Kafka | 500 |
| Load balancer and internet traffic | 1,070 |
| S3 with 5 years of history | 280 |
| Monitoring, backups, internal traffic (15% guess)* | 2,900 |
| **Total** | **about 22,200** |

| Change | Total |
|---|---|
| Reserve the shards for one year | 17,700 |
| 120 peak hours instead of 30 | 26,900 |
| Use `us-east-1` | 21,200 |

Databases are about 60% of the cost, because they are always sized for the 60-second burst.

## 6. At 10 times the peak

| Order | What breaks | Response |
|---|---|---|
| 1 | The odds provider, at 120,000 calls/s | Turn on the 500 ms price cache |
| 2 | Writes on the shards | 64 shards, so that buckets divide evenly. They move without splitting users |
| 3 | Balance reads, at 2.4 million/s | Add Redis, filled from `wallet-events` |
| 4 | Settling a market 10 times larger in 60 s | Raise the limit as shards are added |
