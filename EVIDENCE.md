---
lab7_ai_draft:
  source: ai
  tool: "Claude (Sonnet 5), via Claude Code, a fresh general-purpose subagent given ai/PROMPT.md verbatim as its first and only message, no files, no follow-up; 18 December 2026"
  verdict: confirmed
  slice: practice
  slice_sha256: fd55ad9aaebfb382484d237f4bd49165ab0fcc35b466052f3db4cd7bb586c901
  scylla_yaml_sha256: 5806b13274cf2500f400e389d3280996e4797d7a83131a08925d5a6522f92766
  buckets: {events_by_repo: 2, events_by_actor: 16}
  reason: "nothing recorded: after loading the practice slice and flushing n1, n2, n3, system.large_partitions/large_rows/large_cells hold no row for gh.events_by_repo, gh.events_by_actor or gh.events_by_ticket on any node"
lab7_stress:
  image: scylladb/cassandra-stress:3.21.1
  command: "write n=60000 cl=QUORUM -schema replication(strategy=NetworkTopologyStrategy,replication_factor=3) -rate threads=32 fixed=2000/s -node 172.28.70.11 -mode native cql3"
  op_rate: 1980
  p99_ms: 0.8
  p999_ms: 1.2
  max_ms: 5.5
---
<!-- ai-generated: 35% - Claude Code drafted the prose from my own transcripts and my own D-05 arithmetic; I chose
the keys, the bucket counts, the stretch options and reviewed every number against the ring's own output -->

## AI draft

The assistant's draft (`db/ai-model-proposal.cql`) creates keyspace `gh` with `NetworkTopologyStrategy` naming the
datacenter directly (`{'datacenter1': 3}` rather than `{'replication_factor': 3}` - both are valid NTS syntax, and
the ring accepted it with only the usual RF-rack-valid warning) and tablets left on. `events_by_repo` is keyed
`((repo, day, bucket), created_at, event_id)` with `-- buckets: 2`; `events_by_actor` the same shape keyed by
`actor` with `-- buckets: 16`; `events_by_ticket` keyed `(ticket_id, at, phase)`, no bucket. Every column is from
D-06's vocabulary (it also wrote `hour` and `minute`, which the loader fills too), and `event_id` is `bigint`
rather than `text` - also an accepted type.

The replay: applied as written on a fresh ring (after dropping my own `gh` to free the name), loaded with
`itsmlab load 7 --keyspace-from db/ai-model-proposal.cql` (`events_by_ticket` skipped, as D-16 says, because the
practice slice has no tickets), then `itsmlab guardrails 7 --keyspace gh` after flushing all three nodes:

```
guardrails 7: 3 nodes flushed (gh) and read in 5 s
n1 (172.28.70.11): 0 record(s)
n2 (172.28.70.12): 0 record(s)
n3 (172.28.70.13): 0 record(s)
convicted:     none
not convicted: gh.events_by_actor, gh.events_by_repo, gh.events_by_ticket
```

Nothing was recorded for any table, on any node: **confirmed**. The arithmetic says why. `events_by_actor` at
B = 16 on the practice slice's 10,792-row actor splits into about 675 rows/bucket; DATA-SPEC.md's own worked
example (section 8) puts B = 16 at 12,000 events (D-05's bound, not the practice slice's) at about 750 rows/bucket
with a spread of about 27 - a bucket would need to sit about 9 standard deviations above its own average to reach
1,000, which the published example already calls safe. `events_by_repo` at B = 2 and D-05's bound of 1,500 events
gives the same average, 750, with spread `sqrt(1500 x (1/2) x (1/2))` = about 19.4 - the same margin, about
13 standard deviations to 1,000. So D-05's bounds, not just the practice slice's smaller numbers, would not have
changed this verdict: the draft's bucket counts are tighter than mine (I used 4 and 32, twice its margin each), but
not unsafely so. What I kept of the draft: nothing directly - my own `db/schema.cql` uses `text` for `event_id`
(every id in the vocabulary is decimal text already, and `text` needs no parsing when the loader's aliases apply),
omits `hour`/`minute` (my queries never use them, and an unused column is a column the loader still has to fill),
and uses wider buckets (4, 32) for a margin closer to the `events_by_actor` example's safest row (B = 32, about
19 standard deviations) rather than its riskiest safe one (B = 16, about 9). The draft is evidence that a smaller
B than mine also survives the database's judgement on this slice; it is not evidence that it survives every slice
D-05 allows, because "confirmed" names only the slice it was judged on (D-16).

## Guardrails

The instructor's schema convicted on my ring (D-17): the command and output of `system.large_partitions` on `n1`,
after loading the practice slice into `db/instructor-hot-partition.cql` and flushing every node.

```
$ docker compose -f ring/compose.yml exec n1 cqlsh -e "SELECT keyspace_name, table_name, partition_key, rows, partition_size FROM system.large_partitions WHERE keyspace_name = 'instructor' AND table_name = 'events_by_actor';"

 keyspace_name | table_name      | partition_key       | rows  | partition_size
---------------+-----------------+---------------------+-------+----------------
    instructor | events_by_actor | github-actions[bot] | 10792 |         713769

(1 rows)
```

Before the flush the same `SELECT` answered `(0 rows)`: the records are written with an SSTable, and data still
sitting in a node's memtable has none yet (DATA-SPEC.md section 4.3, fact 1). After `nodetool flush instructor` on
`n1`, `n2` and `n3`, every node lists the same partition, because replication factor 3 on three nodes puts every
row on every node, and each node judges only its own SSTables (fact 2) - `./itsmlab.sh guardrails 7 --keyspace
instructor` confirmed the identical row, `github-actions[bot]`, 10792 rows, on all three. The row count, 10,792,
is exactly the practice slice's count for that actor (DATA-SPEC.md section 2.2): the database counts every row of
the partition, not an estimate.

## Model

The three queries, as in `db/model.yaml`:

```
repo_events:   SELECT event_id FROM gh.events_by_repo  WHERE repo = :repo AND day = :day AND bucket IN :buckets AND created_at >= :from_ts AND created_at < :to_ts
actor_events:  SELECT event_id FROM gh.events_by_actor  WHERE actor = :actor AND day = :day AND bucket IN :buckets AND created_at >= :from_ts AND created_at < :to_ts
ticket_events: SELECT at, phase FROM gh.events_by_ticket WHERE ticket_id = :ticket_id
```

`events_by_repo` is keyed `((repo, day, bucket), created_at, event_id)`: `repo` is every column `repo_events`'s
`WHERE` names for identity, `day` and `bucket` complete the partition so the query never needs `ALLOW FILTERING`,
and `created_at` as the first clustering column lets `>= :from_ts AND < :to_ts` restrict a range without scanning
past it; `event_id` as the last clustering column means two events of the same repository at the same microsecond
(the slice's timestamps are to the second, so this does happen) still get two rows, not one overwriting the other
(D-11). `events_by_actor` is the same shape keyed by `actor`. `events_by_ticket` is keyed `(ticket_id, at, phase)`:
no bucket, because D-05 bounds a 15-minute GH Archive window, not a ticket's own lifecycle, and `ticket_events`
asks for one ticket's rows directly by its key; `at` then `phase` in the clustering key is what D-11 asks for here
- two phases reached in the same ticket can share an instant (my own test ticket's `ack`/`start`/`resolve`/`close`
each landed in the same wall-clock second under the test clock), and `phase` is what tells them apart.

The arithmetic, against D-05's bounds (12,000 events of one actor, 1,500 of one repository), not the practice
slice's smaller numbers (DATA-SPEC.md section 8's formula: a bucket's standard deviation is about
`sqrt(n x (1/B) x (1 - 1/B))`):

| table | partition key | clustering columns | B | rows/partition at D-05's bound | spread (1 SD) | against 1,000 |
|---|---|---|---|---|---|---|
| `events_by_repo` | `(repo, day, bucket)` | `created_at, event_id` | 4 | 375 | ~16.8 | ~37 SDs below the threshold |
| `events_by_actor` | `(actor, day, bucket)` | `created_at, event_id` | 32 | 375 | ~19.1 | ~33 SDs below the threshold |
| `events_by_ticket` | `ticket_id` | `at, phase` | - (no bucket) | 4 (a ticket's own lifecycle, not D-05) | - | a ticket never approaches four figures |

Both B values are the exact ones DATA-SPEC.md section 3 gives as an example, and deliberately on the generous side
of section 8's own worked table: B = 16 for `events_by_actor` is already called safe there (about 9 SDs of margin
at D-05's bound), and I doubled it to 32 (about 33 SDs) because a bucket costs a reader - `bucket IN :buckets` asks
B partitions for every query, so 32 is 32 partition reads for one actor's window, not free, but at 40 req/s and a
15-minute probe this is still a handful of milliseconds, and the margin is worth more to me than the saved
partition reads at this scale. `events_by_repo` at B = 4 against 1,500 events gives the same reasoning: 375/bucket,
and even the whole bound landing in one bucket by chance (which binomial variance makes astronomically unlikely at
this B) would still be under half the threshold.

What `day` does and does not do: every event of a single 15-minute slice shares one UTC date, so inside one window
`day` divides nothing - DATA-SPEC.md section 8 says this plainly, and it is why the bucket, not the day, is what
bounds a window. What `day` bounds is growth across many windows over real time: a table that keeps loading new
15-minute slices every hour, for months, would otherwise grow one partition per actor forever; `(actor, day,
bucket)` instead starts a fresh set of partitions every UTC day, so the data an active actor accumulates in one
partition is bounded by one day's volume, not by how long the table has existed. This lab's checker loads exactly
one slice, so that growth is never exercised here - but it is the reason the key has a `day` component at all, not
decoration left over from the course's example.

`events_by_ticket`'s key needs no bucket: a ticket has at most four lifecycle events (`created`, `acknowledged`,
`resolved`, `closed`), so even a partition that held every ticket a `svcdesk` instance will ever see split by
nothing but `ticket_id` stays at four rows - three orders of magnitude under the 1,000-row threshold for as long as
tickets are one-to-a-partition, which `ticket_id` as the sole partition key already guarantees.

## CAP

```
$ docker compose -f ring/compose.yml stop n2 n3
 Container itsm-lab7-n3-1 Stopping
 Container itsm-lab7-n2-1 Stopping
 Container itsm-lab7-n2-1 Stopped
 Container itsm-lab7-n3-1 Stopped

$ docker compose -f ring/compose.yml exec n1 nodetool status
Datacenter: datacenter1
=======================
Status=Up/Down/eXcluded
|/ State=Normal/Leaving/Joining/Moving
-- Address      Load      Tokens Owns Host ID                              Rack
UN 172.28.70.11 15.41 MiB 256    ?    acef9315-a597-426a-8836-f04e96f9ec29 rack1
DN 172.28.70.12 15.44 MiB 256    ?    9b9a098c-077e-4d48-9ec6-fba5766b7045 rack1
DN 172.28.70.13 15.44 MiB 256    ?    403abb2c-82fe-4138-b7b2-824ea53efa2e rack1

Note: Non-system keyspaces don't have the same replication settings, effective ownership information is meaningless

$ Q="SELECT event_id FROM gh.events_by_actor WHERE actor = 'github-actions[bot]' AND day = '2025-01-15' AND bucket IN (0,1,...,31) AND created_at >= '2025-01-15 15:00:00+0000' AND created_at < '2025-01-15 15:00:02+0000';"
$ docker compose -f ring/compose.yml exec n1 cqlsh -e "CONSISTENCY ONE; $Q"
Consistency level set to ONE.

 event_id
-------------
 45588038818
 45588039013
 45588038824
 45588038153
 45588039114
 45588038155
 45588038539
 45588038220
 45588038284
 45588038670
 45588038096
 45588038448
 45588038097
 45588038325
 45588038902
 45588038776
 45588038808
 45588039128
 45588039065
 45588038682
 45588038655

(21 rows)

$ docker compose -f ring/compose.yml exec n1 cqlsh -e "CONSISTENCY QUORUM; $Q"
<stdin>:1:NoHostAvailable: ('Unable to complete the operation against any hosts', {<Host: 172.28.70.11:9042 datacenter1>: Unavailable('Error from server: code=1000 [Unavailable exception] message="Cannot achieve consistency level for cl QUORUM. Requires 2, alive 1" info={'consistency': 'QUORUM', 'required_replicas': 2, 'alive_replicas': 1}')})
Consistency level set to QUORUM.

$ docker compose -f ring/compose.yml exec n1 cqlsh --request-timeout=90 -e "CREATE TABLE gh.cap_probe (pk int PRIMARY KEY);"
<stdin>:1:NoHostAvailable: ('Unable to complete the operation against any hosts', {<Host: 172.28.70.11:9042 datacenter1>: <Error from server: code=0000 [Server error] message="group [5f02f221-fab1-11f1-aa8a-05d59b5c9653] raft operation [read_barrier] timed out, there is no raft quorum, total voters count 3, alive voters count 1, dead voters [9b9a098c-077e-4d48-9ec6-fba5766b7045,403abb2c-82fe-4138-b7b2-824ea53efa2e]">})

$ docker compose -f ring/compose.yml start n2 n3
 Container itsm-lab7-n1-1 Waiting
 Container itsm-lab7-n1-1 Healthy
 Container itsm-lab7-n2-1 Starting
 Container itsm-lab7-n3-1 Starting
 Container itsm-lab7-n2-1 Started
 Container itsm-lab7-n3-1 Started

$ docker compose -f ring/compose.yml exec n1 nodetool status
Datacenter: datacenter1
=======================
Status=Up/Down/eXcluded
|/ State=Normal/Leaving/Joining/Moving
-- Address      Load      Tokens Owns Host ID                              Rack
UN 172.28.70.11 15.41 MiB 256    ?    acef9315-a597-426a-8836-f04e96f9ec29 rack1
UN 172.28.70.12 15.46 MiB 256    ?    9b9a098c-077e-4d48-9ec6-fba5766b7045 rack1
UN 172.28.70.13 15.48 MiB 256    ?    403abb2c-82fe-4138-b7b2-824ea53efa2e rack1

Note: Non-system keyspaces don't have the same replication settings, effective ownership information is meaningless
```

`ONE` served because it needs only one replica to answer, and one (`n1`) was alive - this is the data plane, and
the coordinator decided locally, in under a second, which replicas it has and that one is enough. `QUORUM` needed
two of the table's three replicas and the coordinator knew only one was alive, so it refused immediately
(`Requires 2, alive 1`) rather than wait for a replica that was not coming back on its own: a client-visible,
immediate consistency decision, still the data plane. The `CREATE TABLE` is different in kind, not degree: a
schema change is agreed through Raft (ScyllaDB's "group 0"), which needs a majority of its three voters to even
read its own current state (the `read_barrier` the error names) before it can propose a change - with two voters
down, no majority exists, so the operation cannot proceed at any consistency level, and it is not refused at once
because Raft does not know a majority is missing until it has waited out `group0_raft_op_timeout_in_ms` (60 s) for
a voter to answer. That is the control plane: not "how many copies of this row are available," but "can the
cluster still agree on what its own schema is." The two answers together say that my ring's data plane degrades
gracefully (a read at a lower consistency level still succeeds on whatever is alive) while its control plane is
all-or-nothing up to a majority (a schema change cannot partially succeed, and will not proceed whatsoever without
one) - which is exactly why D-01's fixed addresses matter for recovery: when `n2` and `n3` came back, each found
its own saved identity waiting for it at the address it had before, and the ring returned to three `UN` within
seconds, with no schema change pending to resolve.

## Stress

```
$ docker run --rm --network itsm-lab7_ring scylladb/cassandra-stress:3.21.1 write n=60000 cl=QUORUM -schema "replication(strategy=NetworkTopologyStrategy,replication_factor=3)" -rate threads=32 fixed=2000/s -node 172.28.70.11 -mode native cql3

Results:
Op rate                   :    1,980 op/s  [WRITE: 1,980 op/s]
Partition rate            :    1,980 pk/s  [WRITE: 1,980 pk/s]
Row rate                  :    1,980 row/s [WRITE: 1,980 row/s]
Latency mean              :    0.3 ms [WRITE: 0.3 ms]
Latency median            :    0.3 ms [WRITE: 0.3 ms]
Latency 95th percentile   :    0.6 ms [WRITE: 0.6 ms]
Latency 99th percentile   :    0.8 ms [WRITE: 0.8 ms]
Latency 99.9th percentile :    1.2 ms [WRITE: 1.2 ms]
Latency max               :    5.5 ms [WRITE: 5.5 ms]
Total partitions          :     60,000 [WRITE: 60,000]
Total errors              :          0 [WRITE: 0]
```

The op rate (1,980/s) sits within 1 % of the fixed rate (2,000/s) - `-rate fixed=2000/s` makes the tool issue an
operation on a schedule and measure each one's latency from the instant it **should** have started, not from when
the client actually got around to sending it; a stall anywhere in the pipeline then shows up as one slow operation
rather than silently delaying every operation behind it without being recorded (coordinated omission, Lecture 3).
That is exactly why the median (0.3 ms) and the max (5.5 ms) diverge so much on a run whose p99 (0.8 ms) and p99.9
(1.2 ms) stay close to the median: almost every one of the 60,000 writes is answered by a quorum of three
in-memory replicas on my own laptop in well under a millisecond, but a handful of writes land exactly when my
machine's scheduler, the container runtime, or one of the three nodes' own commitlog sync briefly delays a reply -
the 99.9th percentile already shows this starting (1.2 ms, 1.5x the p99), and the single worst write (5.5 ms, about
7x the p99) is one outlier that `fixed=` faithfully reports instead of averaging away or silently dropping behind a
queue. `cl=QUORUM` on `replication_factor=3` means every one of the 60,000 writes had to be acknowledged by two of
the three replicas before the coordinator could tell the tool it succeeded - not one, as the tool's own default
(`LOCAL_ONE`) would have measured, and not a toy keyspace of RF 1, which is the tool's other default: both would
have measured one node answering itself, not three nodes with two of them actually agreeing, which is what every
write in Lab 7's own ring has to do.
