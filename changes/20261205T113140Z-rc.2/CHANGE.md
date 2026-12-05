---
lab6_change:
  id: CHG-20261205T113140Z
  candidate: "itsmlab.local/lab6-candidate:42cc1374849d"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Caddy's admin API sets weights straight to 100/0 in one call (never through 0/0, R-06); the stable build keeps answering every request throughout, before, during and after every step, so a rollback costs nothing beyond what the gate already let through."
  started: 2026-12-05T11:31:40Z
  finished: 2026-12-05T11:33:05Z
  outcome: promoted
  reason: "all 2 steps passed: the last at weight 50% with both SLIs within threshold over at least 150 canary searches"
  actions:
    - {at: 2026-12-05T11:31:42Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-05T11:31:42Z, action: "set weights 0/0/100 (shadow: mirror live searches to the candidate, discard its answers)", autonomy: closed-loop}
    - {at: 2026-12-05T11:31:57Z, action: "read mirrored SLIs from Prometheus (shadow): 460.685 searches, availability bad share 0, latency bad share 0.04020100503", autonomy: read-only}
    - {at: 2026-12-05T11:31:57Z, action: "set weights 90 10 0 (step 1/2)", autonomy: closed-loop}
    - {at: 2026-12-05T11:32:08Z, action: "read canary SLIs from Prometheus: 176 searches over 10s, availability bad share 0, latency bad share 0.02272727273", autonomy: read-only}
    - {at: 2026-12-05T11:32:13Z, action: "read canary SLIs from Prometheus: 136.53333333333333 searches over 16s, availability bad share 0, latency bad share 0.03125", autonomy: read-only}
    - {at: 2026-12-05T11:32:18Z, action: "read canary SLIs from Prometheus: 155.4 searches over 21s, availability bad share 0.006756756757, latency bad share 0.04054054054", autonomy: read-only}
    - {at: 2026-12-05T11:32:23Z, action: "read canary SLIs from Prometheus: 174.72 searches over 26s, availability bad share 0.005952380952, latency bad share 0.03571428571", autonomy: read-only}
    - {at: 2026-12-05T11:32:29Z, action: "read canary SLIs from Prometheus: 194.26666666666668 searches over 31s, availability bad share 0.005319148936, latency bad share 0.04787234043", autonomy: read-only}
    - {at: 2026-12-05T11:32:34Z, action: "read canary SLIs from Prometheus: 219.88571428571427 searches over 37s, availability bad share 0.004807692308, latency bad share 0.04807692307", autonomy: read-only}
    - {at: 2026-12-05T11:32:39Z, action: "read canary SLIs from Prometheus: 239.40000000000003 searches over 42s, availability bad share 0.004385964912, latency bad share 0.04385964912", autonomy: read-only}
    - {at: 2026-12-05T11:32:44Z, action: "read canary SLIs from Prometheus: 259.02222222222224 searches over 47s, availability bad share 0.004032258065, latency bad share 0.05645161289", autonomy: read-only}
    - {at: 2026-12-05T11:32:45Z, action: "set weights 50 50 0 (step 2/2)", autonomy: closed-loop}
    - {at: 2026-12-05T11:32:55Z, action: "read canary SLIs from Prometheus: 200 searches over 10s, availability bad share 0, latency bad share 0.01", autonomy: read-only}
    - {at: 2026-12-05T11:33:00Z, action: "read canary SLIs from Prometheus: 300 searches over 15s, availability bad share 0, latency bad share 0.03", autonomy: read-only}
    - {at: 2026-12-05T11:33:05Z, action: "read canary SLIs from Prometheus: 400 searches over 20s, availability bad share 0, latency bad share 0.02666666667", autonomy: read-only}
    - {at: 2026-12-05T11:33:05Z, action: "set weights 0 100 0 (promote)", autonomy: closed-loop}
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
