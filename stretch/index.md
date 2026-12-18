<!-- ai-generated: 15% - Claude Code drafted the prose from my own transcript; I chose the table, the column and the explanation -->
# Stretch 3 - a secondary index is a materialized view (D-23)

```
$ docker compose -f ring/compose.yml exec n1 cqlsh -e "SELECT keyspace_name, view_name, base_table_name FROM system_schema.views;"

 keyspace_name | view_name | base_table_name
---------------+-----------+-----------------


(0 rows)

$ docker compose -f ring/compose.yml exec -T n1 cqlsh < stretch/index.cql

$ docker compose -f ring/compose.yml exec n1 cqlsh -e "SELECT keyspace_name, view_name, base_table_name FROM system_schema.views;"

 keyspace_name | view_name       | base_table_name
---------------+-----------------+------------------
     gh_vnodes | state_idx_index | events_by_ticket

(1 rows)

$ docker compose -f ring/compose.yml exec n1 cqlsh -e "SELECT column_name, kind, position, type FROM system_schema.columns WHERE keyspace_name = 'gh_vnodes' AND table_name = 'state_idx_index';"

 column_name | kind          | position | type
-------------+---------------+----------+-----------
          at |    clustering |        2 | timestamp
   idx_token |    clustering |        0 |    bigint
       phase |    clustering |        3 |      text
       state | partition_key |        0 |      text
   ticket_id |    clustering |        1 |      text

(5 rows)
```

`CREATE INDEX state_idx ON gh_vnodes.events_by_ticket (state)` is not a secondary structure beside the table: ScyllaDB
builds it as a materialized view, `state_idx_index`, and `system_schema.views` lists it with `events_by_ticket` as
its base table before the index exists at all (0 rows) and after creating it (1 row). The view's own key says what
that means: `state` becomes the view's **partition key**, and the base table's own key (`ticket_id`, `at`, `phase`)
follows as clustering columns, with a synthetic `idx_token` ahead of it to keep rows distinct when more than one
base row shares the indexed value. An index on `state` is, underneath, a table partitioned by state: every ticket
event with `state = 'resolved'` lands in the same partition of the view, exactly like a partition key I would have
chosen by hand. This is why `gh`, my Core keyspace (D-03, tablets, RF 3, one rack), refuses an index outright - a
tablets keyspace needs RF 1 or RF = rack count before it will build any view - and why Stretch 3 needs a second,
vnodes keyspace (`gh_vnodes`) just to host it. For `events_by_ticket`, the risk this creates is small (at most four
rows per ticket, so even every ticket sharing one `state` value stays far under 1,000 in the view), but the same
mechanism is exactly how `events_by_actor` was convicted in Lab 7's Core: an index on a hot column is a partition on
that column, with the base table's conviction rules applying to the view instead.
