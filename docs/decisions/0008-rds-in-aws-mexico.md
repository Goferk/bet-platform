# 8. Managed PostgreSQL in AWS Mexico

## Context
The brief lets us choose the cloud and asks for a cost. Users bet in MXN. Six engineers should spend their time on the product, not on running databases.

## Options considered
| Option | For | Against |
|---|---|---|
| **AWS, everything in Mexico** | Managed database and Kafka, close to users | Higher price than our own servers |
| AWS `us-east-1` | About 5% cheaper | Farther from users, and data leaves Mexico |
| Another cloud, or our own servers | Best if Draftea already uses them | More work, or a second provider |

For the database:

| Option | Result |
|---|---|
| **RDS with a standby and two read replicas** | Standard PostgreSQL, easier to move |
| Aurora PostgreSQL | About 4% more for the databases. A reader can take over |
| RDS with two readable standbys | AWS documentation lists it for Mexico, but the price list has no instance for it there |

## Choice
All services, RDS for PostgreSQL 17 (the first version that can limit a whole transaction), managed Kafka and S3 in `mx-central-1`. The estimate is about USD 22,200 a month, or 17,700 with one-year database reservations.

This holds only if the odds provider responds well from Mexico, because every bet waits for it. We would measure it from both regions first, and move everything together if `us-east-1` is clearly better.

## What we give up
- A failure of the whole region stops the system.
- A standard RDS failover typically takes 60 to 120 seconds, according to AWS.

## What would change our mind
- Draftea already uses another cloud or its own servers. Then we **must** adapt, and the design allows it.
- Failovers are too slow in practice. We would reconsider Aurora.
