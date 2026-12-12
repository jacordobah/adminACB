#!/bin/bash
set -Eeuo pipefail

fail() {
  echo "MySQL InnoDB Cluster bootstrap: $*" >&2
  exit 1
}

members=(mysql-0 mysql-1 mysql-2)
password="$(cat /run/secrets/mysql-root-password)"
cluster_name="acb_mysql_cluster"

mysqlsh_connect() {
  local host="$1"
  mysqlsh --no-wizard --password="$password" --host="$host" --port=3306 \
    --ssl-mode=VERIFY_CA --ssl-ca=/run/secrets/mysql-ca.crt \
    --js "$@"
}

is_reachable() {
  mysqlsh --no-wizard --password="$password" --host="$1" --port=3306 \
    --ssl-mode=VERIFY_CA --ssl-ca=/run/secrets/mysql-ca.crt \
    --sql --execute="SELECT 1" >/dev/null 2>&1
}

deadline=$((SECONDS + 300))
reachable=()
while ((SECONDS < deadline)); do
  reachable=()
  for member in "${members[@]}"; do
    if is_reachable "$member"; then
      reachable+=("$member")
    fi
  done
  (( ${#reachable[@]} >= 2 )) && break
  sleep 5
done
(( ${#reachable[@]} >= 2 )) ||
  fail "only ${#reachable[@]} members are reachable; at least two are required and no forced action is allowed."

existing_host=""
existing_status=""
for member in "${reachable[@]}"; do
  status="$(mysqlsh_connect "$member" --execute="try { print(dba.getCluster('$cluster_name').status()); } catch (e) { print('__NONE__'); }" 2>/dev/null || true)"
  if [[ "$status" != *"__NONE__"* ]] && [[ "$status" == *"$cluster_name"* ]]; then
    existing_host="$member"
    existing_status="$status"
    break
  fi
done

if [[ -n "$existing_host" ]]; then
  online="$(mysqlsh --no-wizard --password="$password" --host="$existing_host" --port=3306 \
    --ssl-mode=VERIFY_CA --ssl-ca=/run/secrets/mysql-ca.crt --sql \
    --execute='SELECT COUNT(*) FROM performance_schema.replication_group_members WHERE MEMBER_STATE IN ("ONLINE","RECOVERING");' \
    2>/dev/null | grep -Eo '[0-9]+$' | tail -n 1 || true)"
  [[ "$online" =~ ^[2-3]$ ]] ||
    fail "cluster quorum is lost (only $online member(s) reported ONLINE/RECOVERING); no forced reconfiguration or re-bootstrap was attempted."

  for member in "${members[@]}"; do
    if is_reachable "$member" && [[ "$existing_status" != *"$member"* ]]; then
      mysqlsh_connect "$existing_host" --execute="
        const c=dba.getCluster('$cluster_name');
        c.addInstance('root@$member:3306',{recoveryMethod:'clone',memberSslMode:'REQUIRED',interactive:false});
      " ||
        fail "failed to reconcile missing member $member; inspect logs. No member was removed or force-reconfigured."
    fi
  done

  printf 'MySQL InnoDB Cluster %s reconciled from %s; quorum-safe reachable members: %s\n' \
    "$cluster_name" "$existing_host" "${reachable[*]}"
  exit 0
fi

if (( ${#reachable[@]} != 3 )); then
  fail "no existing cluster was found and only ${#reachable[@]} of three members are reachable; refusing partial bootstrap."
fi

for member in "${members[@]}"; do
  is_reachable "$member" || fail "member $member is not reachable for initial bootstrap."
done

mysqlsh_connect mysql-0 --execute="
  dba.configureInstance('root@mysql-0:3306',{interactive:false,clearReadOnly:false});
" >/dev/null 2>&1 || true

mysqlsh_connect mysql-0 --execute="
  const c=dba.createCluster('$cluster_name',{
    multiPrimary:false,
    memberSslMode:'REQUIRED',
    autoRejoinTries:3
  });
  print(c.status());
" || fail "createCluster failed; inspect member logs. Existing data was not overwritten."

for member in mysql-1 mysql-2; do
  mysqlsh_connect mysql-0 --execute="
    dba.getCluster('$cluster_name').addInstance('root@$member:3306',{
      recoveryMethod:'clone',
      memberSslMode:'REQUIRED',
      interactive:false
    });
  " || fail "could not add $member; no forced recovery was attempted."
done

printf 'MySQL InnoDB Cluster %s initialized with one primary and two secondary copies.\n' "$cluster_name"
