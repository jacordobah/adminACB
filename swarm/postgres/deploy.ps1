$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($env:ACB_POSTGRES_PATRONI_IMAGE)) {
    throw "Set ACB_POSTGRES_PATRONI_IMAGE to the pushed Patroni image."
}
if ([string]::IsNullOrWhiteSpace($env:ACB_POSTGRES_PGPOOL_IMAGE)) {
    throw "Set ACB_POSTGRES_PGPOOL_IMAGE to the pushed Pgpool image."
}

$stackName = $env:ACB_POSTGRES_STACK_NAME
if ([string]::IsNullOrWhiteSpace($stackName)) {
    $stackName = "acb-postgres"
}
$clientNetwork = $env:ACB_POSTGRES_CLIENT_NETWORK
if ([string]::IsNullOrWhiteSpace($clientNetwork)) {
    $clientNetwork = "acb-postgres-net"
}

$swarmState = docker info --format '{{.Swarm.LocalNodeState}}'
if ($LASTEXITCODE -ne 0 -or $swarmState -ne "active") {
    throw "Run this script on a Docker Swarm manager."
}

$networkDriver = docker network inspect --format '{{.Driver}}' $clientNetwork 2>$null
if ($LASTEXITCODE -ne 0 -or $networkDriver -ne "overlay") {
    throw "The client network '$clientNetwork' must already exist as a Swarm overlay."
}

$memberNodes = @()
foreach ($number in 1..3) {
    $memberIds = @(docker node ls --filter "node.label.acb-pg-member=$number" --format '{{.ID}}')
    $dcsIds = @(docker node ls --filter "node.label.acb-pg-dcs=$number" --format '{{.ID}}')
    if ($LASTEXITCODE -ne 0 -or $memberIds.Count -ne 1 -or $dcsIds.Count -ne 1 -or $memberIds[0] -ne $dcsIds[0]) {
        throw "Exactly one node must have both acb-pg-member=$number and acb-pg-dcs=$number."
    }
    $state = docker node inspect $memberIds[0] --format '{{.Status.State}} {{.Spec.Availability}}'
    if ($LASTEXITCODE -ne 0 -or $state -ne "ready active") {
        throw "Node with member label $number must be ready and active (current: $state)."
    }
    $memberNodes += $memberIds[0]
}
if (($memberNodes | Select-Object -Unique).Count -ne 3) {
    throw "The three PostgreSQL and etcd members must be on three distinct nodes."
}

$secretNames = @(
    $(if ($env:ACB_POSTGRES_SUPERUSER_SECRET_NAME) { $env:ACB_POSTGRES_SUPERUSER_SECRET_NAME } else { "acb_pg_superuser_password" }),
    $(if ($env:ACB_POSTGRES_REPLICATION_SECRET_NAME) { $env:ACB_POSTGRES_REPLICATION_SECRET_NAME } else { "acb_pg_replication_password" }),
    $(if ($env:ACB_POSTGRES_TLS_CERT_SECRET_NAME) { $env:ACB_POSTGRES_TLS_CERT_SECRET_NAME } else { "acb_pg_tls_cert" }),
    $(if ($env:ACB_POSTGRES_TLS_KEY_SECRET_NAME) { $env:ACB_POSTGRES_TLS_KEY_SECRET_NAME } else { "acb_pg_tls_key" }),
    $(if ($env:ACB_POSTGRES_TLS_CA_SECRET_NAME) { $env:ACB_POSTGRES_TLS_CA_SECRET_NAME } else { "acb_pg_tls_ca" })
)
foreach ($secretName in $secretNames) {
    docker secret inspect $secretName *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "Required Swarm secret '$secretName' does not exist."
    }
}

$stackFile = Join-Path $PSScriptRoot "stack.yml"
docker stack config --compose-file $stackFile *> $null
if ($LASTEXITCODE -ne 0) {
    throw "docker stack config failed; fix the stack configuration before deployment."
}

docker stack deploy --with-registry-auth --compose-file $stackFile $stackName
if ($LASTEXITCODE -ne 0) {
    throw "docker stack deploy failed."
}
