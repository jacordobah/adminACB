# MySQL InnoDB Cluster for Docker Swarm

This directory is self-contained. It does not edit the application Compose file or its existing MySQL named volume.

## Fixed topology

The deployment contains exactly three MySQL members: one primary and two copies.
The member services and their node placement are defined explicitly in the
stack; the topology is not dynamically scaled.

## Labels and node placement

Prepare exactly three ready, active Linux nodes:

```powershell
docker node update --label-add acb.mysql.member=0 <node-0>
docker node update --label-add acb.mysql.member=1 <node-1>
docker node update --label-add acb.mysql.member=2 <node-2>
```

Each member uses a fixed local named volume: `acb_mysql_member_0`, `acb_mysql_member_1`, or
`acb_mysql_member_2`. Docker creates each volume on the node to which the corresponding service is
placed. The existing Compose volume `acb_mysql_data` is not used, mounted, copied, or migrated.

## Prerequisites

Create the dedicated external overlay once:

```powershell
docker network create --driver overlay --attachable acb-mysql-net
```

Set `ACB_TLS_DIR` to an external directory containing `mysql.crt`, `mysql.key`, and `ca.crt`.
Copy `mysql.env.example` to `.env.mysql`, set `ACB_MYSQL_ROOT_PASSWORD` and
`ACB_MYSQL_BOOTSTRAP_IMAGE`. The bootstrap image is built from
`Dockerfile.mysql-bootstrap` and pushed to an externally reachable registry before stack deployment.

The certificate must be valid for the service DNS names `mysql-0`, `mysql-1`, `mysql-2`, and
`acb_mysql_db` when verification is performed. Use the same CA for every server and router.

Deploy:

```powershell
$env:ACB_TLS_DIR="C:\secure\acb-tls"
.\swarm\mysql\deploy-mysql.ps1
```

The script creates missing external secrets/configs if needed:

- secrets: `acb-mysql-root-password`, `acb-mysql-ca-crt`, `acb-mysql-cert`, `acb-mysql-key`
- configs: `acb-mysql-bootstrap`, `acb-mysql-router-entrypoint`

Existing objects are preserved. Verify and rotate secrets through Docker Swarm procedures rather than
editing this stack or changing secret objects underneath initialized data.

## Existing data and cutover

This deployment preserves existing local volumes by not mounting or migrating `acb_mysql_data`.
It creates a separate InnoDB Cluster. No existing database files are overwritten. To cut over:

1. Stop application writes and take a logical dump/backup from the old MySQL.
2. Start this stack and verify Cluster status.
3. Import the dump into the cluster primary using a secure connection.
4. Change the application data source only if it needs read-only routing.
5. Verify application schemas and credentials, then redirect or restore `acb_mysql_db:3306`.

`acb_mysql_db:3306` is published by MySQL Router and remains the read-write JDBC endpoint.
Router port `3307` is a read-only endpoint. It selects an online secondary, but it is not an
application HA read-load-balancer across arbitrary states. The current application JDBC URL can remain
unchanged for writes and normal transactions. Spring/Hibernate read-only transactions do not become
secondary reads automatically: define a separate read-only JDBC datasource ending in port `3307` and
route `@Transactional(readOnly=true)` or `ReplicationDriver` explicitly where supported. Otherwise
`@Transactional(readOnly=true)` alone has no effect on routing.

The Swarm service `acb_mysql_db` runs two Router tasks with at most one per node.
The published ingress ports 3306 and 3307 route new connections to either task.
Clients should use a multi-node endpoint (external load balancer or multiple
Swarm node addresses), not one node IP, if the entry node itself must be
fault-tolerant.

## Recovery

The bootstrap reconciler first detects an existing cluster. It requires at least two ONLINE/RECOVERING
members before making any change. It does not remove members and does not force a bootstrap or
reconfigure on lost quorum.

For one temporary member failure:

```powershell
docker service update --force acb-mysql_mysql-1
docker service logs acb-mysql_mysql-cluster-bootstrap --tail 200
docker exec <mysql-task-container> mysqlsh --sql -uroot -p"$env:ACB_MYSQL_ROOT_PASSWORD" -h127.0.0.1
```

A missing member is re-added only when reachable. If data corruption or an empty/corrected volume is
suspected, quarantine writes and review Cluster status before replacing the volume; use MySQL backup
and recovery procedures. Never delete a member volume merely to retry bootstrap.

If quorum is lost, restore connectivity or start enough original members. Do not run
`dba.createCluster()` or `dba.rebootClusterFromCompleteOutage()` unless an experienced MySQL operator
has verified the surviving topology and backups. The provided script intentionally refuses those
actions after quorum loss.

## Validation

```powershell
docker compose -f .\swarm\mysql\docker-compose.mysql.yml config --quiet
$env:ACB_MYSQL_BOOTSTRAP_IMAGE="registry.example.org/acb/mysql-shell:8.0.36"
docker stack config -c .\swarm\mysql\docker-compose.mysql.yml

docker stack ps acb-mysql
docker service ls --filter name=acb-mysql
docker service logs acb-mysql_mysql-cluster-bootstrap --tail 200
docker service logs acb-mysql_acb_mysql_db --tail 200

docker exec <mysql-0-task-container> mysqlsh --sql --js --password="$env:ACB_MYSQL_ROOT_PASSWORD" \
  --host=mysql-0 --port=3306 --ssl-mode=VERIFY_CA --ssl-ca=/run/secrets/mysql-ca.crt \
  --execute="dba.getCluster('acb_mysql_cluster').status()"
```

Also verify from a trusted client:

```powershell
mysql --host=127.0.0.1 --port=3306 --protocol=tcp --ssl-ca=C:\secure\acb-tls\ca.crt `
  --ssl-mode=VERIFY_CA -uroot -p
mysql --host=127.0.0.1 --port=3307 --protocol=tcp --ssl-ca=C:\secure\acb-tls\ca.crt `
  --ssl-mode=VERIFY_CA -uroot -p
```
