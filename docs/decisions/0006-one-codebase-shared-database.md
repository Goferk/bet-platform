# 6. One codebase, separate services, one shared database

## Context
Bets and balances must change together. Six engineers build and operate everything, including on-call. The API, settlement and publishing need to scale separately.

## Options considered
| Option | For | Against |
|---|---|---|
| **One codebase, several services, same database** | One transaction for bet and money. Parts scale separately | A shared schema needs discipline |
| Wallet and betting services, each with its own database | Strong ownership | Every bet becomes a reserve and confirm across two systems, with recovery for each partial failure |
| Placement through Kafka, in order per user | Absorbs bursts | Users wait in a queue, putting 400 ms at risk |

## Choice
One repository with modules by business area: wallet, betting, markets, settlement, payments and events. Each part can be deployed separately or together, depending on Draftea's current setup.

Two rules keep the boundaries:
- Only the wallet module changes money.
- Each module writes only its own tables, inside one shared transaction.

We also considered a single SQL statement for the whole placement. It is faster, but it repeats the money rules wherever a similar query is written.

Outside systems are behind replaceable adapters. PostgreSQL is not, because locks and transactions are part of the design.

## What we give up
- Teams cannot change the database schema independently.
- Placement needs a few extra trips to the database. This has not been measured.
- Boundaries depend on automated checks, not on a network.

## What would change our mind
- Several teams need to release independently and block each other.
- The benchmark shows that the extra trips matter. We would first send the statements together.
