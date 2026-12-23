# Implementation plan for an AI agent

Another engineer should be able to run these tasks in order. Each one ends with a review by a person.

## 1. Rules for the agent

Include these in every task.

1. The brief and `docs/` are the source of truth. If something is missing or contradictory, **stop and ask**. Do not assume.
2. Only the wallet module changes balances, and always with a ledger row and an outbox event in the same transaction.
3. Never update or delete a ledger row.
4. Money is always an integer in the smallest unit. Never use floating-point numbers for money or odds.
5. No calls to outside systems inside a database transaction.
6. Always lock wallets in the same order.
7. Every operation must be safe to repeat.
8. Each module writes only its own tables.
9. Write the test that tries to break the rule before the code that follows it. Run it against a real PostgreSQL, not a simulated one.
10. Do not add dependencies, tables, topics or settings that the task does not mention.
11. Report failing or skipped tests. Never weaken a test to make it pass.

## 2. Tasks

| # | Task | Depends on |
|---|---|---|
| 1 | Project structure and boundary check | |
| 2 | Schemas and migrations | 1 |
| 3 | Wallet module | 2 |
| 4 | Outbox and publisher | 2 |
| 5 | Placement | 3, 4 |
| 6 | Deposits and withdrawals | 3, 4 |
| 7 | Markets: results and closing | 2, 4 |
| 8 | Settlement | 3, 7 |
| 9 | Corrections, holds and release | 8 |
| 10 | Continuous checks and wallet blocking | 3 |
| 11 | Archive and balance proof | 3 |
| 12 | AWS benchmark | 5, 8 |

### 1. Project structure and boundary check
- The six modules exist, and each service can start alone or together with the others.
- The build fails if a module writes another module's tables.

### 2. Schemas and migrations
- Both databases are created from `specs/schema/`, with monthly and daily partitions created in advance.
- The application's database user cannot update or delete ledger rows.
- The databases run PostgreSQL 17, and `transaction_timeout` cancels a transaction longer than 1 second.

### 3. Wallet module
- Every movement in the tables of `specs/foundation-design.md` exists, plus the approved adjustment, and no other. Why money is held does not change the movement.
- 1,000 simultaneous attempts with balance for 10 accept exactly 10.
- `available` goes below zero only down to an approved `debt_limit`, and never because of a bet or a withdrawal.
- After any random series of movements, the wallet equals its ledger and the sequence has no gaps.

### 4. Outbox and publisher
- An undone transaction publishes nothing.
- If the publisher stops after sending and before marking, events repeat but none is lost.
- Events of one user always arrive in sequence order, except for repeats.
- `events.proto` compiles.

### 5. Placement
- The same key sent 20 times at once, with balance for only one bet, creates one bet and **all 20 responses return it**. The same key with a different request is an error.
- Same price: accepted. Any other price, better or worse, no answer in 200 ms, closed market or low balance: rejected, with no money moved.
- A slow odds provider never keeps a wallet locked.

### 6. Deposits and withdrawals
- The same confirmation received many times credits once. A different amount raises an alert.
- A withdrawal always ends as paid or returned, never both.
- A timeout, or a crash before or after the provider call, never pays twice and never returns the money. Retries send the same ID.
- Repeated confirmations change nothing. One that contradicts a finished withdrawal raises an alert.

### 7. Markets: results and closing
- Repeated, older, conflicting and newer results follow the table in `docs/architecture.md`, and every one is stored.
- Creating or updating a market reaches every shard, even if one was down, and repeating it changes nothing.
- A closed market cannot reopen, and its close time cannot move forward.
- Bets accepted during the close are refunded immediately. None is left open or settled.

### 8. Settlement
- Stopping the worker or the database at random points and repeating every job gives the same final state as a run without failures.
- The base speed limit is respected with several workers. It rises only while the shard is quiet and healthy, and returns to the base at once when a burst starts or metrics are missing.
- Bets accepted after the close time are refunded to `available`, never settled, and only after the other bets of the market.
- A bet that always fails goes to `settlement-failed`. A database outage sends nothing there.

### 9. Corrections, holds and release
- Every change between win, lose and void gives the ledger row in `specs/foundation-design.md`.
- A correction and a release at the same moment, repeated 1,000 times: exactly one wins each time.
- Holds from manual voids do not stop corrections.
- Changing the hold length updates existing holds, and requires a second approval.

### 10. Continuous checks and wallet blocking
- A difference introduced on purpose is found, blocks only that user, and sends an alert.
- A blocked wallet still receives settlements.
- A rebuild adds no ledger row. An adjustment changes ledger and wallet together. Both need a second person, and the wallet is unblocked only after a new check passes.

### 11. Archive and balance proof
- A partition is removed only after its S3 copy is verified.
- A daily copy cannot be deleted before the final archive that contains it is verified, and is deleted afterwards.
- A bet and its holds are archived together. Results, administrator actions, manual changes, deposits and withdrawals follow the same period.
- A balance can be proven from a checkpoint, and the checkpoint can be recalculated from S3.

### 12. AWS benchmark
- One shard receives 3,000 bets/s and settles 2,500/s at the same time, with p99 under 400 ms.
- Measure reads per replica during those writes, failover time, and requests per service vCPU.
- Update `docs/operations.md` with the results, including the ones that disprove an estimate.

## 3. Prompt for each task

> You are implementing task **[number and name]** from `specs/implementation-plan.md`.
>
> Read the rules in section 1, the task's acceptance criteria, `docs/architecture.md`, `docs/data-and-events.md` and `specs/code-organization.md`.
>
> Before writing code, list what you will change and every question the documents do not answer. **Wait for my answers.**
>
> Then write the tests for the acceptance criteria, confirm that they fail, and implement the smallest change that makes them pass.
>
> When you finish, show the test results, what you did not test, and any place where the documents were wrong.

## 4. Prompt for reviewing each task

> Review this change as if you wanted to lose or create money with it.
>
> Look for: a balance changed without a ledger row, an operation that is unsafe to repeat, wallets locked in a different order, outside calls inside a transaction, and tests that cannot fail.
>
> For each problem, give the exact sequence of events that causes it. If you find none, say what you checked.

## 5. A person must decide

- Any change to the money table, the ledger or the hold rules.
- Any new dependency or component.
- Changes to published events.
- Moving to the next rollout phase.
