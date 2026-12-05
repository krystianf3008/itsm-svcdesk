---
lab6_blast_radius:
  postmortem_action: {bug: ITSM-101, commit: 8e5fb7785613c24481c085bac741f92fd815938a}
---
<!-- ai-generated: 35% - Claude Code drafted the prose from my own runs and my Lab 3/4 baselines; I chose the numbers, the postmortem row and reviewed every claim against run.json -->

# Blast radius

## Gate

Baseline: `lab3: student` (my own accepted Lab 3 `slo.md`) - its latency threshold (0.09 s) is well under the 1 s
ceiling R-08 sets, and both objectives sit comfortably above `kb-index`'s own floor at this login, so the honest
candidate is never mistaken for a bad one (the alternative, `checkpoint`, is for an SLO that cannot clear that bar;
mine can). The four SLO numbers, copied verbatim into `deploy.config.yaml`: window 30d, availability objective 0.99,
latency objective 0.95 under 0.09 s.

Thresholds, as burn rates (`max_burn_rate x (1 - objective)`): availability `max_burn_rate: 5` gives a threshold of
5 x 0.01 = 5 %; latency `max_burn_rate: 2` gives 2 x 0.05 = 10 %. Both sit inside R-09's band (burn >= 1, threshold
<= 20 %). Against the floor: my `slo.md` measured `kb-index`'s own error rate at 0.25 % (general range 0.15-0.4 %)
and its ordinary slow share at about 4 % (the "~96 % under 46 ms, slow mode 96-134 ms" measurement) - so the
availability threshold sits 12-33x above the floor and the latency threshold 2.5x above it, while both sit 3-6x
below the 30 % every errors or slow candidate reaches (R-30). That asymmetry - wide margin on one side, comfortable
margin on the other - is what lets a 45 s first step at only 10 % weight tell the honest floor from a bad candidate
without flipping a coin on either side.

How many searches a step needs: at weight 10 % and 40 req/s, the canary gets about 4 searches/s, so the first step's
45 s `min_duration` sees about 180 searches by the time `min_requests: 150` is also satisfied (at 37.5 s). A step may
not FAIL on fewer than `MIN_BAD_SAMPLE = 5` bad searches, whatever the share (RELEASE-SPEC.md section 8's own
"at least N bad" filter): at the 5 % availability floor and 150 searches, the expected bad count is under one, so
five is already a rare event for an honest canary, while a 30 %+ candidate reaches five bad searches within the
first 10-15 real searches it answers - a look every 5 s catches that within one or two looks. Each extra look is
another chance to mistake the floor for a failure, but because `MIN_BAD_SAMPLE` and the growing (not fixed) window
both demand the sample to be large before a share is trusted, that chance stays small by construction rather than by
tuning a single "number of looks" parameter.

No data: a query about the canary's SLIs returns an empty result or NaN when nothing has reached it yet (true before
the first scrape after a weight change) - read as "not time to decide", never as healthy, and never evaluated until
at least 10 s (two 5 s scrapes) have passed. The hang is different: it answers normally for its first k searches,
so the cumulative window (anchored at the step's start) never empties once it holds those early answers - instead a
SEPARATE, short, sliding 10 s window (`HANG_WINDOW_S`) is checked every look; once that window holds fewer than 0.5
searches for 10 s straight (`HANG_GRACE_S`), the candidate is read as having gone silent and rolled back, whether
Prometheus reports that as "no series" or as a real, flat zero (both mean the same thing here - nothing arrived).
Measured on the practice seed: detection took about 45 s end to end at weight 10 % (4 searches/s), for a blast
radius of about 100-120, comfortably under the 150 ceiling.

## Blast radius

Measured from the four practice runs saved under `changes/` (each run's `run.json`), against
`failures ~ c + R x w x q x D`:

| run | behaviour | outcome | measured blast radius | c | w | q | D (s) | predicted |
|---|---|---|---|---|---|---|---|---|
| rc.1 | hang | rolled-back | 0 | 0 | 0 (shadow) | 1 (silent after onset) | 22.3 | 0 |
| rc.2 | honest | promoted | 0 | - | 0.10 -> 0.50 (stepped) | ~0.4 % (kb-index's own floor) | - | 0 (3 candidate 5xx against a 6-failure floor) |
| rc.3 | slow | rolled-back | 1 | 0 | 0 (shadow) | 1 (every mirrored search lands 1.2-2 s late, past the mirror's 300 ms abandon) | 17.3 | 0 |
| rc.4 | errors | rolled-back | 0 | 0 | 0 (shadow) | 0.30-0.60 (R-30's range; moot here) | 12.3 | 0 |

With Stretch 1 declared, `w` is 0 for every bad candidate's whole detection window, not the step's weight: the
shadow routes real users to `svcdesk-stable` through nginx and only *mirrors* a copy to the candidate, so the
`R x w x q x D` term - the cost of reacting slowly at a nonzero user-facing weight - is multiplied by zero for as
long as the shadow phase runs. `c` (the failures the gate needs to see before it decides) also lands on zero for
every bad run here, because none of them ever reaches `MIN_BAD_SAMPLE` worth of *user-visible* failures - the
gate decides entirely from mirrored evidence nobody paid for. That is why all three bad runs measured exactly what
the shadow's own blast-radius ceiling (R-29: at most 5) allows and then some: 0, 1 and 0, not merely under it.

rc.3's single headerless failure is not the candidate: `candidate_answers` and `candidate_5xx` are both 0 in its
`run.json`, so that one request failed during the stack's own warm-up or teardown transition (a connection that
landed exactly as a container recreated), not from anything the gate let through - the formula's prediction of 0
still holds for what the release process itself caused.

If I had declared only the Core canary steps (no shadow), the same hang would instead cost about
`R x w x q x D = 40 x 0.10 x 1 x 25` =~ 100 at the first step's weight - still under the 150 ceiling (measured
close to this, ~100-120, before Stretch 1 was added), but an order of magnitude more than the shadow gives it. What
would push a run over the ceiling without the shadow: a first step above 20 % (R-10 forbids it precisely because
`w` multiplies the whole term), a detection window that does not fit inside the step (trap 4 - D grows instead of
staying bounded), or a gate that looks less often (a larger `interval` directly inflates D). The honest run's own
blast radius (0, with 3 candidate 5xx against kb-index's own predicted floor of 6) says the floor sits comfortably
under what either gate - canary or shadow - would ever mistake for a real failure.

## Change classification

This release is a standard change. The procedure never varies - start the candidate dark, mirror it in the shadow
before any user search reaches it, step its weight through Caddy, judge it against thresholds that are fixed in
`deploy.config.yaml` before the run starts, promote or roll back - and its risk is bounded on paper before the run
even begins (`c + R x w x q x D`, the Gate section above) and in practice by every run committed under `changes/`.
It is well understood in ITIL 4's sense because it has been exercised, not merely designed: all 16 practice seeds,
and all four candidate behaviours every run. A different plan - a first step above 20 %, a window that does not fit
inside a step, thresholds not yet checked against a measured floor - would make it a normal change until it had the
same practice behind it: RELEASE-SPEC.md's own traps are exactly the ways an undertested gate stops being low-risk.
I would run it as an emergency change only to roll back faster than the gate's own steps allow (R-24 forbids
approval during the run in any case), and then I would give up R-22's weighted canary, which is what keeps the
honest candidate from being judged on too few searches.

Autonomy ladder: starting the candidate (`start_canary`) is closed-loop - a fixed, idempotent action (R-14 allows
only this one way to introduce a candidate) that nobody needs to approve each time. Reading Prometheus is
read-only by definition - it changes nothing. Changing a weight (stepping up, rolling back, promoting) is
closed-loop: the thresholds it acts on were fixed and reviewable before the run (in `deploy.config.yaml`,
R-11), so the decision was effectively pre-approved by writing those numbers down, not improvised mid-run. Nothing
here is approve-then-act, because nobody can approve anything while the script runs (stdin is closed, R-12) - an
approval, if this process had one, would have to exist before the run, which is exactly what a standard change's
pre-authorisation is. Outside a course lab, what I would want a person to approve is not any single run but the
*thresholds themselves* - the SLO, the burn rates, the step plan - on a cadence (after an SLO changes, after a
grading-seed-revealed miss, or periodically), the same way writing `deploy.config.yaml` down for review already
treats them as the one place authorisation belongs.

## Postmortem action

Lab 4's postmortem (`postmortem.md`, the incident of 2026-10-12) found two independent symptoms that both took
several minutes to surface as the paging alert's own signal: `product-catalog`'s error rate climbed to 3.94 % and
`ad`'s p99 latency rose 165x, but the detecting alert (`ShopCheckoutErrors`) only fired once those component-level
faults had already cascaded into a checkout-visible symptom, 214 seconds after onset. Action item ITSM-101 asked for
"a dedicated `product-catalog` error-rate alert (P2) so a product-catalog-only fault (no checkout symptom yet) is
seen before it reaches checkout" - the general principle being that a fault should be caught at its own source, on
its own signal, before it is left to propagate into something a user-facing alert has to notice instead.

Lab 6's canary gate is that same principle, implemented as a release-time control rather than a standing alert: it
reads the *candidate's own* availability and latency SLIs directly off the canary track, at a weight small enough
that the whole user base is never exposed, and it rolls back on that signal alone - never waiting for a service-wide
or checkout-wide symptom to confirm what the candidate's own numbers already show. The commit named in this file's
front matter is the one that introduces that gate's thresholds in `deploy.sh` and `deploy.config.yaml`: the
`AVAIL_THRESHOLD`/`LATENCY_THRESHOLD` arithmetic and the per-step read of the canary's own SLIs are a component-level
check in exactly ITSM-101's sense, just pointed at a release instead of a running alert. Where this implementation
stops short of the action item as written: it is not itself a Prometheus alerting rule that fires in steady state
(ITSM-101's literal ask), and it protects only this release's canary window, not `product-catalog` traffic in
general outside a Lab 6 run - a real fix for ITSM-101 would still need the standing P2 alert the postmortem asked
for, independent of any particular deployment.
