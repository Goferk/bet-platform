# 3. Hold winnings while corrections are possible

## Context
The brief pulls in two directions: winners must be credited within 60 seconds, but the provider sometimes corrects a result afterwards. A user could withdraw or bet the money before the correction arrives.

## Options considered
| Option | For | Against |
|---|---|---|
| **Hold credits for a time set per market** | A correction always finds the money | Users wait to use their winnings |
| Pay immediately, allow negative balances | Best experience | Users end up owing money |
| Pay immediately, the house absorbs errors | Simple for users | Unlimited cost for the house |
| Hold, but allow betting with it | Users keep playing | The money can be lost before a correction |

## Choice
Credits caused by a result go to `held` within the settlement target, and a job releases them later. This includes refunds, because a void can also be corrected.

- Corrections are accepted only until the market's first result-based hold is due. Correction and release lock the same market record, so exactly one wins.
- The hold is **12 hours by default**. This is provisional: product must decide it, and it will probably be shorter.
- A late correction is recorded and raises an alert, but moves no money automatically. The mistake is not the user's, so users who were paid keep the money. A user wrongly marked as a loser can be credited with an approved adjustment. A negative balance is possible only for a special debt that two people approve.
- A bet accepted after the market closed is refunded immediately. No result can change it, and the user only had bad timing.
- Only an administrator, with a second approval, can change the hold after a result.

We chose a release job over a date checked on each read. The ledger then shows when the money was released, and releases can be stopped if something is wrong.

## What we give up
- Users cannot use their winnings immediately, which may reduce betting.
- A user wrongly marked as a loser is not paid automatically if the correction arrives late.

## What would change our mind
- Draftea or a regulator requires winnings to be usable immediately.
- Data shows that extra betting is worth more than the losses from corrections. We would then allow betting with held money, but not withdrawing it.
