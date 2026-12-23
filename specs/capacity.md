# Capacity, SLOs and cost

Status: draft for review, 2026-12-23. **[A]** decided by the author, **[P]** proposal awaiting approval. "Unmeasured" marks numbers that need a benchmark on AWS.

## 1. Load

| Load | Rate | Source |
|---|---|---|
| Placement | 200/s quiet, 4,000/s peak, 12,000/s for 60 s | Brief |
| Settlement | 10,000 bets/s across all shards as a base, higher when placement is quiet | [A] |
| Balance reads | 4,000/s, 80,000/s, 240,000/s | Brief, 20 per bet |
| Events | 22,000/s, about 13 MB/s | Placement burst plus settlement, 600 bytes each |

**Hours at peak per month: 30 [A].** The brief does not say. It affects storage and traffic, not the number of servers. It gives about 940 million bets a month.

## 2. PostgreSQL

**Four shards on RDS [A]**, each with 8 vCPUs and 64 GB (`db.r8g.2xlarge`), one synchronous standby and two read replicas.

- **Writes.** Per shard in the worst case: 3,000 bets/s placed and 2,500/s settled. The local test used 3.2 to 3.3 cores for that load, about 40% of 8 vCPUs. A laptop core is not an AWS vCPU, and the test placed each bet with a single statement, so this needs confirming.
- **Reads.** 240,000/s over 8 replicas is 30,000/s each. Unmeasured, and the least certain number here.
- **Why not one large database.** The load might fit, but one failure would affect every user (see section 5).
- **Hot storage.** About 4 TB with 10% extra:

| Data | Size | Basis |
|---|---|---|
| Bets, 3 months | 1.4 TB | 495 bytes each, measured |
| Ledger, 3 months | 1.4 TB | 198 bytes per row. Two rows per bet, one more per released hold, and deposits and withdrawals |
| Holds, 3 months | 0.3 TB | 192 bytes each, measured. Half of the bets create one [A] |
| Outbox, 7 days | 0.3 TB | 556 bytes per ledger row |
| Deposits and withdrawals, 5 years | 0.3 TB | 253 and 391 bytes each, measured. 10 and 5 million a month [A] |

Results, administrator actions and manual changes are too small to matter. The two [A] rates are not in the brief. We accept them for now and will review them with real data.

The market database is small: 2 vCPUs with a standby.

**Readable standbys were rejected.** AWS documentation lists them as supported in Mexico, but its price list has no instance for that setup there (checked 2026-12-23).

**Aurora PostgreSQL is the closest alternative.** With one writer and two readers per shard it costs about 4% more for compute and storage, and either reader can take over. RDS is preferred because it is standard PostgreSQL and easier to move if Draftea uses another cloud. Reconsider if failover time or replica lag becomes a problem.

## 3. Kafka

Three brokers (`kafka.m7g.large`), three copies of each message, 48 hours of retention.

**64 partitions [A].** Internal jobs and `wallet-events` choose the partition by bucket, 16 buckets each, and those 16 always live on the same shard. This gives:
- **A speed limit without coordination:** each partition settles 156 bets/s, which adds up to the base of 10,000/s. A partition's bets are all on one shard, so its worker can raise or lower its own speed by looking only at that shard.
- **Predictable timing:** a 500,000-bet market puts about 7,800 bets on each partition.
- **One rule:** buckets move between shards in groups of 16.

**64 or 32 partitions**

| | 64 | 32 |
|---|---|---|
| Buckets per partition | 16 | 32 |
| Speed limit per partition | 156 bets/s | 312 bets/s |
| Time for 500,000 bets | 50 s | 50 s |
| Bets delayed by one stuck partition | 1.6% | 3.1% |
| Most consumers that can work in parallel, per team | 64 | 32 |
| Maximum shards | 64 | 32 |
| Broker cost | Same | Same |

32 is enough for today's load and slightly simpler to operate. It falls short at 10 times the peak, which needs at least 40 shards and therefore 64 to stay even, and changing the count of `wallet-events` later breaks per-user order unless we move to a new topic. So `wallet-events` and the internal jobs use 64. `market-events` also uses 64: its traffic would need far fewer, but one number for every topic is simpler and costs nothing extra.

## 4. Time budgets

**Placement, 400 ms [A]**

| Step | Limit |
|---|---|
| Receive and validate | 20 ms |
| Odds provider | 200 ms, then reject |
| Database transaction, including waiting for a connection | 130 ms |
| Margin | 50 ms |

The odds provider takes half of the budget, so its real latency decides whether the target is possible.

**Settlement of the largest market, 60 s for 95% [A]**

| Step | Time |
|---|---|
| Wait for placements in progress (1 s transaction timeout plus margin) | 2 s |
| Job creation. Late bets are refunded by jobs queued after the valid ones | 3 s |
| Settle 475,000 bets at 10,000/s | 48 s |
| Margin | 7 s |

If a second large market resolves during a burst of bets, both share the base limit and the target is missed. At the base limit, 5 minutes covers about 3 million bets, or 12 minutes of peak placement. After a final whistle placement is quieter, so the limit rises [A].

## 5. SLOs

| SLO | Target | How it is measured |
|---|---|---|
| Placement availability during live events | 99.95% (brief) | Valid requests answered without a system error. Insufficient balance and changed price are not errors. Odds provider failures are counted separately and in the total |
| Placement latency | p99 under 400 ms (brief) | At the service, per shard |
| Settlement | 95% in 60 s, 100% in 5 min (brief) | From receiving the result to the last commit, per market |
| Money integrity | 0 mismatches | Continuous comparison of ledger and wallets. Any mismatch pages the on-call engineer |

**The availability budget is very small.** With 30 live hours a month, 99.95% allows 54 seconds of full outage. AWS states that a failover typically takes 60 to 120 seconds:

| | One failover costs | Fits in 54 s? |
|---|---|---|
| One database | 60-120 s | No |
| One of four shards | 15-30 s of equivalent outage | Yes, one a month |

More shards do not reduce total failure time, because there are more machines to fail. They make each failure small enough to fit the budget. Planned maintenance must happen outside live events.

## 6. Monthly cost, AWS Mexico

On-demand prices from AWS price lists, 2026-12-23, in USD.

| Item | Cost |
|---|---|
| Shard compute (4 x primary, standby, 2 replicas) | 11,730 |
| Shard storage | 1,930 |
| Market database | 280 |
| Services, 116 vCPUs on Fargate, always on (unmeasured) | 3,510 |
| Kafka | 500 |
| Load balancer | 180 |
| Internet traffic (0.5 KB per response) | 890 |
| S3 with 5 years stored, plus daily copies | 280 |
| Monitoring, backups, traffic between zones (15% guess) | 2,900 |
| **Total** | **about 22,200** |

| Variation | Total |
|---|---|
| Database compute reserved for 1 year (shards only) | 17,700 |
| One read replica per shard | 18,300 |
| 120 peak hours a month | 26,900 |
| Same system in `us-east-1` | 21,200 |

**If peak hours were 120 instead of 30,** the bill would rise by about $4,700 a month (21%): $2,300 in database storage, $1,100 in internet traffic, $600 in S3 and load balancer, and the rest in the 15% margin. The servers stay the same, because the burst sets their size, not the hours.

`us-east-1` is only about 5% cheaper, so latency should decide the region. The database is about 60% of the cost, and the 60-second burst sets its size: it cannot be added in time after a goal.

## 7. At 10 times the peak

| Order | What breaks | Response |
|---|---|---|
| 1 | Odds provider, at 120,000 calls/s | Turn on the 500 ms price cache |
| 2 | Shard writes | 64 shards with one group of 16 buckets each, about 1,900 bets/s per shard. 40 would match today's 3,000/s on average, but 24 of them would hold two groups and 16 only one. 64 is also the maximum |
| 3 | Balance reads, at 2.4 million/s | Redis becomes worth its cost |
| 4 | Settlement in 60 s for a market 10 times larger | Raise the limit as shards are added |

## 8. To benchmark on AWS

1. Placement burst and settlement together on one shard, measuring p99. Placement must use one statement per module, not the single statement of the local test.
2. Reads per replica while it applies those writes.
3. The maximum settlement speed with few new bets, and how fast it returns to the base when a burst starts.
4. Failover time under load.
5. Requests per service vCPU (5,000/s assumed, at 50% use, plus 16 vCPUs for workers).
6. Odds provider latency from Mexico and `us-east-1`.
