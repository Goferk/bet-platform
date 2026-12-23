# Event catalog

Status: draft for review, 2026-12-23. **[A]** marks a decision made by the author, **[P]** a proposal that still needs approval. Schemas: [events/events.proto](events/events.proto).

## Topics

| Topic | Key | Contents | Readers |
|---|---|---|---|
| `wallet-events` | user ID | One event per ledger row | Other teams |
| `market-events` | market ID | Changes to a market | Other teams |
| `wallet-alerts` | user ID | A wallet was blocked or unblocked because it did not match its ledger. Separate, because `wallet-events` has exactly one event per ledger row | Risk [A] |
| `settlement-jobs` | market ID + bucket [A] | Work for our own workers | Internal only, may change without notice |
| `settlement-failed` | bet ID | Bets that could not be settled | Internal only [A] |

**Why one topic for bets and money [A].** Every bet event moves money and so has exactly one ledger row. One topic gives a single order per user, one outbox row per transaction, and a sequence number that reveals missing events. The cost is that teams read and discard events they do not need.

**If teams skip too many events [A]:** fan out into filtered topics per team, fed from `wallet-events`. They keep the user key and sequence number, but jumps become normal there, so gaps can only be detected on the full topic.

## `wallet-events`

Every event carries the user, wallet, sequence number, time, currency, the change to the four balances, the balances after it, and the counterpart.

| Event | When | Extra data |
|---|---|---|
| DepositConfirmed | Deposit credited | Provider reference |
| BetPlaced | Bet accepted | Bet, odds, promised payout |
| BetWon | Settled as a win | Result version, release time |
| BetLost | Settled as a loss | Result version |
| BetVoided | Voided by result, late, or manually | Kind of void, release time |
| BetCorrected | A correction changed the outcome | Previous and new outcome |
| HoldReleased | Held money became available | Hold and bet |
| WithdrawalRequested, WithdrawalPaid, WithdrawalFailed | Withdrawal progress | Withdrawal |
| BalanceAdjusted | An approved manual adjustment | Manual change |

## `market-events`

| Event | When |
|---|---|
| MarketClosed | Betting ended |
| MarketCloseTimeMoved | An administrator moved the close time back |
| MarketResolved | First result, and each accepted correction |
| MarketHoldChanged | An administrator changed the hold length. Release times in earlier events are then outdated |
| MarketResultRejected | A late or conflicting result was not applied |
| MarketFinalized | Outcomes can no longer change and all money is released |

## What consumers can rely on

1. **Nothing is missing.** An event is saved in the same transaction as the change it describes. A committed change is always published eventually, and a rolled-back one never is.
2. **Duplicates happen.** Delivery is at least once. The `wallet-events` sequence number, or `market-events` revision, identifies each event of a wallet or market. We send everything, and each team decides how to handle duplicates and gaps for its own feature [A].
3. **Order holds per user and per market.** There is no order between users, between markets, or between the two topics: a BetWon can arrive before its MarketResolved.
4. **Gaps are detectable.** Numbers increase by one. A jump means an event was missed.
5. **Settled is not final.** BetWon and BetLost can be corrected until MarketFinalized. Anything that cannot be undone, such as granting a bonus, should wait for it.
6. **No personal data.** Events identify users only by ID.

Rejected bets are not stored [A], so no event exists for them.

## Publishing

- Services write to the outbox, and a small publisher of our own sends it to Kafka [A]. It reads pending rows in order, sends them, waits for all in-sync replicas, then marks them published.
- Each bucket has one active publisher at a time. A failed send stops that bucket instead of skipping ahead, which preserves order.
- If a publisher dies after sending but before marking, the rows are sent again. That is the source of duplicates.
- The partition count is fixed when a topic is created, because changing it breaks per-user order. Growing means moving to a new topic.
- Kafka keeps 48 hours [A]. PostgreSQL can produce older events again.

## Replaying events older than 48 hours

- **Up to 7 days [A]:** published `wallet-events` outbox rows are kept in daily partitions, so a replay sends exactly the same events. A partition is dropped only when it has no pending rows. The `market-events` outbox is small and is not dropped.
- **Older than that:** wallet events are rebuilt from the ledger and its S3 archive. Amounts and order are exact, but details such as an original release time that was later changed may not be.
- A replay goes through the same topic, so older numbers arrive after newer ones. A team that keeps only the last number processed would ignore them, so a team that needs replays must record its gaps.

## Schema changes

Protobuf [A], with schemas in our repository and an automated check that blocks incompatible changes.

- **Allowed:** adding fields, event types and enum values. Consumers must ignore what they do not recognize.
- **Forbidden:** changing a field's type or meaning, or reusing a field number.
- **Breaking change:** publish a new topic version alongside the old one, and retire the old one once every team has moved.

## Alternatives considered

| Option | Why not |
|---|---|
| Separate topics for bets and money | Clearer ownership, but no order between a bet and its money, and two events per transaction |
| JSON | Easier to read, but larger and without enforced types |
| Schema registry | Useful when many teams publish. Only we publish here, so a check in our pipeline is enough for now |
| Debezium reading the database log | Less load from polling, but adds another system to operate. Move to it if Draftea already runs it, or if polling becomes a bottleneck [A] |
