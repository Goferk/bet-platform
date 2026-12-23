# Architecture

## 1. Context

```mermaid
flowchart LR
  user([Users]) -->|bets, balance, withdrawals| sys[Wallet and bet settlement]
  admin([Administrators]) -->|close time, holds, voids| sys
  odds[Odds provider] -->|current price| sys
  results[Results provider] -->|results, corrections| sys
  pay[Payment provider] -->|deposit confirmations| sys
  sys -->|withdrawals| pay
  sys -->|events| teams[Notifications, bonuses, risk, analytics, regulatory reporting]
```

The odds provider is the only outside system that a bet waits for.

## 2. Components

```mermaid
flowchart TB
  user([Users]) --> api[API]
  admin([Administrators]) --> api
  odds[Odds provider] --- api
  pay[Payment provider] --- api
  results[Results provider] --> market[Market service]
  api -->|administrator actions| market
  api -->|write| shards[(4 bet shards)]
  api -->|read balances| replicas[(Read replicas)]
  shards -.->|copy| replicas
  market --> marketdb[(Market database)]
  market -->|status and close time| shards
  market -->|jobs| kafka{{Kafka}}
  kafka -->|jobs| workers[Settlement workers]
  workers --> shards
  shards -->|outbox| publisher[Publisher]
  marketdb -->|outbox| publisher
  publisher --> kafka
  kafka -->|events| teams[Other teams]
  checker[Checker] --> shards
  shards -->|older than 3 months| s3[(S3)]
```

| Component | Does | If it stops |
|---|---|---|
| API | Bets, balances, deposits, withdrawals | Other copies continue |
| Market service | Creates and closes markets, receives results, creates jobs | Betting continues. Results wait |
| Settlement workers | Settle bets and release holds | Jobs wait in Kafka |
| Publisher | Sends saved events to Kafka | Events wait in the outbox |
| Checker | Compares balances with the ledger | Mismatches are found later |

These are separate services from one codebase. They could also run as one process, depending on Draftea's deployment setup.

**Two boundaries matter most:**
- **A user's data never crosses shards**, so no money operation needs a distributed transaction.
- **Kafka is never between a user and their bet.**

## 3. Placing a bet

```mermaid
sequenceDiagram
  actor U as User
  participant A as API
  participant O as Odds provider
  participant D as Bet shard
  U->>A: Bet with clicked price and idempotency key
  A->>D: Was this key used before?
  alt Key already used
    D-->>A: Existing bet
    A-->>U: Same answer as the first time
  else New key
    A->>O: Current price (200 ms limit)
    O-->>A: Price
    alt Price changed or no answer
      A-->>U: Rejected
    else Same price
      A->>D: Start transaction
      Note over A,D: Lock wallet. Key used meanwhile?<br/>Market open? Enough balance?<br/>Move stake, add ledger row,<br/>save bet, save event
      D-->>A: Committed
      A-->>U: Accepted, with new balance
    end
  end
```

- **Two bets at the same instant.** The first locks the wallet and the second waits. When its turn comes, the stake is taken only if `available` still covers it. Otherwise it is rejected.
- **A retry after a timeout.** The same key returns the same bet. If both requests arrive together, the second waits for the wallet and then checks the key again, before the market and the balance. It returns the first bet instead of "insufficient balance". Every rejection makes this check first, and a unique rule is the last protection. A rejected request is not stored, so its retry is checked again.
- **The provider is called before the transaction**, so a slow answer never keeps a wallet locked.

## 4. Closing a market

Markets are created and updated with an internal tool. The Market service saves the change in the market database and copies it to every shard, repeating until all have it. A shard that does not have a market yet rejects its bets.

Each shard has its own copy of the close time and checks it when accepting a bet. That copy can be slightly behind, so closing takes three steps:

1. Mark the market closed on every shard.
2. Wait 2 seconds. PostgreSQL 17 cancels any transaction longer than 1 second (`transaction_timeout`), so none can still be in progress.
3. If there is no result yet, look once for bets accepted after the close time, and refund them. If the close came from a result, settlement does it (section 5), so nothing waits for a separate search.

A closed market never reopens. If a result arrives for an open market, the market closes first. The close time is then the provider's resolution time, or the time we received the result. The hold is 12 hours unless the market defines another.

An administrator can move the close time back, with a second approval, to void bets made when the outcome was already known. Those refunds are held.

## 5. Settling a market

```mermaid
sequenceDiagram
  participant R as Results provider
  participant M as Market service
  participant MD as Market database
  participant K as Kafka
  participant W as Settlement worker
  participant D as Bet shard
  R->>M: Result with version
  M->>MD: Save it and compare with the current version
  M->>D: Close market, wait 2 s
  M->>K: One job per bucket with bets, then one per bucket with late bets
  K->>W: Job
  loop 100 bets at a time, within the speed limit
    W->>D: Lock bets and wallets
    W->>D: Settle, add ledger rows, create holds, save events
    D-->>W: Committed
  end
  W->>K: Job done
```

For 500,000 bets, there are about 490 per bucket. At the base limit of 10,000 bets/s across all shards, 95% are settled about 53 seconds after the result, including the close. When few new bets arrive, as after the final whistle, the limit rises ([decision 4](decisions/0004-settlement-in-batches.md)).

Settlement jobs skip bets accepted after the close time. A second set of jobs, queued behind them, refunds those bets. A burst of late bets therefore does not delay the valid ones.

### Results that arrive more than once

| Case | What happens |
|---|---|
| Same version and content | Recorded and ignored |
| Older version after a newer one | Recorded and ignored |
| Same version, different content | Recorded, not applied, and an alert is raised |
| Newer version while money is held | Each affected bet gets one new ledger row with the difference |
| Newer version after release started | Recorded with an alert. No money moves |

### Market states

```mermaid
stateDiagram-v2
  [*] --> Open
  Open --> Closed: close time or first result
  Closed --> Resolved: result accepted
  Resolved --> Resolved: correction
  Resolved --> Releasing: first hold is due
  Releasing --> Released: all money released
  Released --> [*]
```

A correction and the release of a market both lock the same record. If the release starts first, the correction is too late. If the correction is first, only bets with the corrected result are released.

## 6. Failure case: the database stops during settlement

```mermaid
sequenceDiagram
  participant K as Kafka
  participant W as Worker
  participant D as Bet shard
  K->>W: Job for market M, bucket 7
  W->>D: Batch 1
  D-->>W: Committed
  W->>D: Batch 2
  Note over D: Primary fails before commit
  D--xW: Connection lost
  Note over D: Batch 2 is undone.<br/>The standby takes over with batch 1
  Note over W: The job is not marked as done
  K->>W: Same job again
  W->>D: Which bets are still open?
  D-->>W: Everything except batch 1
  W->>D: Batch 2 and the rest
  D-->>W: Committed
  W->>K: Job done
```

Progress is stored in the bets themselves, not in the worker or in Kafka. The same applies if the worker dies, if Kafka delivers a job twice, or if two workers receive the same job.

We tested this on a laptop. The database was stopped after about 200,000 of 500,000 bets, and then every job was run again, twice. Each bet was settled once, and all 300,000 wallets matched their ledger.

**One bet that always fails** does not block the others. After three failures its batch is settled one by one, and that bet goes to `settlement-failed` with an alert.

Other failures are listed in [operations](operations.md).

## 7. Deposits and withdrawals

- **Deposits.** The provider's reference is unique, so a repeated confirmation changes nothing. The same reference with a different amount raises an alert.
- **Withdrawals.** The states are `requested`, `sent`, then `paid` or `failed`.
  - The money moves to `withdrawing` when requested. A repeated request, with the same idempotency key, returns the same withdrawal.
  - An existing payout service is assumed to send the money. We save `sent` before calling it. After a timeout the result is unknown, so it stays `sent` and we retry with **the same ID**, which it must recognize.
  - The money leaves once, on confirmation. It returns to `available` only if the provider confirms a final rejection, never because of a timeout.
  - The provider's reference is unique. A confirmation that contradicts a finished withdrawal moves no money and raises an alert.

## 8. Code organization

| Module | Responsible for |
|---|---|
| Wallet | Balances, ledger and holds. The only one that changes money |
| Betting | Placing bets, idempotency, the price rule |
| Markets | State, close time, results, corrections |
| Settlement | Applying results, speed limit, failed bets |
| Payments | Deposits and withdrawals |
| Events | Outbox and publishing |

Modules follow the business, not technical layers, because the most important rule here is a business rule: money only changes in one place. Each module writes only its own tables, and all of them share one transaction. An automated check enforces this.

| Pattern | Used? | Why |
|---|---|---|
| Replaceable adapters | Yes, for outside systems and Kafka | They fail or change, and tests must simulate that |
| Outbox | Yes | A committed change always produces its event |
| Consumers that tolerate duplicates | Yes | Kafka and the providers can deliver twice |
| Explicit states | Yes | Invalid changes, such as reopening a market, are rejected |
| Separate databases per service | No | A bet and its balance could no longer commit together |
| Sagas | No | Only needed if that transaction were split |
| Event sourcing | No | The ledger already keeps the history |
| Adapter around PostgreSQL | No | Locks and transactions are part of the design |

Details: [code organization](../specs/code-organization.md).

## 9. What we decided not to build

| Not included | Why |
|---|---|
| Betting with held money | A correction might not find the money. It can be studied later |
| Currency exchange, or several wallets per user | One currency per wallet avoids exchange risk |
| Combined bets | The brief describes one selection |
| Redis | Another system to run, without proof that it is needed |
| Automatic payment of late corrections | The money has already been released |
| A second region | Extra cost and complexity. We accept the risk |

## 10. The brief's questions

| Question | Answer |
|---|---|
| 1. Two bets exceed the balance | Section 3 |
| 2. Placement is retried | Section 3 |
| 3. 500,000 bets, and a crash halfway | Sections 5 and 6 |
| 4. Repeated, unordered and corrected results | Section 5 |
| 5. Source of truth for a balance | [Data and events](data-and-events.md), section 5 |
| 6. What other teams receive | [Data and events](data-and-events.md), section 6 |
| 7. 10 times the peak | [Operations](operations.md), section 6 |
| 8. Code organization | Section 8 |
| 9. What we did not build | Section 9 |
