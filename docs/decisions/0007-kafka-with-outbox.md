# 7. Kafka with an outbox, and one event topic per user

## Context
Five teams react to what happens here: notifications, bonuses, risk, analytics and regulatory reporting. They must not miss a change. Settlement also needs to spread work between workers.

## Options considered
| Option | For | Against |
|---|---|---|
| **Kafka** | Teams read at their own pace, repeat events, and get order per user | More to operate than a queue |
| SQS and SNS | Simple and cheap | No repeating of old events |
| PostgreSQL as the queue | No new component | Five teams reading from the money database |

To send events we compared our own publisher with Debezium. For bets and money we compared one topic with two.

## Choice
Each change saves its event in an outbox table, in the same transaction. A small publisher sends it to Kafka. A committed change is always published eventually, and an undone one never is.

Bets and money share one topic, `wallet-events`, with exactly one event per ledger row. The ledger's sequence number lets teams order events, skip duplicates and notice gaps.

Messages use Protobuf, because types are enforced and incompatible changes can be blocked automatically. Kafka keeps 48 hours, and the outbox keeps 7 days to send events again.

Kafka is never used to accept a bet.

## What we give up
- Teams receive events they do not need. If that becomes a problem, we add filtered topics.
- A team that stops for more than 48 hours needs our help to recover.
- Delivery is at least once, so every team must handle duplicates.

## What would change our mind
- Draftea already runs Debezium, or our publisher becomes a bottleneck.
- Draftea already has another event platform.
