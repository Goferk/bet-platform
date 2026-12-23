# Failure cases and rollout

Status: draft for review, 2026-12-23. **[A]** decided by the author, **[P]** proposal awaiting approval.

## 1. What happens when something fails

| Failure | What users see | Money | Recovery |
|---|---|---|---|
| Primary of a bet shard | A quarter of users cannot bet for 60-120 s | Safe: committed data is on the standby | Automatic failover. Retried bets are recognized by their idempotency key |
| Market database | Betting continues. Scheduled closes still happen, because shards know the close time | Safe. Early closes, new results and releases wait | Automatic failover, then pending work resumes |
| Kafka | Betting continues. Results are not settled | Safe. Events wait in the outbox | Settlement and events resume. The settlement SLO is missed |
| Odds provider | Bets are rejected | Safe | Stop calling it for a short time, then test with a few requests |
| Payment provider | Withdrawals take longer | Safe: they stay `sent`, and are never refunded on a timeout | Retry with the same ID |
| Results provider silent | Stakes stay `in_play` | Safe | Alert on markets closed for too long without a result |
| Settlement worker dies | Nothing, or a short delay | Safe: the chunk rolls back | The job is delivered again |
| One bet always fails to settle | That user waits | Safe | See section 2 |
| Read replica | Balance reads use the other replica. During a burst it receives twice its planned load, so some reads fail [A] | Safe | If both fail, balance reads fail. They never go to the primary, to protect betting [A] |
| More than 12,000 bets/s | Some bets are rejected immediately | Safe | Reject early instead of queueing until everything is slow [A] |
| Wrong result from the provider | Winnings are held | Safe until release | A correction or an administrator acts during the hold |
| Whole AWS region | Full outage | Unavailable until the region returns | Accepted risk: everything runs in one region [A] |

## 2. Rules for the difficult cases

**One bad bet must not block a market [A].** If a chunk fails 3 times, its bets are settled one by one. The one that fails goes to a dead-letter topic, `settlement-failed`, with an alert, and the others continue.
- The message holds the bet, market, result version and error. The bet itself stays open in PostgreSQL, so losing the message loses nothing: the check for open bets on settled markets finds it again.
- Only errors specific to a bet go there. If the database is down, the job waits and retries; otherwise one failover would send thousands of healthy bets to the dead-letter topic.
- After the fix, the bet is sent again. The worker applies the market's current result, so an old message cannot apply an outdated one.
- The topic should normally be empty, so it can keep messages for 14 days [A]. The market cannot be finalized while any of its bets is there.

**A wallet that does not match its ledger [A].** Block new bets and withdrawals for that wallet only, and page the on-call engineer. Settlement continues, so the user is still credited. Never repair it automatically. This is the worst case for a wallet, so the order is:
1. **Prove the ledger first.** The engineer checks it against the last checkpoint and S3, and against the user's bets, holds, deposits and withdrawals.
2. **A second person approves** the evidence and the planned fix.
3. **If the ledger is right,** rebuild the wallet from it. No ledger row is added, because no money moved.
4. **If the ledger is wrong,** add an `adjustment` row that changes ledger and wallet together, then rebuild the wallet from the ledger. Old rows are never edited.
   If the money is already spent, the same approval can raise the wallet's `debt_limit` so that `available` goes negative. This is for special cases only.
5. **Record it** in `manual_wallet_changes`, with the reason, both people, and the balances before and after.
6. **Check again,** and only then unblock the wallet.

An event on `wallet-alerts` lets the risk team start a fraud analysis [A]. The analysis itself belongs to that team, and the cause may also be our own bug.

**Administrator actions [A].** Moving a close time, changing a hold length and voiding bets by hand all affect many users' money. A second person must review and approve them, and both are recorded.

**Under pressure, less important reads are dropped first [A].** Bet history goes first, then balance reads. Placement, deposits and withdrawals are never dropped to protect a read.

**Redis as a second layer for balances: a possibility, not part of the design [A].** The benchmark decides.
- *How it would work:* a small consumer copies `balance_after` from `wallet-events` into Redis, and only overwrites with a higher sequence number. It never approves a bet.
- *Cost:* about $600 a month for 6 small nodes (Valkey, compatible with Redis, `cache.m7g.large`), against about $3,800 for the second read replica of every shard.
- *For:* it covers losing both replicas of a shard, and might replace the second replica.
- *Against:* losing both replicas is unlikely and does not stop betting. If Redis replaced a replica, a Redis failure would send 60,000 reads/s to the remaining one.
- *Add it if* a replica cannot serve 30,000 reads/s while applying writes.

## 3. Continuous checks

| Check | Frequency |
|---|---|
| Ledger equals wallet, and sequence numbers have no gaps or repeats | Continuously, for wallets that changed |
| Unreleased holds equal the `held` balance; open bets equal `in_play` | Hourly |
| `house` total equals the result of settled bets, per currency | Daily |
| `bank` total equals the payment provider's statement | Daily, if the provider supplies one |
| Bets still open on settled markets | After each settlement |

## 4. Alerts that page someone

- Any money mismatch.
- Placement availability or latency consuming the monthly budget too fast.
- A settlement forecast to miss 60 s.
- Outbox or job queue older than 1 minute.
- Holds overdue for release, because users' money is locked.
- Same result version received with different content.

## 5. Rollout

This is about which **users** start using the new system, not about deploying code versions, which depends on Draftea's deployment setup [A]. Users are enabled by bucket, the same unit used for sharding [A].

| Phase | Who | Before moving on |
|---|---|---|
| 0. Benchmark on AWS | Nobody | p99 under 400 ms with a burst and a settlement together; failover tested |
| 1. Internal | Employees, small amounts | Every flow completed, including a correction, a void and a withdrawal |
| 2. First users | 10 buckets, about 1% | Two weeks, at least one large live event, 0 mismatches |
| 3. Experiment | 10% on the new system, 90% on the previous one | No unexplained difference in the metrics below |
| 4. Growth | 50% | One week, SLOs met |
| 5. Everyone | 100% | |

**The 10/90 experiment [A].** It applies only if a previous system with similar features exists. Users should notice no change, so any difference in the metrics Draftea already tracks points to a silent problem.
- **Fair groups:** buckets come from a hash of the user ID, so the 10% is effectively random. First confirm that both groups already behaved the same on the previous system.
- **Planned differences:** if the previous system pays winnings immediately, our hold will change behaviour. Expect it and measure it separately.
- **What it cannot show:** rare money errors. The continuous ledger checks cover those.
- **Both systems at once:** every market result must reach both, and each user's wallet lives in only one.

- **Going back:** new code can always be reverted, because database changes stay compatible with the previous version. Moving users back is harder: stop their new bets, wait for open bets to finish, then transfer balances.
- **No deployments or maintenance during large live events.**
- **Practice** a failover, a Kafka outage and a wrong result before phase 2 and before each major tournament.

## 6. Second currency

No table changes. Add the currency's decimals to the configuration file, open wallets in that currency, and report its house total separately. Still open: whether that country requires its data to stay there.

## 7. New questions for Draftea

1. Is there an existing wallet system with balances and open bets to migrate? The plan covers how users move, not how their balances and open bets are copied.
2. Does the payment provider supply a statement we can reconcile against?
3. Who may perform administrator actions today?
