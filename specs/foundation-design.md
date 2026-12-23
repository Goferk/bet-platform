# Foundation design: tools, concepts and core decisions

Status: draft for review, 2026-12-23. First step of the design; schemas, event contracts, capacity, cost and code layout follow.

Every statement that is not in the brief is marked:
- **[A]** an assumption or decision made by the author of this submission
- **[P]** a proposal that still needs the author's approval

## 1. Intent

Hold user money and settle bets for a sports betting platform, so that money is never lost, created or paid twice, and every balance change can be explained to a regulator.

**Goals (from the brief)**
- Placement: 4,000/s sustained, 12,000/s for about 60 s after a goal, p99 under 400 ms, 99.95% available during live events.
- Settlement: 95% of a market's bets within 60 s of the result, all within 5 minutes, up to 500,000 open bets per market.
- Balance reads: about 20 per bet placed.
- Immutable records for 5 years. A second currency within 12 months. 6 engineers build and operate it.

**Non-goals:** registration and KYC, payment provider integration, odds calculation, frontend, internals of consuming teams.

**Principle [A]:** keep it simple until a measured need justifies an optimization. Sharding is the exception, because the write load is already a stated requirement.

## 2. Concepts

| Concept | Meaning |
|---|---|
| Market | Something users can bet on, resolved as a unit. One sporting event can have many markets. Has a close time and a hold length [A]. |
| Selection | One of the options in a market. |
| Odds | The price multiplier for a selection. |
| Bet | One user's stake on one selection. Stores the accepted odds and the promised payout. |
| Wallet | Current balances of a user. One wallet per user, one currency per wallet [A]. |
| Ledger | Append-only history of every balance movement. Source of truth. |
| Hold | Money credited by a result but not yet spendable, with its own release time and status [A]. |
| Settlement | Applying a market result to its bets: win, lose or void. |

## 3. Tools

| Tool | Used for | Why |
|---|---|---|
| Go | All services | Good fit for many concurrent, I/O-bound requests; matches the job application [A] |
| PostgreSQL | Wallets, ledger, bets, holds, markets, outbox | Bet, balance, ledger and event commit in one transaction |
| Kafka | Settlement jobs and events for other teams; never placement | Five consuming teams benefit from replay and per-user ordering |
| S3 | Ledger history past the hot window | Low-cost storage with Object Lock for immutability |

**Hosting [A].** Everything on AWS with managed PostgreSQL and Kafka, so 6 engineers operate less. This **must change** if Draftea already uses another cloud or its own servers; the design does not depend on AWS.

**Region [A].** One region for everything, including S3. AWS Mexico (`mx-central-1`), the closest region to users in Mexico. It has three availability zones, managed Kafka, and PostgreSQL 17, the version we use [A]. It is the first with `transaction_timeout`, which closing a market needs. Sizes, SLOs and cost are in [capacity.md](capacity.md). This holds only if the odds provider responds well from there, because every bet waits for it: measure it from Mexico and `us-east-1` before deploying, and move the whole system if `us-east-1` is clearly better.

**Left out**
- Redis: another component to pay for and operate. Reconsider if replicas miss a written read threshold.
- SQS/SNS: simpler to operate, but no replay for consuming teams.
- DynamoDB: removes shard operations, but the index for finding bets by market gets hot on a popular market.
- TigerBeetle: a specialist system to operate, and bets would still need another database.
- Vitess: reconsider if Draftea already runs it.

## 4. Approaches considered

1. **One codebase, separately deployable services, same sharded database. Chosen [A].** Bet and balance commit together. Cost: a shared schema, so module boundaries depend on discipline.
2. **Wallet and bet services with separate databases.** Stronger ownership, but every bet becomes a two-system reserve and confirm with recovery for partial failures.
3. **Placement through Kafka, in order per user.** Absorbs bursts, but users wait on a queue and p99 is at risk.

The parts are the API, settlement workers, hold releaser and outbox publisher. They can run as separate services or as one process; the choice depends on Draftea's current deployment setup [A].

## 5. Money model

**Amounts [A].** Integers in the currency's minor unit. Odds are scaled integers. A configuration file defines each currency's decimals, which never change once used. Payout is rounded once, at placement, and settlement uses the stored value. Payouts round down to the minor unit.

**Balances [A].** Wallet and ledger both use four fields:
- `available`: can be spent
- `in_play`: staked on open bets
- `held`: credited by a result, not spendable, not bettable
- `withdrawing`: requested out of the system

**Ledger rows [A].** Each row stores the change to each field, a movement type, and a counterpart: `none`, `bank` or `house`. The counterpart's amount is not stored: it is the negative of the sum of the four changes, and `none` requires that sum to be zero.

| Movement (stake 100, odds 2.5) | available | in_play | held | withdrawing | Counterpart |
|---|---|---|---|---|---|
| Deposit | +100 | | | | bank |
| Place bet | -100 | +100 | | | none |
| Win | | -100 | +250 | | house |
| Lose | | -100 | | | house |
| Void by result | | -100 | +100 | | none |
| Release of a win | +250 | | -250 | | none |
| Void, accepted after close | +100 | -100 | | | none |
| Manual void of an open bet | | -100 | +100 | | none |
| Withdrawal requested | -100 | | | +100 | none |
| Withdrawal paid | | | | -100 | bank |
| Withdrawal failed | +100 | | | -100 | none |

Corrections append one row with the difference; earlier rows never change:

| Correction | held | Counterpart |
|---|---|---|
| Win to lose | -250 | house |
| Lose to win | +250 | house |
| Win to void | -150 | house |
| Void to win | +150 | house |
| Lose to void | +100 | house |
| Void to lose | -100 | house |

**Rules**
- Wallet and ledger change in the same transaction, together with the outbox event.
- The database rejects any negative balance field. The only exception is `available`, down to the wallet's `debt_limit`, which is 0 unless an approved manual change raises it for a special debt [A]. Betting and withdrawing always need enough `available`, whatever the limit.
- The database rejects any `none` row that does not sum to zero, and any counterpart not allowed for its movement type.
- Each ledger row has a per-wallet sequence number, assigned while the wallet row is locked. This gives the audit order; UUIDs do not.
- No live house balance is kept, because every settlement would lock it. House totals are aggregated per currency.
- `house` totals reconcile against bets, and `bank` totals against the payment provider.

**Identifiers [A].** UUIDv7 for our own entities, for index locality. Provider references are stored as received.

## 6. Flows

### Placement
1. If the idempotency key was already used by this user, return the original bet. Reusing a key with a different request is an error. Rejections are not stored, so retrying a rejected request evaluates it again [A]. Accepted limit: if two copies of a request run at the same time and the price changes between them, one can be rejected and the other accepted. At most one bet is ever created.
2. Get the current price from the provider, outside any database transaction. Reject if it is unavailable.
3. Accept only if the current price equals the clicked price. Reject any change, even one that is better for the user, because the provider is the source of truth [A]. Accepting better prices is a recommended later change, if Draftea agrees.
4. In one transaction: lock the wallet, look for the idempotency key again and return the original bet if it now exists, check the market is open, subtract the stake only if `available` covers it, then insert bet, ledger row and outbox event.

Two simultaneous bets queue on the wallet row, and the second is rejected if the balance no longer covers it. The response includes the new balance.

If provider metrics require it, add a price cache in each instance's memory, with a 500 ms maximum age and simultaneous requests merged [A]. The cost is accepting prices up to 500 ms old.

### Market close
- A closed market cannot reopen. Its close time can only move to the past, and only until its hold starts releasing [A].
- On close: mark the market closed on every shard, wait for the placement transaction timeout. Without a result, then scan once for late bets. With a result, settlement handles them. Bets accepted after the close time are voided and refunded to `available` immediately [A]. PostgreSQL enforces the timeout.
- **Two kinds of void outside a result [A]:**
  - *Late void:* the market was already closed when the bet was accepted. The refund goes to `available` with no hold, so users are not penalized for bad timing. This includes bets placed after the provider's resolution time when a result closes an open market [A].
  - *Manual void:* an administrator moved the close time back or voided a bet by hand. The refund goes to `held`, any settlement already applied is reversed, and who and why are recorded. It is only possible before the market's release starts.
- A result for a market that is still open closes it first [A]. If that market has no hold length, a configured default hold applies, so there is time to move the close time back and void bets placed once the outcome was already known [A].
- In that case the close time is the provider's resolution time when it sends one, otherwise the time we received the result [A].

### Settlement
1. Store every received result, including ignored ones. The provider sends an explicit version, and a correction always has a higher one [A]. The resolution time is never used to order results, because a correction can repeat it.
2. Older than the current one: ignore. Same version and content: duplicate, ignore. Same version with different content: stop and alert.
3. Once the close wait has finished on a shard, publish that shard's jobs: one job per market and bucket, only for buckets that contain bets on that market. These jobs skip bets accepted after the close time. A second set of jobs, queued behind them, refunds the late bets [A].
4. Workers settle bets in small chunks, one transaction per chunk, locking wallets in a fixed order. Each bet records the result version applied, so a repeated job does nothing twice.

Placement has priority over settlement [A]. Settlement workers have a limit per shard, so settlement queues instead of slowing placement. The limit is in bets per second, not only in workers, because a worker's speed depends on the hardware. It is 10,000 bets/s across all shards, which settles 95% of 500,000 bets in about 48 s and leaves 12 s for the close wait [A]. That is the base: each worker goes faster when its shard has few new bets and healthy latency, and returns to the base at once when either gets worse or the metrics are missing [A]. It cannot be much lower: the brief requires 95% of a market within 60 s and all of it within 5 minutes, counted from the result and including the close wait. Alert when the queue threatens those targets.

If a worker dies, its uncommitted chunk rolls back and the redelivered job continues with the bets still pending.

### Hold and corrections
- Each market defines a hold length, 12 hours by default until product decides [A]. It is only the fallback used to set the release time when a hold is created; the release job reads the hold's own release time. Zero means credits go straight to `available` and no corrections are accepted, except when the result closed an open market (see Market close).
- After the first result, only an administrator can change the hold length, never an automated process, and only before release starts [A]. Who, when, why, and the old and new values are recorded.
- That change updates the market value for new holds and, in paced chunks, the release time of its existing holds. Releases for the market pause until it finishes [A].
- By default the hold runs from the first result; corrections do not extend it.
- When the first hold **created by a result** is due, the whole market stops accepting corrections, even if some holds have a later release time [A]. If a result created no holds, the cutoff is the first result plus the market's hold length [A].
- Holds from manual voids never stop corrections [A]. They can exist before the market has any result, so counting them could block corrections too early. They run from the time of the void, using the market's hold length or the configured default [A].
- A correction is accepted only if we receive it before release starts. Correction and release both lock the market's official state, so exactly one wins [A].
- A late correction is recorded and raises an alert, but moves no money automatically [A]. The mistake is not the user's, so users who were paid keep the money [A]. A user wrongly marked as a loser can be credited with an approved adjustment.
- The release job moves `held` to `available` in paced chunks, only for bets settled with the market's final result version.

### Deposits and withdrawals
- A deposit is unique by provider reference, stored outside the archived ledger so late duplicates are still caught [A]. Same reference with a different amount raises an alert.
- A withdrawal moves money to `withdrawing`, then out on confirmation, or back only on a final rejection by the provider. Withdrawal requests also carry an idempotency key [A].
- Withdrawal states are `requested`, `sent`, `paid` and `failed`. `sent` is committed before the call. Timeouts and temporary errors stay in `sent` and are retried with the same ID [A]. We assume a payout service already exists [A]. This needs one that recognizes a repeated ID, or lets us ask for the status.
- The provider's reference is stored and unique. A confirmation that contradicts a finished withdrawal raises an alert and moves no money [A].

## 7. Data placement

- **Shards [A]:** hash the user ID into a fixed number of buckets (1,024, reasoning below) and map buckets to a few physical shards. All of a user's rows live on one shard. More shards add write capacity and shrink the blast radius; they do not raise overall availability.
- **Market database [A]:** markets, results and official market state live in their own PostgreSQL database, independent from the bet shards, with its own synchronous standby. Status and close time are copied to every bet shard, because placement must check them in the same transaction as the bet.
- **Isolation:** if one bet shard is down, only its users' settlements wait. If the market database is down, placement continues, but closes, new results and releases pause.
- **Why 1,024 buckets [A]:** the count is hard to change later, so it must suit future shard counts. Buckets move in groups of 16, so 1,024 gives 64 groups and up to 64 shards, while 256 would stop at 16. Shards must divide 64 to stay even, so growth is by doubling: 4, 8, 16, 32, 64. Each bucket holds about 2,900 users and 600 MB of hot ledger, small enough to move. Jobs are only created for buckets with bets, so a market never has more jobs than bets.
- **Failover [A]:** a synchronous standby per shard, so a committed transaction survives.
- **Balance reads [A]:** PostgreSQL replicas. They may lag slightly and never approve a bet.
- **Other auditable records [A]:** closed bets with their holds, manual voids, manual wallet changes, deposits, withdrawals, results and administrator actions are also archived to S3 for 5 years, after the same configurable window. A bet is archived together with its holds, which are deleted first. Deposits and withdrawals also stay in PostgreSQL, to recognize duplicates.
- **Daily copy [A]:** new and changed auditable records are copied to S3 every day with a 5-month Object Lock, slightly longer than the time to the final archive. After the lock ends, a copy is deleted only if the final archive that contains it was verified. If that archive is late, the lock is extended. At most one day of history exists only in PostgreSQL. Bets still open, held or open to correction always stay in PostgreSQL.
- **Archive [A]:** monthly ledger partitions. Keep 3 months hot (configurable), verify the S3 copy, then drop the partition. A per-wallet checkpoint stores the balances and last sequence number, and can be recomputed from S3.
- **Proof of balance:** checkpoint plus later ledger rows must equal the wallet.

## 8. Numbers behind the decisions

| Figure | Calculation |
|---|---|
| 7,900 bets settled/s | 95% of 500,000 in 60 s, before subtracting the close wait |
| 2.3 KB of database log per bet, about 28 MB/s at 12,000 bets/s | Measured, see below |
| About 260 GB/month of bets | Measured 495 bytes per row with indexes x 200 bets/s all day x 30 days |
| About 135 GB for 7 days of outbox | Measured 556 bytes per row x 2 events per bet, same rate |
| About 490 bets per job | 500,000 / 1,024 buckets |
| 80,000 reads/s at peak, 240,000 in a burst | 20 x 4,000 and 20 x 12,000 |
| At least 1 billion ledger rows/month | 200 bets/s all day x 2 rows x 30 days |
| About 200 GB/month with the primary key index | Measured on PostgreSQL 16 with 1 million rows: 134 bytes per row plus 64 for the index |

**Local measurement, 2026-12-23.** PostgreSQL 16 in a container limited to 1.5 GB of memory, on an 8-thread laptop, with no standby and no network. It shows behaviour, not production capacity.
- Placement alone, 32 connections: 10,500 bets/s, 3 ms on average.
- Settling a 500,000-bet market in chunks of 100 with placement running: the database was killed after about 200,000 bets. After restarting and running every job again, twice, every bet was settled exactly once and all 300,000 wallets matched their ledger.

**Settlement against placement, same machine.** Placement arrived at a fixed 3,000 bets/s and settlement was paced to 2,500/s, the load of one shard out of four during a burst. Three rounds each; ranges show the rounds.

| Bets per transaction | Settled/s | Database cores used | Placement p50 | Placement p99 |
|---|---|---|---|---|
| No settlement | 0 | 2.7-2.8 | 2-5 ms | 5-334 ms |
| 1 | 1,350-2,070 (target missed) | 4.1-4.7 | 3-6 ms | 252-369 ms |
| 10 | 2,460-2,570 | 2.9-3.5 | 5-6 ms | 345-369 ms |
| 100 | 2,090-2,590 | 3.2-3.3 | 2-9 ms | 313-393 ms |
| 500 | 2,160-2,780 | 3.1-3.2 | 9-91 ms | 445-486 ms |

- Settlement alone used 1,080 us of CPU per bet with 1 bet per transaction, 246 with 10 and 127 with 100.
- With 16 workers, no pacing and 100 bets per transaction (one run), placement p50 rose to 1.7 s.
- p99 is not reliable here: it reached 334 ms once with no settlement at all. The cause was not identified. It must be measured on production-like hardware.
- All 300,000 wallets matched their ledger afterwards, with no deadlocks.

**Decision [A]:** 100 bets per transaction, paced.

Shard count, final chunk size and replica count are unknown until benchmarked. The benchmark must run a placement burst and a large settlement **at the same time**, because a goal can trigger both.

## 9. Main risks

1. **Database write capacity** when a placement burst and settlement overlap. Unlimited settlement can starve placement.
2. **Odds provider dependency.** It must serve up to 12,000 calls/s, and its downtime rejects bets, which limits our 99.95%.
3. **Hold length.** Too short lets wrong payouts through; too long delays winnings.

## 10. Questions for Draftea

1. Does the results provider send a version, and how late can a correction arrive?
2. What load, latency and availability does the odds provider guarantee? Does its downtime count against our 99.95%?
3. Does "credited" within the settlement target allow the money to be held?
4. What is the longest a market can stay open, and how many months of ledger must be quickly accessible?
5. Can markets pause and resume during a match? That would need a state separate from closed.
6. What should happen to corrections that arrive after release?
7. What is the current deployment setup, and is Vitess already in use?
8. Can several large markets resolve at the same moment? The brief sizes only one.
9. Where is the odds provider located?
10. Does the second country require its data to stay there?

## 11. Not building now

- **Betting with held money.** Safest option first. A later analysis should compare correction losses with extra betting revenue; it would also require a policy for corrections on money already spent.
- **Currency exchange,** and multiple wallets per user.
- **Bets combining several selections.** The brief describes a stake on a selection.
