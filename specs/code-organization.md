# Code organization

Status: decided by the author, 2026-12-23. Words only; no code has been written.

## Structure

One repository, divided by business area. Each part can be deployed as its own service, or all together as one process, depending on Draftea's deployment setup. All of them use the same sharded PostgreSQL, plus the market database.

| Module | Responsible for | Owns |
|---|---|---|
| Wallet | Every change of money | Wallets, ledger, holds, checkpoints, manual wallet changes |
| Betting | Placing bets, idempotency, the price rule | Bets, manual voids |
| Markets | Market state, close time, results, corrections, administrator changes | Market database, and the market copy on each shard |
| Settlement | Turning a result into bet outcomes, pacing, failed bets | No tables: it asks Betting and Wallet to act |
| Payments | Deposits and withdrawals | Deposits, withdrawals |
| Events | Saving events and publishing them | Outbox |

| Service | Runs |
|---|---|
| API | Placement, balances, deposits, withdrawals, administrator actions |
| Market service | Receives results, closes markets, creates settlement and release jobs |
| Settlement workers | Settlement and release jobs, within the speed limit |
| Publisher | Sends the outbox to Kafka |
| Checker | Compares wallets, ledger, holds and bets |

## Rules

1. **Only Wallet changes money.** Other modules ask for a named movement, such as "place bet" or "release hold". Wallet decides which balances change, writes the ledger row, and rejects anything invalid.
2. **Each module writes only its own tables.** Reading another module's data goes through that module.
3. **One transaction per operation, shared by the modules.** The operation that starts the work opens the transaction on the user's shard and passes it to each module. All changes commit or none do.
4. **No outside calls inside a transaction.** The odds provider is called before it opens. Kafka is only reached through the outbox.
5. **Wallets are always locked in the same order**, so two operations cannot block each other forever.

An automated check should enforce the first two rules, because a shared database does not.

## Placement, step by step

1. Betting looks for the idempotency key and returns the existing bet if there is one.
2. Betting checks the price with the odds provider.
3. The transaction opens. Wallet locks the user's wallet. Betting looks for the key **again**, in a separate statement, and returns the existing bet if a simultaneous request saved it. Rejections from step 2 also make this check before answering.
4. Markets confirms that the market is open. Wallet moves the stake and writes the ledger row, or rejects for insufficient balance.
5. Betting saves the bet. The unique key is the last protection against a duplicate.
6. Events saves the event, and the transaction commits.

**What this costs.** The local tests used one SQL statement for steps 3 to 6, without the second key check. That check cannot be part of a single statement, because it would not see a bet committed while it waited. Separate modules need extra trips to the database, and the wallet stays locked slightly longer. Only that user's other operations wait for it. The difference has not been measured and is part of the AWS benchmark. If it matters, the statements can be sent together without changing who owns what.

## Patterns

| Used | Why here |
|---|---|
| Modules by business area | Money rules live in one place |
| Replaceable adapters for odds, results, payments and Kafka | Outside systems can fail or change, and tests need to simulate that |
| Outbox | A committed change always produces its event |
| Consumers that tolerate duplicates | Kafka and both providers can deliver twice |
| Explicit market states | A closed market cannot reopen, and a released one cannot be corrected |

| Left out | Why |
|---|---|
| Separate services with their own databases | A bet and its balance would no longer commit together |
| Sagas | Only needed when that transaction is split |
| Event sourcing | The ledger already records every change. Rebuilding all state from events adds complexity |
| Adapters around PostgreSQL | Locks and transactions are part of the design. Hiding them makes errors easier |
| One module per technical layer | A change to a money rule would touch every layer |

## Testing priorities

1. Simultaneous bets on one wallet never exceed its balance.
2. Settlement stopped at any point and repeated gives the same result.
3. Every correction, void and release combination leaves the wallet equal to its ledger.
4. A correction and a release at the same moment: exactly one wins.
