param(
    [Parameter(Mandatory = $true)][string]$Service,
    [string]$Role = '',
    [string]$Filter = '',
    [string[]]$Get = @(),
    [hashtable]$Set = @{},
    [hashtable[]]$Custom = @(),
    [switch]$Save,
    [int]$TimeoutSec = 900,
    [ValidateSet('Table', 'Json')][string]$OutputAs = 'Table'
)
# Read or change service configuration parameters through the Manager REST API (no browser).
#
#   mgr-service-config.ps1 -Service Guardian -Filter fs.obs                        # list the parameters matching a keyword
#   mgr-service-config.ps1 -Service Guardian -Get fs.obs.guardian.enabled,token.server.access.label.agency.name
#   mgr-service-config.ps1 -Service Guardian -Set @{ 'fs.obs.guardian.enabled' = 'true'; 'fs.obs.guardian.accesslabel.enabled' = 'true' }
#   mgr-service-config.ps1 -Service Spark -Custom @{ Role = 'SparkResource'; Row = 'custom'; Name = 'spark.sql.warehouse.location.first'; Value = 'true' }
#   ... add -Save to write the changes into Manager (PUT /clusters/{cid}/configs, executed as a command)
#
# -Set     regular parameters: name = value. Booleans and radio buttons take 'true' / 'false'; multi-choice
#          parameters take the selected option names joined by commas (as shown by -Filter).
# -Custom  one entry per key/value pair of a "custom" row: Role (role that owns the row; leave empty for a
#          service-level row), Row (the expandor parameter, e.g. 'custom' or 'jobHistoryServer.core-site.customized.configs'),
#          Name, Value. The pair is added to the row, an existing pair with the same Name is replaced.
# -Role    required only when the same parameter name exists under several roles.
# Without -Save nothing is written: the planned change list is printed (old value -> new value).
# Saving only stores the values in Manager; instances pick them up after "sync configuration" / "restart
# stale instances" (mgr-cluster.ps1 -Action Sync / RestartStale).
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession
$params = @(Get-MgrParam $api $Service)

function Show-Rows($Rows) {
    if ($OutputAs -eq 'Json') { $Rows | Select-Object role, name, value, type, file, class | ConvertTo-Json -Depth 4; return }
    $Rows | Select-Object role, name, value, type, file, class | Format-Table -AutoSize | Out-String -Width 260 | ForEach-Object { $_.TrimEnd() }
}

function ConvertFrom-Expandor([string]$Value) {
    # An expandor row holds a JSON array of {"name","data"} pairs; the Manager front-end stores every quote backslash-escaped.
    $pairs = @()
    if ($Value) {
        $v = $Value
        if ($v.Contains('\"')) { $v = $v.Replace('\"', '"') }
        try { $pairs = @($v | ConvertFrom-Json | Where-Object { $_ }) } catch { $pairs = @() }
    }
    return , $pairs
}
function ConvertTo-Expandor($Pairs) {
    $esc = { param($s) ([string]$s).Replace('\', '\\').Replace('"', '\"').Replace("`r", '').Replace("`n", '\n') }
    $parts = @($Pairs | ForEach-Object { '{"name":"' + (& $esc $_.name) + '","data":"' + (& $esc $_.data) + '"}' })
    return ('[' + ($parts -join ',') + ']').Replace('"', '\"')
}

if ($Filter) { Show-Rows @($params | Where-Object { $_.name -like ('*' + $Filter + '*') -or $_.value -like ('*' + $Filter + '*') -or $_.file -like $Filter -or $_.class -like ('*' + $Filter + '*') }) }
$wanted = @()
foreach ($g in $Get) {
    $hit = @($params | Where-Object { $_.name -eq $g })
    if ($hit.Count -eq 0) { throw "parameter not found in ${Service}: $g" }
    $wanted += $hit
}
if ($wanted.Count -gt 0) { Show-Rows $wanted }

# ---- collect the changes -----------------------------------------------------------------------------
$changes = @()
foreach ($key in @($Set.Keys | Sort-Object)) {
    $hit = @($params | Where-Object { $_.name -eq $key -and (-not $Role -or $_.role -eq $Role) -and $_.type -ne 'expandor' })
    if ($hit.Count -eq 0) { throw ("parameter not found in {0}: {1} (use -Filter to look for it)" -f $Service, $key) }
    if ($hit.Count -gt 1) { throw ("parameter {0} exists under several roles ({1}); pass -Role" -f $key, (($hit | ForEach-Object { $_.role }) -join ', ')) }
    $p = $hit[0]
    $value = [string]$Set[$key]
    if ($p.type -eq 'boolean') { $value = $value.ToLower() }
    $changes += [pscustomobject]@{ role = $p.role; name = $p.name; file = $p.file; old = $p.value; new = $value; changed = ($p.value -ne $value) }
}
foreach ($c in @($Custom | Where-Object { $_ })) {
    $cRole = [string]$c.Role; $cRow = [string]$c.Row; $cName = [string]$c.Name; $cValue = [string]$c.Value
    $hit = @($params | Where-Object { $_.name -eq $cRow -and $_.type -eq 'expandor' -and $_.role -eq $cRole })
    if ($hit.Count -eq 0) { throw ("custom row not found in {0}: role '{1}' row '{2}' (list the rows with -Filter Customization)" -f $Service, $cRole, $cRow) }
    $p = $hit[0]
    $pairs = @(ConvertFrom-Expandor $p.value)
    $pairs = @($pairs | Where-Object { $_.name -and ([string]$_.name).Trim() -and $_.name -ne $cName })    # blank pairs are dropped, like the UI does
    $pairs += [pscustomobject]@{ name = $cName; data = $cValue }
    $new = ConvertTo-Expandor $pairs
    $changes += [pscustomobject]@{ role = $p.role; name = $p.name; file = $p.file; old = $p.value; new = $new; changed = ($p.value -ne $new) }
}
if ($changes.Count -eq 0) { return }

if (-not $Save) {
    'Planned changes for {0} (nothing written without -Save):' -f $Service
    $changes | Select-Object role, name, file, old, new, changed | Format-Table -AutoSize | Out-String -Width 260 | ForEach-Object { $_.TrimEnd() }
    return
}

# ---- build the request body: serviceConfigs -> roleConfigs -> configurations --------------------------
$byRole = @{}
foreach ($c in $changes) { $k = $c.role; if (-not $byRole.ContainsKey($k)) { $byRole[$k] = @() }; $byRole[$k] += [pscustomobject]@{ role = $c.role; name = $c.name; file = $c.file; old = $c.old; new = $c.new; changed = $c.changed } }
$svc = @{ name = $Service }
$roleConfigs = @()
foreach ($k in @($byRole.Keys | Sort-Object)) {
    $confs = @($byRole[$k] | ForEach-Object { @{ name = $_.name; value = $_.new; configFile = $_.file } })
    if ($k -eq '') { $svc.configurations = $confs } else { $roleConfigs += @{ name = $k; configurations = $confs } }
}
if ($roleConfigs.Count -gt 0) { $svc.roleConfigs = $roleConfigs }
$body = @{ serviceConfigs = @($svc) }

'Saving {0} parameter(s) of {1} ...' -f @($changes | Where-Object { $_.changed }).Count, $Service
$r = Invoke-MgrApi $api '/clusters/{cid}/configs' -Method Put -Body $body
if (-not $r.commandId) { $r | ConvertTo-Json -Depth 4; throw 'Manager did not return a command id for the save' }
$cmd = Wait-MgrCommand $api $r.commandId -TimeoutSec $TimeoutSec
'save command {0}: {1} / {2}' -f $cmd.id, $cmd.state, $cmd.result
$null = Show-MgrCommandResult $cmd

# ---- read back ---------------------------------------------------------------------------------------
$after = @(Get-MgrParam $api $Service)
foreach ($c in $changes) {
    $now = @($after | Where-Object { $_.name -eq $c.name -and $_.role -eq $c.role }) | Select-Object -First 1
    $shown = [string]$now.value
    if ($shown.Length -gt 90) { $shown = $shown.Substring(0, 90) + '...' }
    '  {0} [{1}] = {2}' -f $c.name, $c.role, $shown
}
