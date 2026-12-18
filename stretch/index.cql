-- ai-generated: 10% - Claude Code adapted the course's index.example.cql to a copy of my own events_by_ticket;
-- I chose the table and the indexed column
-- Stretch 3 (DATA-SPEC.md D-23): my keyspace gh (db/schema.cql, D-03: tablets, RF 3) refuses an index on the
-- one-rack ring ("The keyspace 'gh' is required to be RF-rack-valid"), so the index goes on a copy of
-- events_by_ticket in a keyspace with tablets disabled.
CREATE KEYSPACE IF NOT EXISTS gh_vnodes
  WITH replication = {'class': 'NetworkTopologyStrategy', 'replication_factor': 3}
  AND tablets = {'enabled': false};

-- same columns and the same PRIMARY KEY as gh.events_by_ticket (db/schema.cql)
CREATE TABLE IF NOT EXISTS gh_vnodes.events_by_ticket (
  ticket_id text,
  at        timestamp,
  phase     text,
  priority  text,
  state     text,
  day       date,
  PRIMARY KEY (ticket_id, at, phase)
) WITH CLUSTERING ORDER BY (at ASC, phase ASC);

-- indexed on state: a ticket's current state at that instant - the column a support dashboard would filter by
-- ("show me every open event"), without ALLOW FILTERING. Its view is state_idx_index.
CREATE INDEX IF NOT EXISTS state_idx ON gh_vnodes.events_by_ticket (state);
