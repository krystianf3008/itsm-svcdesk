-- ai-generated: 15% - Claude Code wrote the CQL syntax from my own keys and bucket counts (D-05 arithmetic in
-- EVIDENCE.md's ## Model); I chose the partition keys, the clustering columns and both B values
CREATE KEYSPACE IF NOT EXISTS gh
  WITH replication = {'class': 'NetworkTopologyStrategy', 'replication_factor': 3};

-- D-05: at most 1,500 events of one repository in a window. B = 4 -> about 375 rows/bucket, spread ~17 (DATA-SPEC.md
-- section 8): room to spare under the 1,000-row threshold even at the bound.
CREATE TABLE IF NOT EXISTS gh.events_by_repo (
  repo       text,
  day        date,
  bucket     int,
  created_at timestamp,
  event_id   text,
  type       text,
  actor      text,
  org        text,
  PRIMARY KEY ((repo, day, bucket), created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at ASC, event_id ASC);

-- D-05: at most 12,000 events of one actor in a window. B = 32 -> about 375 rows/bucket, spread ~19: the hot bot
-- account (github-actions[bot]) is the case this guards, not the practice slice's smaller numbers.
CREATE TABLE IF NOT EXISTS gh.events_by_actor (
  actor      text,
  day        date,
  bucket     int,
  created_at timestamp,
  event_id   text,
  type       text,
  repo       text,
  org        text,
  PRIMARY KEY ((actor, day, bucket), created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at ASC, event_id ASC);

-- A ticket has at most four lifecycle events (created, acknowledged, resolved, closed): no bucket needed, one
-- partition per ticket. (at, phase) in the clustering key keeps two events of the same second apart (D-11).
CREATE TABLE IF NOT EXISTS gh.events_by_ticket (
  ticket_id text,
  at        timestamp,
  phase     text,
  priority  text,
  state     text,
  day       date,
  PRIMARY KEY (ticket_id, at, phase)
) WITH CLUSTERING ORDER BY (at ASC, phase ASC);
