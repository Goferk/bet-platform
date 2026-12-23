# Wallet and bet settlement

The part of Draftea that holds user money and settles bets. Money is never lost, created or paid twice.

## Approach

- **One database transaction per money movement.** PostgreSQL changes the balance, the ledger, the bet and the outgoing event together, or changes nothing.
- **Kafka only after the fact.** It spreads settlement work and informs other teams. A bet never waits for it.
- **Simple until measured.** We add components when a number justifies them. Sharding is the exception, because the required load already does.

Built in Go, on managed PostgreSQL and Kafka in AWS Mexico, for about **USD 22,200 a month**.

## The 5 decisions that matter most

| Decision | Why | What it costs |
|---|---|---|
| [PostgreSQL sharded by user](docs/decisions/0001-postgres-sharded-by-user.md) | Bet and balance commit together, and one failure affects a quarter of users | We operate the shards |
| [Ledger and wallet change together](docs/decisions/0002-ledger-and-wallet.md) | Every balance can be proven, and money always has a named origin | Two writes per movement |
| [Winnings are held first](docs/decisions/0003-hold-winnings.md) | A correction always finds the money | Users wait to use winnings |
| [Settlement in batches with a speed limit](docs/decisions/0004-settlement-in-batches.md) | Meets 60 s without blocking new bets | Several huge markets at once can miss the target |
| [Odds checked on every bet](docs/decisions/0005-check-odds-on-every-bet.md) | The provider is the source of truth, so a changed price rejects the bet | More rejections. If the provider is down, betting stops |

## The 3 biggest risks

1. **Capacity is only tested on a laptop.** The settlement logic survived a database crash there without errors, but the latency target is not proven.
2. **The odds provider limits us.** It must answer 12,000 calls/s, and its failures reject bets.
3. **Winnings held for 12 hours, and late corrections that are not applied automatically,** may not be acceptable to users or a regulator.

## What we would do next

1. Get answers to the [questions for Draftea](docs/assumptions.md), starting with the odds and results providers.
2. Test one shard on AWS with a burst of bets and a large settlement at the same time.
3. Build the riskiest part first: balance changes and settlement under failure.
4. Release to employees, then 1% of users.

## Where to find things

[Assumptions](docs/assumptions.md) · [Architecture](docs/architecture.md) · [Data and events](docs/data-and-events.md) · [Operations](docs/operations.md) · [Decisions](docs/decisions/) · [Specs and build plan](specs/README.md) · [AI notes](ai/notes.md)
