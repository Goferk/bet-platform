# 1. PostgreSQL sharded by user

## Context
Accepting a bet must change a balance and record the bet together. The brief asks for 12,000 bets/s in a burst, and a goal can also resolve a market with 500,000 bets. Six engineers operate the system.

## Options considered
| Option | For | Against |
|---|---|---|
| **PostgreSQL, sharded by user** | Transactions across bet, balance and ledger. Well known. SQL for audits | We manage the shards |
| One large PostgreSQL | Simplest | One failover affects every user and can use the whole monthly availability budget |
| DynamoDB | No shards to manage | Finding bets by market needs an index that overloads on a popular market. Audit queries are harder |
| Vitess (MySQL) | Simplifies resharding | New and complex for a team without experience in it |
| TigerBeetle | Built for ledgers | Bets would still need a second database |

## Choice
PostgreSQL 17 with four shards from day one. Users are hashed into 1,024 fixed buckets, and buckets are mapped to shards. All of a user's rows live on one shard, so no money operation crosses shards.

1,024 is hard to change later, so it was chosen for growth. Buckets move in groups of 16, so there are 64 groups and at most 64 shards. With 256 buckets the maximum would be 16. Load is even only when the shards divide 64, so we grow by doubling: 4, 8, 16, 32, 64. At 40 shards, some would hold twice as many buckets as others.

This is our one exception to "optimize only when needed": the load is already a requirement, and splitting a live money database later is risky.

## What we give up
- Queries across all users need every shard, or the event stream.
- Total failure time does not improve. Each failure only becomes smaller.
- The team operates four databases plus the market database.

## What would change our mind
- Draftea already runs Vitess.
- The AWS benchmark shows that four shards are too few or clearly too many.
