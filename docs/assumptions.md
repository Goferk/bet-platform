# Assumptions

## Requirements that conflict

| Conflict | What we decided |
|---|---|
| Credit winners in 60 s, but results can be corrected | Credit in time, but hold the money while corrections are accepted |
| Odds change constantly, but bets need 400 ms and 99.95% | Ask the provider for every bet, with a 200 ms limit |
| A goal causes a burst of bets and can resolve a large market | New bets have priority. Settlement has a speed limit |
| Capacity for a 60 s burst, but cost matters | Databases are sized for the burst, because they cannot grow in time |

## Gaps

| Gap | Our assumption | What we would ask |
|---|---|---|
| Newest result | Results have a version. The highest wins | Is that so? How late can one be? |
| Late corrections | Alert only. Paid users keep the money. Wrong losers can be credited by hand | Does the regulator agree? |
| Holding winnings | 12 hours, probably shorter later. Held counts as "credited" | Does product agree? |
| Markets | An internal tool creates them. Once closed, they never reopen, and late bets are refunded | Does it exist? Can they pause? |
| Price changes | Any change after the click rejects the bet | Accept better ones? We would |
| Odds provider | It can answer 12,000 calls/s | Latency, errors, location? Do they count in our 99.95%? |
| Payouts | A service exists and recognizes a repeated ID | Is that so? Is there a statement? |
| Currency, bets | One currency per user, one selection per bet | Must data stay in its country? Combined bets? |
| Match end | Many markets resolve together. Settlement speeds up when few bets arrive | How many bets settle at once? |
| Monthly volume | 30 peak hours (120 cost 21% more). Half of bets create a hold. 10 M deposits, 5 M withdrawals | What are the real numbers? |
| History | 3 months in the database, then S3 up to 5 years | How long is a market open? |
| Current setup | Nothing to migrate. Two people approve administrator actions | Which cloud? Who approves? |
