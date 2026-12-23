# 2. Ledger as the truth, wallet updated with it

## Context
Money must never be lost, created or paid twice, and every change must be explainable for five years. Balances are also read about 20 times per bet, so they cannot be summed from history each time.

## Options considered
| Option | For | Against |
|---|---|---|
| **Ledger and wallet in the same transaction** | Fast reads and full history, always in agreement | Two writes per change |
| Ledger only | One source | Too slow for the read volume |
| Balance only, with a separate log | Simple | The log can disagree with the balance |
| Event sourcing | Full history of everything | Rebuilding all state from events adds complexity the ledger does not need |

## Choice
An append-only ledger is the source of truth. The wallet holds the current balance, and both change in one transaction.

Both have four fields: `available`, `in_play`, `held` and `withdrawing`. Each ledger row stores the change to each field and a counterpart: `none`, `bank` or `house`. The counterpart's amount is the opposite of the row's sum, and `none` requires a sum of zero. The database enforces this, so money cannot appear without a named origin.

We first considered storing the counterpart's amount too. Every movement has at most one counterpart, so the amount would only repeat what the row already says.

Each row has a sequence number per wallet, assigned while the wallet is locked. It gives the exact order for audit.

## What we give up
- A movement with two counterparts must be split into two rows.
- There is no live house balance, because every settlement would compete for it. It is calculated per currency.
- With monthly partitions, PostgreSQL cannot guarantee unique sequence numbers across months. The wallet lock does, and a continuous check confirms it.

## What would change our mind
Movements that regularly involve several counterparts, such as fees or shared bonuses. Then we would use one row per account.
