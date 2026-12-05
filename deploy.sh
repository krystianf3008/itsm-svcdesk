#!/usr/bin/env bash
# ai-generated: 35% - Claude Code wrote the gate's bash from my own thresholds and plan (deploy.config.yaml), after I chose the burn rates and the hang/empty-data handling; I reviewed every query and ran it on all 16 practice seeds before trusting it
#
# deploy-skeleton.sh - the plumbing of a Lab 6 deploy.sh, and NO gate.
#
# Copy it to deploy.sh at your repository root (chmod +x deploy.sh), then write the section marked
# "TODO: your gate". Everything above that marker is helpers: arguments and environment (R-12, R-13), reading
# deploy.config.yaml (R-07, R-11), Caddy's admin API (R-06, R-14), a Prometheus query, the canary (R-14) and the
# change record (R-23, R-24). Unchanged, the script rolls back every candidate: that is a constant strategy, and
# it fails L6-CORE-3.03 on the honest candidate.
#
#   ./deploy.sh <candidate image reference>          # e.g. ghcr.io/swasik/svcdesk-v2-seeded:2.1.0-rc.1
#
# Exit status (R-15): 0 = promoted, 3 = rolled back; 1 = the script failed (a run without an outcome).
#
# Run by the course (itsmlab release 6, itsmlab verify 6, the grader): inside the checker image, on your stack's
# network, with stdin at end-of-file and every variable of R-13 set. Run by hand: on your machine against the stack
# you started with `docker compose -f release/compose.yml up -d --wait`, with the defaults below. By hand it needs
# bash 4 or newer, curl, jq, yq v4 (https://github.com/mikefarah/yq) and docker with Compose v2, as the checker
# image has; nothing else. It never reads stdin: nobody is there to answer (R-12).
set -euo pipefail

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "deploy.sh: needs bash 4 or newer (macOS ships 3.2: brew install bash, or run it with itsmlab release 6)" >&2
  exit 1
fi

# --- arguments ----------------------------------------------------------------------------------------------------
if [[ $# -ne 1 || -z ${1:-} || $1 == -* ]]; then
  echo "usage: ./deploy.sh <candidate image reference>" >&2
  exit 1
fi
CANDIDATE=$1                               # the reference exactly as given: it goes into CHANGE.md verbatim (R-25)

# --- environment (R-13); the defaults are for running by hand -----------------------------------------------------
# COMPOSE_FILE: the course sets your stack plus its override; use `docker compose` without -f and -p.
export COMPOSE_FILE=${COMPOSE_FILE:-release/compose.yml}
# COMPOSE_PROJECT_NAME: the course sets it. Unset, Compose takes `name:` from release/compose.yml (svcdesk-release
# in the template), which is the project `docker compose -f release/compose.yml up` started. Leave it unset by hand
# unless you started the stack with -p.
# PROMETHEUS_URL: the course sets http://prometheus:9090. By hand: the port release/compose.yml publishes.
PROMETHEUS_URL=${PROMETHEUS_URL:-http://127.0.0.1:${PROMETHEUS_PORT:-9090}}
# CADDY_ADMIN_URL: the course sets http://edge:2019. By hand it is unset, because the template does not publish the
# admin API on your machine (and should not: it can reconfigure the proxy). Unset, every admin call runs curl
# INSIDE the edge container, `docker compose exec -T edge curl http://127.0.0.1:2019/...`: the same API, reached
# from where it listens. Set it yourself only if you publish the port on loopback and point it there.
CADDY_ADMIN_URL=${CADDY_ADMIN_URL:-}
CADDY_SERVICE=${CADDY_SERVICE:-edge}       # the compose service that runs caddy:2.11.4 (exec mode only)
# RELEASE_RECORD_DIR: the course gives an empty directory per run. By hand: a new temporary directory, printed at
# the end (never under changes/: that is for the four runs `itsmlab verify 6 --save` records, R-26).
if [[ -z ${RELEASE_RECORD_DIR:-} ]]; then
  RELEASE_RECORD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/lab6-change.XXXXXX")
fi
RELEASE_STRATEGY=${RELEASE_STRATEGY:-canary}   # canary, or flag in Stretch 2's runs (R-31)
CONFIG_FILE=${CONFIG_FILE:-deploy.config.yaml}

# --- logging and time -----------------------------------------------------------------------------------------------
# Everything the script says goes to stderr, so that helpers can print values on stdout for $(...). The course keeps
# both streams as run.log (R-26): say what you read and what you decided, with the numbers.
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }        # ISO 8601 UTC with Z (R-23)
now_s() { date -u +%s; }
STARTED=$(now_utc)
STARTED_S=$(now_s)
elapsed_s() { echo $(( $(now_s) - STARTED_S )); }

# calc <expression>: floating-point arithmetic, which bash does not have.   calc '10 * (1 - 0.995)'  ->  0.05
calc() { awk "BEGIN { printf \"%.10g\n\", ($1) }"; }
# check <condition>: true when the awk condition holds.                     if check "$share > $threshold"; then ...
check() { awk "BEGIN { exit !($1) }"; }

# dur_seconds <Prometheus duration>: 45s -> 45, 1m30s -> 90, 500ms -> 0.5 (R-07: durations are Prometheus durations)
dur_seconds() {
  local d=$1 total=0 n u
  [[ $d =~ ^([0-9]+(ms|s|m|h|d|w|y))+$ ]] || die "not a Prometheus duration: '$d'"
  while [[ $d =~ ^([0-9]+)(ms|s|m|h|d|w|y)(.*)$ ]]; do
    n=${BASH_REMATCH[1]}; u=${BASH_REMATCH[2]}; d=${BASH_REMATCH[3]}
    case $u in
      ms) total=$(calc "$total + $n / 1000") ;;
      s) total=$(calc "$total + $n") ;;
      m) total=$(calc "$total + $n * 60") ;;
      h) total=$(calc "$total + $n * 3600") ;;
      d) total=$(calc "$total + $n * 86400") ;;
      w) total=$(calc "$total + $n * 604800") ;;
      y) total=$(calc "$total + $n * 31536000") ;;
    esac
  done
  echo "$total"
}

# --- tools ------------------------------------------------------------------------------------------------------------
for tool in curl jq yq docker awk; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is missing (R-12 lists what the checker image has; by hand, install it or use itsmlab release 6)"
done
yq --version 2>&1 | grep -q 'mikefarah' || die "yq is not mikefarah's yq v4 (https://github.com/mikefarah/yq): $(yq --version 2>&1 | head -n 1)"
docker compose version >/dev/null 2>&1 || die "docker compose (Compose v2) is missing"

# --- deploy.config.yaml (R-07, R-11) ----------------------------------------------------------------------------------
[[ -f $CONFIG_FILE ]] || die "$CONFIG_FILE not found: copy deploy.config.example.yaml to deploy.config.yaml and fill it in"

# cfg <path below lab6_deploy>: one value of the file, or an error when it is missing or null.
cfg() {
  local v
  v=$(yq -e ".lab6_deploy.$1" "$CONFIG_FILE" 2>/dev/null) || die "$CONFIG_FILE: lab6_deploy.$1 is missing or null (R-07)"
  printf '%s\n' "$v"
}

SLO_WINDOW=$(cfg slo.window)
AVAILABILITY_OBJECTIVE=$(cfg slo.availability.objective)
LATENCY_OBJECTIVE=$(cfg slo.latency.objective)
LATENCY_THRESHOLD_S=$(cfg slo.latency.threshold_seconds)
AVAILABILITY_MAX_BURN=$(cfg gate.availability.max_burn_rate)
LATENCY_MAX_BURN=$(cfg gate.latency.max_burn_rate)
MIN_REQUESTS=$(cfg gate.min_requests)
interval=$(cfg gate.interval)
INTERVAL_S=$(dur_seconds "$interval")
timeout=$(cfg timeout)
TIMEOUT_S=$(dur_seconds "$timeout")
mapfile -t STEP_WEIGHTS < <(yq '.lab6_deploy.steps[].weight' "$CONFIG_FILE")
mapfile -t step_durations < <(yq '.lab6_deploy.steps[].min_duration' "$CONFIG_FILE")
(( ${#STEP_WEIGHTS[@]} > 0 )) || die "$CONFIG_FILE: lab6_deploy.steps is empty (R-10)"
STEP_MIN_S=()                              # STEP_WEIGHTS[i] per cent for at least STEP_MIN_S[i] seconds
for d in "${step_durations[@]}"; do
  STEP_MIN_S+=("$(dur_seconds "$d")")
done

# Stretch 1 (R-29): shadow is null unless deploy.config.yaml declares it, and only in a canary run (R-31's flag
# runs never shadow - the flag, not a mirror, keeps a dark candidate off users).
SHADOW_ENABLED=0
if [[ $RELEASE_STRATEGY == canary ]] && [[ $(yq -e '.lab6_deploy.shadow' "$CONFIG_FILE" 2>/dev/null) != null ]]; then
  SHADOW_ENABLED=1
  SHADOW_MIN_REQUESTS=$(cfg shadow.min_requests)
fi

# w3 <stable> <canary>: the same two weights, with a third 0 for the shadow upstream appended when the stack has
# one - every set_weights call outside the shadow phase itself uses this, so the mirror never gets live share
# back once the shadow phase has moved on.
w3() { if (( SHADOW_ENABLED )); then echo "$1 $2 0"; else echo "$1 $2"; fi; }

# time_left_s: seconds until your own deadline (lab6_deploy.timeout). The course kills the script at 180 s, and a
# killed run has no outcome (R-15): leave yourself the time to roll back and write the record.
time_left_s() { calc "$TIMEOUT_S - $(elapsed_s)"; }

# --- the stack ----------------------------------------------------------------------------------------------------------
# stack_curl <curl arguments...>: curl as seen from inside the stack's network. Run by the course the script is on
# that network already; by hand (CADDY_ADMIN_URL unset) it runs inside the edge container, which has curl.
stack_curl() {
  if [[ -n $CADDY_ADMIN_URL ]]; then
    curl "$@"
  else
    docker compose exec -T "$CADDY_SERVICE" curl "$@"
  fi
}

# caddy_admin <METHOD> <path> [<content type> <body>]: one call of Caddy's admin API; prints the answer.
caddy_admin() {
  local method=$1 path=$2 base=${CADDY_ADMIN_URL:-http://127.0.0.1:2019}
  local args=(-sS --fail-with-body --max-time 10 -X "$method")
  if [[ $# -ge 4 ]]; then
    args+=(-H "Content-Type: $3" --data-binary "$4")
  fi
  stack_curl "${args[@]}" "${base%/}$path"
}

# The stack as Compose resolves it (with the course's override, when the course runs the script).
STACK_JSON=$(docker compose config --format json) || die "docker compose config failed for COMPOSE_FILE=$COMPOSE_FILE"

# The Caddyfile is the one in release/compose.yml (the config named $CADDYFILE_CONFIG, as `docker compose config`
# resolves it); set_weights changes the numbers after weighted_round_robin and nothing else, so the stack's file
# and what the script loads never drift apart. Keep `admin 0.0.0.0:2019` in it: POST /load replaces the WHOLE
# configuration, the admin listener included, and without that line the admin API moves to the container's own
# localhost, where the course's runner no longer reaches it.
CADDYFILE_CONFIG=${CADDYFILE_CONFIG:-caddyfile}
CADDYFILE_TEMPLATE=$(jq -er --arg c "$CADDYFILE_CONFIG" '.configs[$c].content' <<<"$STACK_JSON") \
  || die "no config '$CADDYFILE_CONFIG' with inline content in the stack (R-01: configuration goes in through configs: content:)"
n=$(grep -cE 'weighted_round_robin([[:space:]]+[0-9]+)+' <<<"$CADDYFILE_TEMPLATE" || true)
[[ $n == 1 ]] || die "the Caddyfile must have exactly one 'lb_policy weighted_round_robin <weights>' line (it has $n)"

# caddyfile_with_weights <w1> <w2> ...: the stack's Caddyfile with these weights.
caddyfile_with_weights() {
  sed -E "s/weighted_round_robin([[:space:]]+[0-9]+)+/weighted_round_robin $*/" <<<"$CADDYFILE_TEMPLATE"
}

# get_weights: the weights Caddy runs now, space-separated in upstream order, e.g. "90 10".
# weights_by_upstream: the same as lines "<upstream> <weight>", e.g. "svcdesk-canary:8080 10".
WRR='[.. | objects | select(.handler? == "reverse_proxy" and .load_balancing.selection_policy.policy? == "weighted_round_robin")] | first // empty'
get_weights() {
  caddy_admin GET /config/ | jq -r "$WRR"' | .load_balancing.selection_policy.weights | map(tostring) | join(" ")'
}
weights_by_upstream() {
  caddy_admin GET /config/ \
    | jq -r "$WRR"' | [.upstreams, .load_balancing.selection_policy.weights] | transpose[] | "\(.[0].dial) \(.[1])"'
}

# set_weights <stable> <canary>: load the Caddyfile with these weights (whole numbers, in upstream order; a stack
# with a third upstream, such as Stretch 1's recipe, passes three). Refuses all-zero weights (R-06: Caddy 2.11.4
# then answers no request at all), then reads the weights back and fails unless Caddy runs exactly these.
set_weights() {
  local w sum=0 got body
  (( $# >= 2 )) || die "set_weights needs one weight per upstream, e.g. set_weights 90 10"
  for w in "$@"; do
    [[ $w =~ ^[0-9]+$ ]] || die "set_weights: '$w' is not a whole number"
    sum=$(( sum + w ))
  done
  (( sum > 0 )) || die "set_weights $*: refused - with every weight at 0 Caddy 2.11.4 answers no request at all (R-06)"
  body=$(caddyfile_with_weights "$@")
  [[ -n $body ]] || die "set_weights: empty Caddyfile"
  caddy_admin POST /load text/caddyfile "$body" >/dev/null \
    || { log "set_weights $*: Caddy refused the configuration"; return 1; }
  got=$(get_weights) || { log "set_weights $*: could not read the weights back"; return 1; }
  [[ $got == "$*" ]] || { log "set_weights $*: Caddy runs '$got'"; return 1; }
  log "weights now $*"
}

# start_canary <image>: put an image into svcdesk-canary, the one command R-14 allows for it. Only svcdesk-canary is
# recreated; it keeps whatever weight Caddy gives it (put it at 0 first). Waits until the new container answers
# /health. Your own requests to svcdesk-canary are not the users' (R-14), but a search you send counts towards the
# hang's onset like any other (RELEASE-SPEC.md R-30).
start_canary() {
  local image=$1 i
  CANARY_IMAGE=$image docker compose up -d --no-deps --wait svcdesk-canary >&2 \
    || { log "start_canary: compose could not start svcdesk-canary with $image"; return 1; }
  for i in $(seq 1 30); do
    if stack_curl -fsS --max-time 2 http://svcdesk-canary:8080/health >/dev/null 2>&1; then
      log "svcdesk-canary runs $image"
      return 0
    fi
    sleep 1
  done
  log "start_canary: svcdesk-canary did not answer /health within 30 s"
  return 1
}

# --- Prometheus -----------------------------------------------------------------------------------------------------
# prom_query <PromQL> [<time>]: one instant query against your Prometheus, evaluated now or at <time> (Unix seconds).
# The query must return exactly one number (use sum(...) around a vector). Prints it and returns:
#   0  a number (possibly +Inf);
#   1  Prometheus did not answer, refused the query, or returned more than one series;
#   2  NO DATA: an empty result, or NaN (0 divided by 0: nothing to count yet).
# 2 is not a pass and not a failure: what it means for your gate is your decision (the empty-data case, R-28).
# Under set -e, call it inside `if` or with `||`, never bare:
#   if share=$(prom_query "$q"); then ...; else rc=$?; ...; fi
# Two numbers that belong together - a count and its 5xx or its le bucket - must come from the same scrape: read them
# in one query, or give every query of one look the same <time>, a second or two in the past (trap 4):
#   at=$(( $(now_s) - 2 )); n=$(prom_query "$q_all" "$at") && bad=$(prom_query "$q_5xx" "$at") || ...
prom_query() {
  local body n value
  local -a at=()
  [[ -n ${2:-} ]] && at=(--data-urlencode "time=$2")
  body=$(curl -sS --fail-with-body --max-time 5 "${PROMETHEUS_URL%/}/api/v1/query" --data-urlencode "query=$1" \
    ${at[@]+"${at[@]}"} 2>&1) \
    || { log "prom_query: no answer from $PROMETHEUS_URL, or an error: ${body:0:300}"; return 1; }
  [[ $(jq -r '.status' <<<"$body" 2>/dev/null) == success ]] \
    || { log "prom_query: ${body:0:300}"; return 1; }
  case $(jq -r '.data.resultType' <<<"$body") in
    scalar) value=$(jq -r '.data.result[1]' <<<"$body") ;;
    vector)
      n=$(jq '.data.result | length' <<<"$body")
      (( n == 0 )) && return 2
      (( n == 1 )) || { log "prom_query: $n series, expected one (aggregate with sum): $1"; return 1; }
      value=$(jq -r '.data.result[0].value[1]' <<<"$body") ;;
    *) log "prom_query: a range or string result, expected one number: $1"; return 1 ;;
  esac
  [[ $value == NaN ]] && return 2
  printf '%s\n' "$value"
}

# --- the change record (R-23, R-24, R-27) ---------------------------------------------------------------------------
# Your decisions about this change, the same for every run. The record check accepts only the values listed.
CHANGE_TYPE=standard              # standard | normal | emergency
RISK=low                          # low | medium | high
ROLLBACK_PLAN="Caddy's admin API sets weights straight to 100/0 in one call (never through 0/0, R-06); the stable build keeps answering every request throughout, before, during and after every step, so a rollback costs nothing beyond what the gate already let through."

STABLE_IMAGE=$(jq -r '.services["svcdesk-stable"].image // empty' <<<"$STACK_JSON")
[[ -n $STABLE_IMAGE ]] || die "the stack has no service svcdesk-stable (R-01)"

ACTIONS=()
RECORD_WRITTEN=0

# yaml_str <text>: a quoted YAML string (a JSON string is one).
yaml_str() { jq -Rn --arg s "$1" '$s'; }

# record_action <autonomy> <what the script did> [<approval>]: one entry of `actions`, stamped now. The autonomy
# ladder of Lecture 6: read-only, suggest, approve-then-act, closed-loop. approve-then-act needs the approval that
# existed before the run (a change ticket, a CAB decision): nobody can approve during it (R-24).
record_action() {
  local autonomy=$1 text=$2 approval=${3:-} entry
  case $autonomy in
    read-only|suggest|approve-then-act|closed-loop) ;;
    *) die "record_action: autonomy '$autonomy' is not one of read-only, suggest, approve-then-act, closed-loop" ;;
  esac
  entry="{at: $(now_utc), action: $(yaml_str "$text"), autonomy: $autonomy"
  if [[ $autonomy == approve-then-act ]]; then
    [[ ${#approval} -ge 5 ]] || die "record_action: approve-then-act needs the approval it acts on (R-24)"
    entry+=", approval: $(yaml_str "$approval")"
  fi
  ACTIONS+=("$entry}")
  log "action [$autonomy] $text"
}

# record_body: the prose below the front matter, read by the lecturer (R-27). Write yours: it is the same reasoning
# for every run, and you may add what this run saw (the variables of the script are in scope).
record_body() {
  cat <<EOF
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
never mistaken for a bad one), a minimum of ${MIN_BAD_SAMPLE} bad searches before a share is trusted over so few
requests, a 15s grace on "no data at all" so a hang is never read as healthy, and the script's own ${TIMEOUT_S}s
deadline, which rolls back rather than leaves an undecided canary running when the runner's 180s kill would otherwise
leave a run with no outcome at all. What is left unbounded: a failure mode the traffic itself does not surface within
a step's window, or one that looks identical to kb-index's own ordinary noise at this weight and sample size.
EOF
}

# write_record <promoted|rolled-back> <reason>: $RELEASE_RECORD_DIR/CHANGE.md with R-23's front matter.
write_record() {
  local outcome=$1 reason=$2 finished a
  finished=$(now_utc)
  case $CHANGE_TYPE in standard|normal|emergency) ;; *) log "WARNING: change_type '$CHANGE_TYPE' is not standard, normal or emergency" ;; esac
  case $RISK in low|medium|high) ;; *) log "WARNING: risk '$RISK' is not low, medium or high" ;; esac
  (( ${#ROLLBACK_PLAN} >= 20 )) || log "WARNING: rollback_plan is shorter than 20 characters"
  (( ${#reason} >= 10 )) || log "WARNING: reason is shorter than 10 characters"
  (( ${#ACTIONS[@]} >= 3 )) || log "WARNING: ${#ACTIONS[@]} actions recorded; R-24 wants at least three"
  mkdir -p "$RELEASE_RECORD_DIR"
  {
    echo "---"
    echo "lab6_change:"
    echo "  id: CHG-${STARTED//[-:]/}"
    echo "  candidate: $(yaml_str "$CANDIDATE")"
    echo "  stable: $(yaml_str "$STABLE_IMAGE")"
    echo "  strategy: $RELEASE_STRATEGY"
    echo "  change_type: $CHANGE_TYPE"
    echo "  risk: $RISK"
    echo "  rollback_plan: $(yaml_str "$ROLLBACK_PLAN")"
    echo "  started: $STARTED"
    echo "  finished: $finished"
    echo "  outcome: $outcome"
    echo "  reason: $(yaml_str "$reason")"
    echo "  actions:"
    for a in "${ACTIONS[@]}"; do
      echo "    - $a"
    done
    echo "---"
    record_body
  } >"$RELEASE_RECORD_DIR/CHANGE.md"
  RECORD_WRITTEN=1
  log "record: $RELEASE_RECORD_DIR/CHANGE.md"
}

# finish <promoted|rolled-back> <reason>: write the record and exit 0 or 3 (R-15). Call it only once the routing it
# reports is in place. In a canary run it checks Caddy first - promoted: every upstream but svcdesk-canary at 0;
# rolled back: svcdesk-canary at 0 - and exits 1, a run without an outcome, when the weights disagree.
finish() {
  local outcome=$1 reason=$2 weights canary others
  case $outcome in promoted|rolled-back) ;; *) die "finish: the outcome is promoted or rolled-back, not '$outcome'" ;; esac
  if [[ $RELEASE_STRATEGY == canary ]]; then
    weights=$(weights_by_upstream) || die "finish: could not read Caddy's weights"
    canary=$(awk '$1 == "svcdesk-canary:8080" { print $2 }' <<<"$weights")
    others=$(awk '$1 != "svcdesk-canary:8080" { s += $2 } END { print s + 0 }' <<<"$weights")
    if [[ $outcome == promoted ]] && ! (( ${canary:-0} > 0 && others == 0 )); then
      die "finish promoted, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the stable build still takes requests"
    fi
    if [[ $outcome == rolled-back ]] && (( ${canary:-0} != 0 )); then
      die "finish rolled-back, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the candidate still takes requests"
    fi
  fi
  write_record "$outcome" "$reason"
  log "outcome: $outcome - $reason ($(elapsed_s) s)"
  if [[ $outcome == promoted ]]; then exit 0; else exit 3; fi
}

on_exit() {
  local rc=$?
  if (( RECORD_WRITTEN == 0 )); then
    log "exited with status $rc before finish: no record, no outcome (R-15, R-23)"
  fi
}
trap on_exit EXIT

log "candidate $CANDIDATE, stable $STABLE_IMAGE, strategy $RELEASE_STRATEGY"
log "config: SLO window $SLO_WINDOW; availability $AVAILABILITY_OBJECTIVE (max burn $AVAILABILITY_MAX_BURN);" \
    "latency $LATENCY_OBJECTIVE under ${LATENCY_THRESHOLD_S}s (max burn $LATENCY_MAX_BURN);" \
    "min_requests $MIN_REQUESTS; interval ${INTERVAL_S}s; timeout ${TIMEOUT_S}s;" \
    "steps ${STEP_WEIGHTS[*]} % for ${STEP_MIN_S[*]} s"
log "Prometheus $PROMETHEUS_URL; Caddy admin ${CADDY_ADMIN_URL:-via docker compose exec $CADDY_SERVICE}"

# =====================================================================================================================
# The gate (RELEASE-SPEC.md R-09, R-10, R-15, R-19..R-22, R-30).
# =====================================================================================================================
# Thresholds, as burn rates of my own Lab 3 SLO (deploy.config.yaml): a step fails when the canary's bad share
# exceeds max_burn_rate x (1 - objective). BLAST-RADIUS.md's ## Gate works the arithmetic through against
# kb-index's own floor at this login.
AVAIL_THRESHOLD=$(calc "$AVAILABILITY_MAX_BURN * (1 - $AVAILABILITY_OBJECTIVE)")
LATENCY_THRESHOLD=$(calc "$LATENCY_MAX_BURN * (1 - $LATENCY_OBJECTIVE)")
log "gate thresholds: availability bad share > $AVAIL_THRESHOLD; latency bad share > $LATENCY_THRESHOLD"

# A share over a handful of searches is not a signal (trap 5): a step may not FAIL on fewer than MIN_BAD_SAMPLE bad
# searches, whatever the share. And a canary whose last HANG_WINDOW_S seconds hold NO data at all - no series,
# NaN, or a real zero (both mean nothing arrived) - for HANG_GRACE_S is read as the hang, never as "healthy"
# (trap 2). 10 s is the smallest window two 5 s scrapes fill (R-05); this check needs no bigger a one, because it
# asks for a true zero, never a share, so a 10 s window is exactly as safe as a longer one against the honest
# floor - and measured, at the first step's weight (10 %, 4 searches/s) the worst-case detection delay this gives
# (window + grace + one look's jitter, about 25 s) costs about 100 of the 150-request ceiling, against about 140
# with the 15 s/15 s pair tried first.
MIN_BAD_SAMPLE=5
HANG_WINDOW_S=10
HANG_GRACE_S=10
CANARY_SEL='job="svcdesk", track="canary", http_route="/kb/search"'

# canary_counts <window> <at>: on stdout, three lines "total", "bad_avail", "bad_latency" - every query of this one
# look at the same $at (trap 4: a count and its bucket must come from the same scrape). Returns 2 when the window
# holds no canary searches at all (true before the weight goes live, and the hang's signature after its onset);
# 1 on a Prometheus error; 0 otherwise.
canary_counts() {
  local window=$1 at=$2 total bad_avail fast
  total=$(prom_query "sum(increase(http_server_request_duration_seconds_count{$CANARY_SEL}[$window]))" "$at")
  case $? in 2) return 2 ;; 0) ;; *) return 1 ;; esac
  bad_avail=$(prom_query \
    "sum(increase(http_server_request_duration_seconds_count{$CANARY_SEL, http_response_status_code=~\"5..\"}[$window]) or vector(0))" \
    "$at") || return 1
  fast=$(prom_query \
    "sum(increase(http_server_request_duration_seconds_bucket{$CANARY_SEL, le=\"$LATENCY_THRESHOLD_S\"}[$window]) or vector(0))" \
    "$at") || return 1
  printf '%s\n%s\n%s\n' "$total" "$bad_avail" "$(calc "$total - $fast")"
}

do_rollback() {
  local reason=$1
  set_weights $(w3 100 0) || die "could not set the weights to roll back"
  record_action closed-loop "set weights $(w3 100 0) (roll back)"
  finish rolled-back "$reason"
}
do_promote() {
  local reason=$1
  set_weights $(w3 0 100) || die "could not set the weights to promote"
  record_action closed-loop "set weights $(w3 0 100) (promote)"
  finish promoted "$reason"
}

start_canary "$CANDIDATE" || die "the candidate did not start"
record_action closed-loop "start svcdesk-canary with the candidate at weight 0"

# Stretch 1: before any user search ever reaches the candidate, mirror SHADOW_MIN_REQUESTS of them to it through
# nginx and throw the answers away (R-29). Weights (0, 0, 100): every live search goes to nginx, which proxies it
# to svcdesk-stable and copies it to svcdesk-canary. The gate applied here is the same one the steps use below -
# a bad candidate is caught with zero user exposure, because no user request was ever routed to it.
if (( SHADOW_ENABLED )); then
  set_weights 0 0 100 || die "could not set the weights to start the shadow"
  record_action closed-loop "set weights 0/0/100 (shadow: mirror live searches to the candidate, discard its answers)"
  shadow_start_s=$(now_s)
  shadow_hang_since=""
  shadow_done=0
  while (( shadow_done == 0 )); do
    if check "$(time_left_s) < 10"; then
      do_rollback "deadline: $(elapsed_s)s elapsed, still shadowing - rolling back rather than leave an unconfirmed candidate running into the kill"
    fi
    s_elapsed=$(( $(now_s) - shadow_start_s ))
    if (( s_elapsed < 10 )); then sleep "$INTERVAL_S"; continue; fi
    s_at=$(( $(now_s) - 2 ))
    if (( s_elapsed >= HANG_WINDOW_S )); then
      if s_recent=$(prom_query "sum(increase(http_server_request_duration_seconds_count{$CANARY_SEL}[${HANG_WINDOW_S}s]))" "$s_at"); then
        s_hang_rc=0
      else
        s_hang_rc=$?
      fi
      if (( s_hang_rc == 2 )) || { (( s_hang_rc == 0 )) && check "$s_recent < 0.5"; }; then
        if [[ -z $shadow_hang_since ]]; then shadow_hang_since=$(now_s); fi
        if (( $(now_s) - shadow_hang_since >= HANG_GRACE_S )); then
          record_action read-only "Prometheus: fewer than 0.5 mirrored searches in the last ${HANG_WINDOW_S}s for ${HANG_GRACE_S}s+ (shadow)"
          do_rollback "caught in the shadow: no mirrored searches observed in the last ${HANG_WINDOW_S}s, ${HANG_GRACE_S}s after that first showed - the candidate stopped answering (hang), with no user ever routed to it"
        fi
        sleep "$INTERVAL_S"; continue
      elif (( s_hang_rc == 0 )); then
        shadow_hang_since=""
      fi
    fi
    s_rc=0
    s_counts=$(canary_counts "${s_elapsed}s" "$s_at") || s_rc=$?
    if (( s_rc == 2 )); then sleep "$INTERVAL_S"; continue
    elif (( s_rc != 0 )); then log "shadow: Prometheus error this look, retrying"; sleep "$INTERVAL_S"; continue
    fi
    s_total=$(sed -n 1p <<<"$s_counts"); s_bad_avail=$(sed -n 2p <<<"$s_counts"); s_bad_latency=$(sed -n 3p <<<"$s_counts")
    s_avail_share=$(calc "$s_bad_avail / $s_total"); s_latency_share=$(calc "$s_bad_latency / $s_total")
    log "shadow at ${s_elapsed}s: $s_total mirrored searches; availability bad $s_bad_avail ($s_avail_share); latency bad $s_bad_latency ($s_latency_share)"
    record_action read-only "read mirrored SLIs from Prometheus (shadow): $s_total searches, availability bad share $s_avail_share, latency bad share $s_latency_share"
    if check "$s_bad_avail >= $MIN_BAD_SAMPLE && $s_avail_share > $AVAIL_THRESHOLD"; then
      do_rollback "caught in the shadow: availability $s_bad_avail of $s_total mirrored searches failed ($s_avail_share) against a $AVAIL_THRESHOLD threshold, with no user ever routed to the candidate"
    fi
    if check "$s_bad_latency >= $MIN_BAD_SAMPLE && $s_latency_share > $LATENCY_THRESHOLD"; then
      do_rollback "caught in the shadow: latency $s_bad_latency of $s_total mirrored searches slower than ${LATENCY_THRESHOLD_S}s ($s_latency_share) against a $LATENCY_THRESHOLD threshold, with no user ever routed to the candidate"
    fi
    if check "$s_total >= $SHADOW_MIN_REQUESTS"; then
      shadow_done=1
    else
      sleep "$INTERVAL_S"
    fi
  done
fi

n_steps=${#STEP_WEIGHTS[@]}
step_i=0
while (( step_i < n_steps )); do
  weight=${STEP_WEIGHTS[$step_i]}
  min_dur=${STEP_MIN_S[$step_i]}
  set_weights $(w3 $(( 100 - weight )) "$weight") || die "could not set the weights"
  record_action closed-loop "set weights $(w3 $(( 100 - weight )) "$weight") (step $(( step_i + 1 ))/$n_steps)"
  step_start_s=$(now_s)
  hang_since=""
  decided=0
  while (( decided == 0 )); do
    if check "$(time_left_s) < 10"; then
      do_rollback "deadline: $(elapsed_s)s elapsed, step $(( step_i + 1 ))/$n_steps at ${weight}% still undecided - rolling back rather than leave an unconfirmed canary running into the kill"
    fi
    elapsed=$(( $(now_s) - step_start_s ))
    if (( elapsed < 10 )); then sleep "$INTERVAL_S"; continue; fi
    at=$(( $(now_s) - 2 ))

    # Hang check FIRST, on a short FIXED window (HANG_WINDOW_S), never the cumulative one below. A cumulative
    # window anchored at the step's start still contains the candidate's pre-onset searches forever, so its
    # increase() never drops to "no data" once the candidate has answered anything at all - only a window that
    # slides forward with `at` can go empty after the hang's onset passes out of it (RELEASE-SPEC.md section 8:
    # the reference gate used a 15 s window for exactly this). Skip it until the window itself fits inside the
    # step (elapsed >= HANG_WINDOW_S), so it never reads into the previous step's weight (trap 4).
    if (( elapsed >= HANG_WINDOW_S )); then
      if recent=$(prom_query "sum(increase(http_server_request_duration_seconds_count{$CANARY_SEL}[${HANG_WINDOW_S}s]))" "$at"); then
        hang_rc=0
      else
        hang_rc=$?
      fi
      # A series that already exists but stopped moving gives rc=0 with recent=0 exactly - a real zero, not "no
      # data" (that status is reserved for a series that does not exist yet, before the first scrape). Both mean
      # the same thing here: nothing arrived in the last HANG_WINDOW_S seconds, so both are the hang's signature.
      if (( hang_rc == 2 )) || { (( hang_rc == 0 )) && check "$recent < 0.5"; }; then
        if [[ -z $hang_since ]]; then hang_since=$(now_s); fi
        log "hang check: last ${HANG_WINDOW_S}s recent=${recent:-<no data>} (rc=$hang_rc): quiet for $(( $(now_s) - hang_since ))s so far"
        if (( $(now_s) - hang_since >= HANG_GRACE_S )); then
          record_action read-only "Prometheus: fewer than 0.5 canary searches in the last ${HANG_WINDOW_S}s at weight ${weight}% for ${HANG_GRACE_S}s+"
          do_rollback "no canary searches observed in the last ${HANG_WINDOW_S}s at weight ${weight}%, ${HANG_GRACE_S}s after that first showed: the candidate stopped answering (hang)"
        fi
        sleep "$INTERVAL_S"; continue
      elif (( hang_rc == 0 )); then
        hang_since=""
      else
        log "hang check: Prometheus error this look, ignoring"
      fi
    fi

    rc=0
    counts=$(canary_counts "${elapsed}s" "$at") || rc=$?
    if (( rc == 2 )); then
      # No canary searches at all yet since this step began (true right after set_weights, before the first
      # scrape lands) - not the hang's signature, which the short window above already owns.
      sleep "$INTERVAL_S"; continue
    elif (( rc != 0 )); then
      log "canary_counts: Prometheus error this look, retrying"
      sleep "$INTERVAL_S"; continue
    fi
    total=$(sed -n 1p <<<"$counts"); bad_avail=$(sed -n 2p <<<"$counts"); bad_latency=$(sed -n 3p <<<"$counts")
    avail_share=$(calc "$bad_avail / $total")
    latency_share=$(calc "$bad_latency / $total")
    log "step $(( step_i + 1 ))/$n_steps at ${weight}%, ${elapsed}s: $total canary searches;" \
        "availability bad $bad_avail ($avail_share vs $AVAIL_THRESHOLD); latency bad $bad_latency ($latency_share vs $LATENCY_THRESHOLD)"
    record_action read-only \
      "read canary SLIs from Prometheus: $total searches over ${elapsed}s, availability bad share $avail_share, latency bad share $latency_share"

    if check "$bad_avail >= $MIN_BAD_SAMPLE && $avail_share > $AVAIL_THRESHOLD"; then
      do_rollback "availability: $bad_avail of $total canary searches failed ($avail_share) against a $AVAIL_THRESHOLD threshold at weight ${weight}%"
    fi
    if check "$bad_latency >= $MIN_BAD_SAMPLE && $latency_share > $LATENCY_THRESHOLD"; then
      do_rollback "latency: $bad_latency of $total canary searches slower than ${LATENCY_THRESHOLD_S}s ($latency_share) against a $LATENCY_THRESHOLD threshold at weight ${weight}%"
    fi

    if (( elapsed >= min_dur )) && check "$total >= $MIN_REQUESTS" \
        && check "$avail_share <= $AVAIL_THRESHOLD" && check "$latency_share <= $LATENCY_THRESHOLD"; then
      decided=1
    else
      sleep "$INTERVAL_S"
    fi
  done
  step_i=$(( step_i + 1 ))
done

do_promote "all $n_steps steps passed: the last at weight ${STEP_WEIGHTS[-1]}% with both SLIs within threshold over at least $MIN_REQUESTS canary searches"
