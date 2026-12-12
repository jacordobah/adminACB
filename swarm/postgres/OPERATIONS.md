# PostgreSQL HA on Docker Swarm

This directory is a standalone three-member PostgreSQL/PostGIS 15 deployment:
Patroni controls PostgreSQL role changes, a three-member etcd cluster is the
distributed configuration store, and two Pgpool-II tasks provide the
application endpoint. Each database and etcd member has its own node-pinned
local volume. This deployment does not attach, rename, copy, or migrate the
existing `acb_postgres_data` volume.

## Fixed topology and endpoint

This layout has exactly three Linux nodes, each running one PostgreSQL/Patroni
member and one etcd member. The topology is defined by the stack and node
placement; changing service replica counts does not scale it.

Pgpool is the only service attached to the application overlay. It publishes the
network alias `acb_postgres_db`, so clients retain their existing
`jdbc:postgresql://acb_postgres_db:5432/...` URL. There is intentionally no
host-published 5432 port. Pgpool accepts TLS connections and validates clients
against the existing CA-backed certificate; its backend TLS verifies the
PostgreSQL certificate chain against that CA. The certificate presented by
Pgpool must have `acb_postgres_db` in its SAN for JDBC `sslmode=verify-full`.

Pgpool directs writes to Patroni's current primary. Its role watcher sets the
primary's read-balancing weight to zero and distributes eligible read statements
across live Patroni standbys. If no standby is active, it sends reads to the
primary. Reads can be stale; read-after-write consistency is not guaranteed
outside a transaction that has performed a write. Pgpool keeps queries such as
locking reads on the primary. Patroni, not Pgpool, controls promotion.

## Prerequisites

* A Docker Swarm manager and three ready Linux workers with the same CPU
  architecture. The manager must be able to pull both custom images from every
  node.
* Reserve one node per member and apply **both** unique labels on each node:

  ```sh
  docker node update --label-add acb-pg-member=1 --label-add acb-pg-dcs=1 NODE1
  docker node update --label-add acb-pg-member=2 --label-add acb-pg-dcs=2 NODE2
  docker node update --label-add acb-pg-member=3 --label-add acb-pg-dcs=3 NODE3
  ```

  Member labels must identify three distinct nodes. Do not remove/reassign a
  label while its volume contains member data.
* A dedicated Swarm **overlay** network used by the PostgreSQL endpoint and
  application tasks. By default this stack uses `acb-postgres-net`; create it
  before deploying:

  ```sh
  docker network create --driver overlay --attachable acb-postgres-net
  ```

  Do **not** use `acb-net`: Gateway's development scripts create it as a local
  bridge, not a Swarm overlay. Do not remove or convert that existing network.
  A Swarm service alias only resolves for tasks attached to the same overlay.
  Since changes to the shared Compose file are out of scope, attach the
  application tasks to `acb-postgres-net` as part of the application-stack
  cutover; otherwise those tasks cannot resolve `acb_postgres_db`. The endpoint
  overlay name can be changed with `ACB_POSTGRES_CLIENT_NETWORK`, but the
  selected network must be an overlay joined by the application tasks.
* Existing external TLS material at `ACB_TLS_DIR`: `postgres.crt`,
  `postgres.key`, and `ca.crt`. The server certificate must be valid for
  `acb_postgres_db` in client-facing `verify-full` connections. Keep the private
  key protected.
* Five Swarm secrets. Create them from protected source files on a manager. The
  superuser password must match the application's configured PostgreSQL
  password (currently `root_postgres_pass` in the shared Compose file). Do not
  commit or echo password files:

  ```sh
  docker secret create acb_pg_superuser_password /secure/path/postgres-app-password
  docker secret create acb_pg_replication_password /secure/path/postgres-replication-password
  docker secret create acb_pg_tls_cert "$ACB_TLS_DIR/postgres.crt"
  docker secret create acb_pg_tls_key "$ACB_TLS_DIR/postgres.key"
  docker secret create acb_pg_tls_ca "$ACB_TLS_DIR/ca.crt"
  ```

  Password source files should contain one password and may end with a newline.
  Swarm secrets are immutable: use new secret names and the corresponding
  `ACB_POSTGRES_*_SECRET_NAME` variables for rotations, then roll the services.

## Build and push

Build both images from this directory and push immutable/versioned tags to a
registry available to all Swarm nodes. `ACB_POSTGRES_PATRONI_IMAGE` and
`ACB_POSTGRES_PGPOOL_IMAGE` must be set to those pushed references before stack
validation/deploy. Build for the Linux architecture used by the nodes:

```sh
docker buildx build --platform linux/amd64 --push `
  -f Dockerfile -t registry.example/acb/postgres-patroni:15-3.3-patroni4.0.6 .
docker buildx build --platform linux/amd64 --push `
  -f Dockerfile.pgpool -t registry.example/acb/postgres-pgpool:4.3.5 .
```

The Patroni image is based on `postgis/postgis:15-3.3-alpine`, installs
Patroni 4.0.6 with etcd v3 support, and retains the PostgreSQL 15/PostGIS
packages. Pgpool-II is installed from Debian 12's pinned `4.3.5-1+deb12u1` package.
The etcd image is pinned to 3.5.18. For long-term reproducibility, record the
resulting image digests in the operator's release system and deploy those
immutable references.

## Deploy and cut over

On the Swarm manager, set the image/stack variables, then run the
preflight/deploy script from PowerShell:

```powershell
$env:ACB_POSTGRES_PATRONI_IMAGE = "registry.example/acb/postgres-patroni:15-3.3-patroni4.0.6"
$env:ACB_POSTGRES_PGPOOL_IMAGE = "registry.example/acb/postgres-pgpool:4.3.5"
$env:ACB_POSTGRES_STACK_NAME = "acb-postgres"
$env:ACB_POSTGRES_CLIENT_NETWORK = "acb-postgres-net"
.\deploy.ps1
```

`deploy.ps1` checks the value, manager state, overlay network, all three
distinct node-label pairs, required secrets, and `docker stack config` before
deploying. To validate manually, set the same variables and run
`docker compose -f stack.yml config --quiet` and `docker stack config -c
stack.yml`. A direct `docker stack deploy` bypasses node/secret preflight; use
the script for supported deployments.

The stack creates new volumes named
`<ACB_POSTGRES_STACK_NAME>_pg1_data` through `pg3_data` and separate etcd
volumes. Keep the stack name stable across upgrades. Do not reuse the existing
Compose volume or point any member at another member's data.

This is a new cluster, not a conversion of the current single PostgreSQL
instance. **Do not cut over until data has been backed up and migrated.** Use a
planned PostgreSQL 15-compatible logical dump/restore into `acb_operation_db`
(and any other required databases/extensions), verify row counts and application
behavior, then update/redeploy the application stack so its tasks join the
client overlay. Keep the old service and volume intact and read-only or
otherwise quiesced until acceptance and rollback windows expire. Never start a
Patroni member on the old volume; Patroni must own only its new, dedicated
member volume.

The bootstrap hook creates `acb_operation_db` and enables PostGIS on a fresh
cluster. It runs only for initial Patroni bootstrap, not on restored data.

## Quorum, failover, and recovery

Three etcd members require two for quorum. Loss of one node leaves a majority;
loss of two prevents safe leader changes. Patroni has `failsafe_mode: false`,
and Pgpool has no promotion command: if etcd quorum is lost, do not force a
promotion or manually reinitialize a member. Patroni must acquire/renew its DCS
leader lease before it can elect a primary; without quorum, write availability
is intentionally sacrificed. Restore etcd quorum and allow Patroni to reconcile
roles. Patroni lease expiry/demotion is not a substitute for hardware fencing:
Swarm does not provide STONITH or a host watchdog to this container. In
network-partition incidents, use external fencing before any manual recovery.

Replication is asynchronous; a primary failure can lose transactions not yet
received by a standby. Failover excludes replicas over the configured
`maximum_lag_on_failover` (1 MiB), but does not promise zero RPO. Keep tested
logical/physical backups outside these local volumes.

Useful inspection:

```sh
docker stack services acb-postgres
docker stack ps acb-postgres --no-trunc
docker service logs acb-postgres_patroni1
docker service logs acb-postgres_pgpool
docker exec -it "$(docker ps -q --filter name=acb-postgres_patroni1 | head -n1)" \
  patronictl -c /run/acb-patroni/patroni.yml list
docker exec -it "$(docker ps -q --filter name=acb-postgres_etcd1 | head -n1)" \
  etcdctl --endpoints=http://127.0.0.1:2379 endpoint health
```

Run `patronictl list` in a Patroni task to confirm exactly one Leader and two
Replicas; the etcd check should report all healthy members. Pgpool logs report
the observed leader/replica topology and changed read weights.

For a failed PostgreSQL node, first repair the node and its pinned volume, then
let Patroni rejoin/reclone it from the elected primary. Do not attach its
volume to another member. For etcd quorum loss, restore member availability
from the surviving local data or follow a rehearsed etcd snapshot-restore
procedure. Do not delete etcd data, change cluster tokens, use
`--initial-cluster-state=new` against surviving data, or invoke
`--force-new-cluster` as a shortcut. If recovery cannot establish one
authoritative primary, stop and restore from backup with an explicit
operator-approved recovery plan.

## Validation after deployment

From a client attached to the overlay, confirm the endpoint resolves, TLS
hostname verification succeeds, and the server reports its role:

```sh
psql "host=acb_postgres_db port=5432 dbname=acb_operation_db user=postgres sslmode=verify-full sslrootcert=/run/acb-tls/ca.crt" \
  -c "BEGIN; CREATE TEMP TABLE ha_role_check (recovery boolean); INSERT INTO ha_role_check VALUES (pg_is_in_recovery()); SELECT * FROM ha_role_check; ROLLBACK;"
```

The result should show `recovery = false`, confirming a write-routed session
reaches the primary. Exercise read balancing with repeated new sessions and
Pgpool statistics/logs; the Pgpool role watcher should assign positive weights
only to active standbys (or the primary only when no standby is active). In a
maintenance window, stop the current primary task and verify Patroni elects one
eligible standby, Pgpool updates weights, and the same DNS name reconnects. Also
test the expected no-quorum behavior in a disposable rehearsal cluster; never
simulate quorum loss on production without a recovery plan.
