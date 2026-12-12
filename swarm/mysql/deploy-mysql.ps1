$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\'))
Set-Location $PSScriptRoot

$envFile = Join-Path $PSScriptRoot '.env.mysql'
if (Test-Path -LiteralPath $envFile) {
    foreach ($line in Get-Content -LiteralPath $envFile) {
        if ($line -match '^\s*#' -or $line -notmatch '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            continue
        }
        $name = $Matches[1]
        $value = $Matches[2].Trim()
        if ($value.Length -ge 2 -and
            (($value.StartsWith('"') -and $value.EndsWith('"')) -or
             ($value.StartsWith("'") -and $value.EndsWith("'")))) {
            $value = $value.Substring(1, $value.Length - 2)
        }
        if (-not (Test-Path -LiteralPath "Env:$name")) {
            Set-Item -Path "Env:$name" -Value $value
        }
    }
}

if ([string]::IsNullOrWhiteSpace($env:ACB_MYSQL_BOOTSTRAP_IMAGE)) {
    throw 'Set ACB_MYSQL_BOOTSTRAP_IMAGE to a registry image you publish.'
}
if ($env:ACB_MYSQL_BOOTSTRAP_IMAGE -match 'registry\.example\.org') {
    throw 'Replace the registry.example.org placeholder in ACB_MYSQL_BOOTSTRAP_IMAGE.'
}
if ([string]::IsNullOrWhiteSpace($env:ACB_MYSQL_ROOT_PASSWORD)) {
    throw 'Set ACB_MYSQL_ROOT_PASSWORD to a strong secret.'
}
if ([string]::IsNullOrWhiteSpace($env:ACB_TLS_DIR)) {
    throw 'Set ACB_TLS_DIR to the external TLS directory containing mysql.crt, mysql.key, and ca.crt.'
}

$tlsDir = [IO.Path]::GetFullPath($env:ACB_TLS_DIR)
foreach ($name in @('mysql.crt', 'mysql.key', 'ca.crt')) {
    if (-not (Test-Path -LiteralPath (Join-Path $tlsDir $name))) {
        throw "Missing $tlsDir\$name."
    }
}

$swarmState = & docker info --format '{{.Swarm.LocalNodeState}}'
if ($LASTEXITCODE -ne 0 -or $swarmState.Trim() -ne 'active') {
    throw 'Run this script on an active Docker Swarm manager.'
}
$controlAvailable = & docker info --format '{{.Swarm.ControlAvailable}}'
if ($LASTEXITCODE -ne 0 -or $controlAvailable.Trim() -ne 'true') {
    throw 'Run this script on an active Docker Swarm manager.'
}

$members = @{}
foreach ($nodeId in @(& docker node ls --filter 'status=ready' --filter 'availability=active' --quiet)) {
    $nodeJson = & docker node inspect $nodeId --format '{{json .}}'
    if ($LASTEXITCODE -ne 0) { throw "Could not inspect node $nodeId." }
    $node = $nodeJson | ConvertFrom-Json
    if ($node.Description.Platform.OS -ne 'linux') { continue }
    $labelProperty = $node.Spec.Labels.PSObject.Properties['acb.mysql.member']
    if ($null -eq $labelProperty) { continue }
    $memberId = [string]$labelProperty.Value
    if ($memberId -notin @('0', '1', '2')) {
        throw "Node $($node.Description.Hostname) has unsupported acb.mysql.member=$memberId."
    }
    if ($members.ContainsKey($memberId)) {
        throw "More than one active Linux node has acb.mysql.member=$memberId."
    }
    $members[$memberId] = $node.Description.Hostname
}
foreach ($memberId in @('0', '1', '2')) {
    if (-not $members.ContainsKey($memberId)) {
        throw "No ready active Linux node is labeled acb.mysql.member=$memberId."
    }
}

$networkDriver = & docker network inspect acb-mysql-net --format '{{.Driver}}'
if ($LASTEXITCODE -ne 0 -or $networkDriver.Trim() -ne 'overlay') {
    throw 'Create acb-mysql-net once as an external attachable Swarm overlay: docker network create --driver overlay --attachable acb-mysql-net'
}

function Ensure-Secret {
    param([string]$Name)
    & docker secret inspect $Name *> $null
    if ($LASTEXITCODE -ne 0) { throw "Missing Swarm secret $Name." }
}

foreach ($secret in @('acb-mysql-root-password', 'acb-mysql-ca-crt', 'acb-mysql-cert', 'acb-mysql-key')) {
    & docker secret inspect $secret *> $null
    if ($LASTEXITCODE -ne 0) {
        switch ($secret) {
            'acb-mysql-root-password' {
                $env:ACB_MYSQL_ROOT_PASSWORD | docker secret create $secret -
            }
            'acb-mysql-ca-crt' { docker secret create $secret (Join-Path $tlsDir 'ca.crt') }
            'acb-mysql-cert' { docker secret create $secret (Join-Path $tlsDir 'mysql.crt') }
            'acb-mysql-key' { docker secret create $secret (Join-Path $tlsDir 'mysql.key') }
        }
        if ($LASTEXITCODE -ne 0) { throw "Could not create Swarm secret $secret." }
    }
}

foreach ($config in @('acb-mysql-bootstrap', 'acb-mysql-router-entrypoint')) {
    & docker config inspect $config *> $null
    if ($LASTEXITCODE -ne 0) {
        $source = if ($config -eq 'acb-mysql-bootstrap') {
            Join-Path $PSScriptRoot 'bootstrap-mysql.sh'
        } else {
            Join-Path $PSScriptRoot 'router-entrypoint.sh'
        }
        docker config create $config $source
        if ($LASTEXITCODE -ne 0) { throw "Could not create Swarm config $config." }
    }
}

docker build -t $env:ACB_MYSQL_BOOTSTRAP_IMAGE -f (Join-Path $PSScriptRoot 'Dockerfile.mysql-bootstrap') $PSScriptRoot
if ($LASTEXITCODE -ne 0) { throw 'MySQL bootstrap image build failed.' }
docker push $env:ACB_MYSQL_BOOTSTRAP_IMAGE
if ($LASTEXITCODE -ne 0) { throw 'MySQL bootstrap image push failed.' }

& docker compose -f (Join-Path $PSScriptRoot 'docker-compose.mysql.yml') config --quiet
if ($LASTEXITCODE -ne 0) { throw 'docker compose config failed.' }

& docker stack deploy --with-registry-auth -c (Join-Path $PSScriptRoot 'docker-compose.mysql.yml') acb-mysql
if ($LASTEXITCODE -ne 0) { throw 'docker stack deploy failed.' }
