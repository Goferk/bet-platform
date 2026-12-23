# Data and events

## 1. Stores

| Store | Holds | Why |
|---|---|---|
| PostgreSQL 17, 4 bet shards | Wallets, ledger, bets, holds, deposits, withdrawals, outbox | Everything about a user changes in one transaction |
| PostgreSQL 17, market database | Markets, selections, results, administrator changes | One official state per market, independent from the bet shards |
| Kafka | Settlement jobs, events for other teams | Order per user, and teams read at their own pace |
| S3 with Object Lock | Every auditable record older than 3 months | Low cost, and records cannot be changed for 5 years |

Redis is not included. Read replicas serve balances, and we would add it only if a benchmark shows they cannot.

## 2. Keys

- **Sharding.** A hash of the user ID gives one of 1,024 buckets. Each bucket belongs to a shard and moves together with 15 others.
- **Identifiers.** UUIDv7 for our own records. New rows are stored close together in the index, unlike with random UUIDs. Provider references are kept as received.
- **Order.** UUIDs do not give a strict order. Each wallet has its own sequence number, assigned while the wallet is locked.

## 3. Main tables

Full definitions: [bet shard](../specs/schema/bet_shard.sql) and [market database](../specs/schema/market.sql).

| Table | Key points |
|---|---|
| `wallets` | One per user. Four balances, currency, last sequence number, blocked or not |
| `ledger_entries` | Append-only, monthly partitions. Change to each balance, movement type, counterpart, reference, result version |
| `bets` | Stake, accepted odds, promised payout, status, last result version applied. Unique user and idempotency key |
| `holds` | Amount, reason, release time, status. One active hold per bet |
| `deposits` | Unique provider and reference |
| `withdrawals` | Status, including `sent` for unknown outcomes. Unique idempotency key per wallet, and unique provider reference |
| `outbox` | Events waiting to be published, in daily partitions |
| `manual_voids`, `manual_wallet_changes` | Who did it, who approved it, and why |
| `ledger_checkpoints` | Balances at the end of each archived month |
| `market_state` | Copy of each market's status, close time and current result |
| `markets`, `market_results` | Official state, and every result received, including ignored ones |

### Money

Amounts are integers in the currency's smallest unit. Odds are scaled integers. The payout is rounded down once, when the bet is placed, and settlement uses that stored value.

Each ledger row records the change to four balances and a counterpart. The counterpart's amount is the opposite of the row's sum, and `none` requires a sum of zero.

| Movement (stake 100 at 2.5) | available | in_play | held | withdrawing | Counterpart |
|---|---|---|---|---|---|
| Deposit | +100 | | | | bank |
| Place bet | -100 | +100 | | | none |
| Win | | -100 | +250 | | house |
| Lose | | -100 | | | house |
| Void, refund held | | -100 | +100 | | none |
| Release | +250 | | -250 | | none |
| Correction, win to lose | | | -250 | | house |
| Correction, lose to win | | | +250 | | house |
| Withdrawal requested | -100 | | | +100 | none |
| Withdrawal paid | | | | -100 | bank |

An approved `adjustment` can change any balance, for the rare cases in section 5. The database rejects a row that breaks these rules.

**No balance can be negative,** with one exception: `available`, for an approved special debt. Each wallet has a `debt_limit`, normally 0, that only an approved manual change can raise. A user in debt cannot bet or withdraw. Deposits and released winnings repay it.

 A correction adds a row and never changes an old one.

## 4. Access patterns

| Operation | How it finds the data | Where |
|---|---|---|
| Place a bet | Wallet by ID, market by ID | Primary, one shard |
| Recognize a retry | User and idempotency key | Primary, one shard |
| Read a balance | Wallet by user | Replica |
| Bet history | User, newest first | Replica |
| Settle, correct, or scan after close | Market and bucket | Primary, all shards |
| Release holds | Release time, only active holds | Primary, all shards |
| Audit one user | Wallet and sequence number | Shard, then S3 |

## 5. Consistency

| Data | Guarantee |
|---|---|
| Balance, ledger, bet, hold and event of one user | Always change together |
| Balance check when placing a bet | Always the latest value, with the wallet locked |
| Balance reads | Can be slightly old. The placement response includes the new balance |
| Market status on each shard | Copied, so it can be slightly old. Bets accepted late are refunded, never settled |
| Settlement of one market | Bet by bet, not all at once |
| Events | Arrive after the change, at least once |

### Proving a balance

The ledger is the source of truth. To prove a wallet, take its last checkpoint, add every later ledger row, and compare. The four balances must match and the sequence numbers must have no gaps. The checkpoint can be recalculated from S3, so it is never trusted without evidence.

To rebuild a wallet, do the same and keep the result. An engineer must first prove that the ledger is right, and a second person approves. If the ledger itself is wrong, an `adjustment` row fixes ledger and wallet together. The steps are in [failures](../specs/failures-and-rollout.md).

### Archive

Each month, the oldest partition is copied to S3, verified and then removed. Everything a regulator may ask for follows the same window: closed bets with their holds, manual voids and wallet changes, deposits, withdrawals, results, and administrator actions. All of it stays 5 years in S3.

- A bet and its holds are archived together. Holds and manual voids are removed before the bet they refer to.
- Bets that are open, held or still open to correction stay in PostgreSQL. A market's results and administrator actions stay until all its bets are archived.
- Until then, a **daily copy** of new and changed records goes to S3, also locked, so recent history cannot be altered unnoticed. It is deleted once the final archive that contains it is verified.
- Deposits and withdrawals are copied to S3 but also stay in PostgreSQL, so a repeated confirmation is recognized at any time.

## 6. Event topics

| Topic | Key | Contents |
|---|---|---|
| `wallet-events` | User | One event per ledger row |
| `market-events` | Market | Changes to a market |
| `wallet-alerts` | User | A wallet was blocked or unblocked, for the risk team |
| `settlement-jobs`, `settlement-failed` | Internal | Our own work, never read by other teams |

### Catalog

Every wallet event includes the user, wallet, sequence number, time, currency, change, balances after it, and counterpart. Message definitions: [events.proto](../specs/events/events.proto).

| Event | Extra data |
|---|---|
| DepositConfirmed | Provider reference |
| BetPlaced | Selection, stake, odds, promised payout |
| BetWon | Result version, release time |
| BetLost | Result version |
| BetVoided | Reason: result, late or manual. Release time |
| BetCorrected | Previous and new outcome |
| HoldReleased | Hold and bet |
| WithdrawalRequested, WithdrawalPaid, WithdrawalFailed | Withdrawal |
| BalanceAdjusted | Manual change |

| Market event | When |
|---|---|
| MarketClosed, MarketCloseTimeMoved | Betting ended, or its end moved back |
| MarketResolved | First result and each accepted correction |
| MarketHoldChanged | An administrator changed the hold |
| MarketResultRejected | A late or conflicting result was not applied |
| MarketFinalized | Results can no longer change, and all money is released |

### Guarantees

1. **Nothing is missing.** Events are saved in the same transaction as the change.
2. **Duplicates happen,** and events sent again arrive after newer ones. The sequence number of a wallet, or the revision of a market, identifies each event. Each team decides how to handle them.
3. **Order is per user and per market.** There is none between users, markets or topics. BetWon can arrive before MarketResolved.
4. **Gaps are visible.** Sequence numbers increase by one.
5. **Settled is not final.** A result can change until MarketFinalized. Anything irreversible, such as a bonus, should wait for it.
6. **No personal data.** Only user IDs.

### What each team would use

| Team | Main events | Watch out for |
|---|---|---|
| Notifications | Bets, deposits, withdrawals, releases | Say that winnings are held |
| Bonuses | BetPlaced, MarketFinalized | Do not reward before it is final |
| Risk | All wallet events and alerts | Rejected bets are not stored, so there is no event |
| Analytics | All | Corrections change earlier results |
| Regulatory reporting | All, checked against the ledger | The ledger is the official record, not Kafka |

### Getting old events again

| Age | Source |
|---|---|
| Up to 48 hours | Kafka, without our help |
| Up to 7 days | The outbox, sent again exactly as before |
| Older | Rebuilt from the ledger and S3. Money is exact, but some details may be missing |

Market events do not expire in the market database.

### Changing schemas

Messages use Protobuf. An automated check blocks incompatible changes.

- **Allowed:** new fields, new event types, new values. Teams must ignore what they do not know.
- **Forbidden:** changing a field's type or meaning, or reusing its number.
- **When a breaking change is needed:** publish a second version of the topic, run both, and remove the old one when every team has moved.
