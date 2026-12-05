---
lab6_change:
  id: CHG-20261205T113514Z
  candidate: "itsmlab.local/lab6-candidate:79ecd5220bdd"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Caddy's admin API sets weights straight to 100/0 in one call (never through 0/0, R-06); the stable build keeps answering every request throughout, before, during and after every step, so a rollback costs nothing beyond what the gate already let through."
  started: 2026-12-05T11:35:14Z
  finished: 2026-12-05T11:35:26Z
  outcome: rolled-back
  reason: "caught in the shadow: availability 96.1648 of 285.4968 mirrored searches failed (0.3368331974) against a 0.05 threshold, with no user ever routed to the candidate"
  actions:
    - {at: 2026-12-05T11:35:15Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-05T11:35:15Z, action: "set weights 0/0/100 (shadow: mirror live searches to the candidate, discard its answers)", autonomy: closed-loop}
    - {at: 2026-12-05T11:35:26Z, action: "read mirrored SLIs from Prometheus (shadow): 285.4968 searches, availability bad share 0.3368331974, latency bad share 0.02802973624", autonomy: read-only}
    - {at: 2026-12-05T11:35:26Z, action: "set weights 100 0 0 (roll back)", autonomy: closed-loop}
---
# Change record

## Why this change type

This is a standard change: the procedure is the same every time (start the candidate dark, step its weight through
Caddy, read my own Prometheus against thresholds fixed in deploy.config.yaml before the run starts, promote or roll
back), its risk is bounded by the blast-radius ceiling (150 requests, BLAST-RADIUS.md), and it is well understood -
practiced on all 16 practice seeds before any graded attempt, and on every one of the four candidates every run. A
different plan (a bigger first step, a longer window, thresholds not yet exercised against a floor I have measured)
would make it a normal change until practiced the same way. I would only run it as an emergency change to roll a bad
release back faster than the gate's own steps allow - and then I would give up the weighted canary (R-22) that keeps
the honest candidate from being judged on too few searches.

## Risk and what bounds it

What can go wrong for users while this runs: the candidate answers 5xx, answers slow, or stops answering, for as long
as the gate takes to notice at the weight that step holds. The ceiling is c + R x w x q x D (BLAST-RADIUS.md): at my
first step (weight 10%, R=40/s) the worst candidate the gate can meet (q up to 0.60, D under 15s including the scrape,
the look and the admin call) costs at most c (my MIN_BAD_SAMPLE floor) plus a few dozen requests - comfortably under
the 150 ceiling R-19 sets, and BLAST-RADIUS.md quotes the four practice runs against this arithmetic. What stops it:
the gate's thresholds (5% availability, 10% latency, both well above kb-index's own floor so the honest candidate is
never mistaken for a bad one), a minimum of 5 bad searches before a share is trusted over so few
requests, a 15s grace on "no data at all" so a hang is never read as healthy, and the script's own 170s
deadline, which rolls back rather than leaves an undecided canary running when the runner's 180s kill would otherwise
leave a run with no outcome at all. What is left unbounded: a failure mode the traffic itself does not surface within
a step's window, or one that looks identical to kb-index's own ordinary noise at this weight and sample size.
