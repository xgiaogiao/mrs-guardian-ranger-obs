param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Service = '',
    [string]$Role = '',
    [string]$Instances = '',
    [string]$Id = '',
    [switch]$Cascade,
    [switch]$NoWait,
    [switch]$All,                      # -Action Alarms: include cleared alarms
    [int]$TimeoutSec = 3600,
    [int]$PollSec = 5,
    [int]$Tail = 0
)
# Cluster / service / instance operations of MRS Manager through its REST API (no browser). One command each,
# exactly what the Manager pages call. Every operation that restarts or stops something needs the operating
# user's password as the "operation-auth" header (taken from mgr_pass.txt, same as the identity check dialog).
#
#   mgr-cluster.ps1 -Action Status                      # health + config state of every service
#   mgr-cluster.ps1 -Action Stale                       # services whose configuration is out of date
#   mgr-cluster.ps1 -Action Running                     # commands in progress
#   mgr-cluster.ps1 -Action Command -Id 12 [-Tail 20]   # state of one command (log tail of each step)
#   mgr-cluster.ps1 -Action Sync [-Service HetuEngine]  # synchronize configuration (cluster or one service)
#   mgr-cluster.ps1 -Action RestartStale                # restart the instances whose configuration is stale
#   mgr-cluster.ps1 -Action Restart -Service Hive       # restart a service  (also: Start, Stop, RollingRestart)
#   mgr-cluster.ps1 -Action RestartRole -Service Ranger -Role RangerAdmin
#   mgr-cluster.ps1 -Action RestartInstances -Service Hive -Role MetaStore        # or -Instances 12,13
#   mgr-cluster.ps1 -Action SyncInstances -Service Hive -Instances 12,13
#
# -Cascade   also (re)start the services that depend on the target service
# -NoWait    return as soon as the command is submitted (prints its id)
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession
$svcPath = '/clusters/{cid}/services/' + $Service

function Start-MgrOperation([string]$Label, [string]$Path, $Body, [switch]$NeedsPassword) {
    $extra = @{}
    if ($NeedsPassword) { $extra = Get-MgrOpAuthHeaders $api }
    $r = Invoke-MgrApi $api $Path -Method Post -Body $Body -Headers $extra
    if (-not $r.commandId) { ($r | ConvertTo-Json -Depth 4 -Compress); throw "no command id returned for $Label" }
    'command {0}: {1}' -f $r.commandId, $Label
    if ($NoWait) { return }
    $cmd = Wait-MgrCommand $api $r.commandId -TimeoutSec $TimeoutSec -PollSec $PollSec
    'command {0}: {1} / {2} ({3})' -f $cmd.id, $cmd.state, $cmd.result, $cmd.name
    $null = Show-MgrCommandResult $cmd -Tail $Tail
}

switch ($Action) {
    'Status' { Get-MgrServiceStatus $api | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() } }
    'Stale' {
        $stale = @(Get-MgrServiceStatus $api | Where-Object { $_.config -ne 'SYNCHRONIZED' })
        if ($stale.Count -eq 0) { 'no service has a stale configuration' } else { $stale | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() } }
    }
    'Running' {
        $r = Invoke-MgrApi $api '/commands' -Query @{ state = 'INPROGRESS,ABORTING' }
        'running commands: {0}' -f $r.totalCount
        @($r.commandProfiles | Where-Object { $_ }) | Select-Object id, name, state, progress, beginTime | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() }
    }
    'Alarms' {
        # alarms and events of one service (-Service) or of every service; active ones only without -All
        $targets = @($Service)
        if (-not $Service) { $targets = @(Get-MgrServices $api | ForEach-Object { $_.name }) }
        $list = @()
        foreach ($t in $targets) {
            try { $list += @(Invoke-MgrApi $api ('/alarms/clusters/{cid}/services/' + $t + '/alarms_and_events') | Where-Object { $_ }) } catch { '  (alarms of {0} not readable: {1})' -f $t, $_.Exception.Message.Substring(0, [Math]::Min(80, $_.Exception.Message.Length)) }
        }
        if (-not $All) { $list = @($list | Where-Object { $_.clearTime -eq '' -or -not $_.clearTime }) }
        if ($list.Count -eq 0) { 'no active alarm' } else {
            # the host is inside the "location" text behind a Chinese label ("host name ="); build it from code points
            $hostLabel = [string][char]0x4E3B + [char]0x673A + [char]0x540D
            $list | Sort-Object occurTime | Select-Object id, level, occurTime, clearTime, name, object, @{n = 'host'; e = { if ($_.location -match ($hostLabel + '=([^;]+)')) { ($Matches[1] -split '\.')[0] } else { '' } }} | Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { $_.TrimEnd() }
        }
    }
    'Command' {
        if (-not $Id) { throw 'pass -Id <command id>' }
        $c = Get-MgrCommand $api $Id -Details
        'command {0}: {1} / {2} ({3})' -f $c.id, $c.state, $c.result, $c.name
        if ($c.beginTime) { '  {0} -> {1}' -f $c.beginTime, $c.endTime }
        $null = Show-MgrCommandResult $c -Tail $Tail
    }
    'Sync' {
        if ($Service) { Start-MgrOperation "synchronize configuration of $Service" ($svcPath + '/commands/synchronize_config') $null }
        else { Start-MgrOperation 'synchronize configuration of the cluster' '/clusters/{cid}/commands/synchronize_config' $null }
    }
    'RestartStale' {
        $stale = @(Get-MgrServiceStatus $api | Where-Object { $_.config -ne 'SYNCHRONIZED' })
        if ($stale.Count -eq 0) { 'no service has a stale configuration; nothing to restart'; return }
        'services with a stale configuration:'
        $stale | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() }
        if (@($stale | Where-Object { $_.health -ne 'GOOD' }).Count -gt 0) { throw 'a service with a stale configuration is not healthy; restart it by hand first' }
        Start-MgrOperation 'restart stale instances' '/clusters/{cid}/commands/restart_expired_instances' $null -NeedsPassword
    }
    'Start' { if (-not $Service) { throw 'pass -Service' }; Start-MgrOperation "start $Service" ($svcPath + '/commands/start') $null }
    'Stop' { if (-not $Service) { throw 'pass -Service' }; Start-MgrOperation "stop $Service" ($svcPath + '/commands/stop') @{ cascadeUpper = [bool]$Cascade; upperServices = @() } -NeedsPassword }
    'Restart' { if (-not $Service) { throw 'pass -Service' }; Start-MgrOperation "restart $Service" ($svcPath + '/commands/restart') @{ cascadeUpper = [bool]$Cascade; upperServices = @() } -NeedsPassword }
    'RollingRestart' { if (-not $Service) { throw 'pass -Service' }; Start-MgrOperation "rolling restart $Service" ($svcPath + '/commands/rolling_restart') @{ cascadeUpper = [bool]$Cascade; upperServices = @() } -NeedsPassword }
    'RestartRole' {
        if (-not $Service -or -not $Role) { throw 'pass -Service and -Role' }
        $ids = @(Get-MgrInstances $api $Service -Role $Role | ForEach-Object { $_.id })
        if ($ids.Count -eq 0) { throw "no instance of role $Role in $Service" }
        'instances: ' + (($ids) -join ', ')
        Start-MgrOperation "restart role $Role of $Service" ($svcPath + '/instance_commands/restart') @{ instances = $ids } -NeedsPassword
    }
    { $_ -in 'RestartInstances', 'SyncInstances', 'StopInstances', 'StartInstances' } {
        if (-not $Service) { throw 'pass -Service' }
        if ($Role) { $ids = @(Get-MgrInstances $api $Service -Role $Role | ForEach-Object { $_.id }) } else { $ids = @($Instances.Split(',') | Where-Object { $_.Trim() }) }
        if ($ids.Count -eq 0) { throw 'no instance selected (pass -Instances <ids> or -Role <role>)' }
        'instances: ' + (($ids) -join ', ')
        $verb = $Action.Replace('Instances', '').ToLower()
        $needs = $verb -ne 'start' -and $verb -ne 'sync'
        Start-MgrOperation "$verb instances of $Service" ($svcPath + '/instance_commands/' + $(if ($verb -eq 'sync') { 'synchronize_config' } else { $verb })) @{ instances = $ids } -NeedsPassword:$needs
    }
    default { throw "unknown action '$Action'" }
}
