# 4. Settlement in batches, with a speed limit

## Context
A market can have 500,000 open bets. 95% must be settled in 60 seconds, possibly while a goal causes a burst of new bets on the same databases.

## Options considered
| Option | For | Against |
|---|---|---|
| **One job per market and bucket, 100 bets per transaction** | Few messages, efficient, continues after a crash | Locks up to 100 wallets briefly |
| One event and transaction per bet | Simple to retry | About 8 times more CPU per bet |
| One transaction per market | Simple to reason about | Locks everything, and a failure repeats all the work |

## Choice
A result creates one Kafka job for each bucket that has bets on the market. Workers settle 100 bets per transaction, and each bet records the result version applied. Repeating a job changes nothing.

We tested it on a laptop, with new bets arriving at 3,000/s:

| Bets per transaction | CPU per bet, settlement alone | Reached 2,500 settled/s |
|---|---|---|
| 1 | 1,080 us | No |
| 10 | 246 us | Yes |
| 100 | 127 us | In 2 of 3 rounds |

With 16 workers and no limit, the typical wait for a new bet rose from under 5 ms to 1.7 s. So the limit is in bets per second: 10,000 across all shards, divided equally between 64 Kafka partitions.

**The limit adapts.** 10,000/s is the base. When a shard has few new bets and healthy latency, its workers go faster in small steps. They return to the base at once if new bets or latency rise, or if those metrics are missing. Without new bets, one laptop database settled 12,800/s, so there is room. The AWS benchmark will set the maximum. Limiting only the number of workers is not enough, because their speed depends on the hardware.

In another test we stopped the database during settlement and repeated every job twice. Each bet was settled once.

## What we give up
- If many large markets resolve during a burst of bets, they share the base limit and can miss the targets. At 10,000/s, five minutes covers about 3 million bets.

## What would change our mind
- The AWS benchmark shows a better batch size or a safe higher limit.
- Draftea's real numbers for the end of a match exceed what the adaptive limit can settle.
