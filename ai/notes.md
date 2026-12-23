# AI notes

I set the direction and took the decisions. Claude Code challenged them, ran tests and wrote the documents. It could not assume anything without my approval.

## Where the AI was wrong or shallow

| What it did | What was wrong | How it ended |
|---|---|---|
| Put the market state on one bet shard | A failure there would stop all settlement | I gave markets their own database |
| Proposed two extra ledger columns | They repeated the row | I proposed a counterpart field |
| Chose 1,024 buckets and 32 partitions | It gave no reason | I asked why. 1,024 stayed, 32 became 64 |
| Said settlement cut new bets by half | The test ran new bets at maximum speed | I asked for a deeper study, at a steady rate |

## What I overrode

- **Redis for balances.** I left it out until a measurement shows a need.
- **Corrections after release.** It recommended negative balances. I accept corrections only while money is held, and allow debt only with approval.
- **Kafka retention.** It proposed 7 days. I chose 48 hours, with 7 days in the outbox to send events again.

**Where it changed my mind:** I wanted one Kafka event per user for settlement. It proposed one job per market and bucket, and a test showed that small transactions cost much more.

## What was verified, and how

| Claim | Check |
|---|---|
| Simultaneous bets never exceed the balance | 1,000 attempts with money for 10: exactly 10 accepted |
| Retries do not duplicate a bet | Same key from 20 connections: 1 bet, and all 20 received it |
| A crash during settlement is safe | Database stopped, all jobs repeated twice: 300,000 wallets correct |
| Batches beat single bets | Four sizes compared, three rounds each |

## What is not verified

- Latency, balance reads per replica and service size on AWS.
- Placement speed with one statement per module.
- Corrections and hold release. The rules exist, but were not run.

## Transcripts

I put the transcripts in ai/transcripts, unedited except for anonymized private data. I ignored some sessions, used for copying transcript files, git access and installing the superpowers plugin, because they are not related to the design itself.
