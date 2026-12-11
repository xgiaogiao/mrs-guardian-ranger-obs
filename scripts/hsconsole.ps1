param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Tenant = '',
    [string]$Id = '',
    [int]$CnCount = 1,
    [int]$CnMemoryMB = 5120,
    [int]$CnVcores = 1,
    [int]$WorkerCount = 1,
    [int]$WorkerMemoryMB = 10240,
    [int]$WorkerVcores = 1,
    [int]$DeployTimeoutSec = 0,
    [switch]$NoStart,
    [switch]$Wait,
    [int]$TimeoutSec = 900,
    [int]$PollSec = 10,
    [string]$State = 'RUNNING',
    [string]$Instance = '',
    [string]$UserFile = 'testuser_user.txt',
    [string]$PassFile = 'testuser_pass.txt',
    [switch]$Confirmed
)
# HetuEngine compute instances through the HSConsole REST API (no browser).
#
#   hsconsole.ps1 -Action Whoami                       # the acting user and the tenants it may use
#   hsconsole.ps1 -Action Tenants                      # compute instances per tenant
#   hsconsole.ps1 -Action List [-Tenant x]             # compute instances with state and container counts
#   hsconsole.ps1 -Action Create -Tenant <TENANT> -Confirmed [-Wait]
#   hsconsole.ps1 -Action Start|Stop|Restart -Id <id> -Confirmed
#   hsconsole.ps1 -Action Delete -Id <id> -Confirmed
#   hsconsole.ps1 -Action Wait [-Tenant x] [-State RUNNING]
#
# A compute instance is a Yarn application that keeps Coordinator / Worker containers running, so creating,
# stopping or deleting one is a real change of the cluster: the skill asks the user first, and every write
# action refuses to run without -Confirmed. Without it the planned operation is printed and nothing happens.
#
# -CnCount / -CnMemoryMB / -CnVcores          Coordinator containers, memory per container (MB), vcores per container
# -WorkerCount / -WorkerMemoryMB / -WorkerVcores   Worker containers, same units
# Defaults are one Coordinator of 5 GB and one Worker of 10 GB (about 15 GB of Yarn memory). The JVM heap
# options are taken from the cluster's own HSConsole default configuration, which matches these sizes.
#
# The acting user must belong to the Manager groups hetuadmin and hetuuser and be bound to the tenant's role
# (mgr-user.ps1 -Action Set -AddGroups 'hetuadmin,hetuuser' -AddRoles <tenant>); HSConsole needs a few minutes
# to pick such a change up. Default identity: testuser_user.txt / testuser_pass.txt of the cred directory.
# The HSConsole instance id in the URL (/component/HetuEngine/HSConsole/<id>/) is looked up with the Manager
# admin session unless -Instance is given.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession -UserFile $UserFile -PassFile $PassFile
$origin = ([Uri]$api.Base).GetLeftPart([UriPartial]::Authority)
if (-not $Instance) {
    $admin = New-MgrApiSession -UserFile mgr_user.txt -PassFile mgr_pass.txt
    $hs = @(Get-MgrInstances $admin HetuEngine -Role HSConsole | Where-Object { $_.runningStatus -eq 'GOOD' } | Sort-Object { [int]$_.id })
    if ($hs.Count -eq 0) { throw 'no healthy HSConsole instance found; pass -Instance <id>' }
    $Instance = [string]$hs[0].id
}
$root = $origin + '/component/HetuEngine/HSConsole/' + $Instance + '/'
$script:HsToken = ''

function Get-HsToken {
    $script:HsToken = [string](Invoke-MgrApi $api ($root + 'v1/hsconsole/session/token')).token
    if (-not $script:HsToken) { throw 'HSConsole did not return a session token' }
}
function Invoke-Hs([string]$Path, [string]$Method = 'Get', $Body = $null) {
    # every HSConsole request carries its own session token (the page gets it from session/token first)
    if (-not $script:HsToken) { Get-HsToken }
    $extra = @{ 'X-HW-FI-Auth-Token' = $script:HsToken; 'X-Language' = 'zh-cn' }
    $r = $null
    try { $r = Invoke-MgrApi $api ($root + 'v1/hsconsole/' + $Path) -Method $Method -Body $Body -Headers $extra -NoRetry }
    catch {
        # the token may have expired: take a new one and try once more before giving up
        Get-HsToken
        $r = Invoke-MgrApi $api ($root + 'v1/hsconsole/' + $Path) -Method $Method -Body $Body -Headers $extra -NoRetry
    }
    if ($r.result -ne 'success') { throw ('HSConsole {0} {1} failed: result={2} code={3} msg={4}' -f $Method, $Path, $r.result, $r.code, $r.msg) }
    return $r.content
}
function Get-HsInstances([string]$OfTenant) {
    $c = Invoke-Hs ('clusters?page=0&size=100' + $(if ($OfTenant) { '&tenant=' + [Uri]::EscapeDataString($OfTenant) } else { '' }))
    # container counts come per tenant name: running = configured - not started
    $counts = @{}
    try { foreach ($n in @(Invoke-Hs 'clusters/cnworker_num')) { $counts[[string]$n.clusterName] = $n } } catch { }
    $list = @($c.clusters | Where-Object { $_ })
    foreach ($i in $list) {
        $n = $counts[[string]$i.name]
        $src = $i.computerClusterSource
        $cnRun = '?'; $wkRun = '?'
        if ($n) { $cnRun = [int]$n.cnNum - [int]$n.cnNotStartNum; $wkRun = [int]$n.workerNum - [int]$n.workerNotStartNum }
        $i | Add-Member -NotePropertyName cn -NotePropertyValue ('{0}/{1}' -f $cnRun, $src.cn) -Force
        $i | Add-Member -NotePropertyName worker -NotePropertyValue ('{0}/{1}' -f $wkRun, $src.initWorker) -Force
        $i | Add-Member -NotePropertyName memoryMB -NotePropertyValue ([int]$src.cnMemory * [int]$src.cn + [int]$src.workerMemory * [int]$src.initWorker) -Force
    }
    return [pscustomobject]@{ total = $c.total; items = $list }
}
function Show-HsInstances($Set) {
    if ($Set.total -eq 0 -or @($Set.items).Count -eq 0) { 'no compute instance'; return }
    'columns cn / worker show running/configured containers'
    $Set.items | Select-Object computerClusterId, tenant, state, cn, worker, memoryMB, startTime | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() }
}
function Assert-Confirmed([string]$What) {
    # prints the notice on screen and returns $true when the command must stop here
    if ($Confirmed) { return $false }
    Write-Host ('NOT EXECUTED: {0}' -f $What)
    Write-Host 'Creating, stopping or deleting a compute instance takes or releases Yarn resources. Explain the options to the user,'
    Write-Host 'get an explicit decision, then repeat the command with -Confirmed.'
    return $true
}
function Wait-Hs([string]$OfTenant, [int]$LimitSec) {
    # polls the instance list until one of the tenant reaches $State; starting takes about three minutes
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    $seenAlive = @{}
    while ($sw.Elapsed.TotalSeconds -lt $LimitSec) {
        $set = Get-HsInstances $OfTenant
        $line = (@($set.items | ForEach-Object { '{0}:{1}' -f $_.computerClusterId, $_.state }) -join ', ')
        if ($line -ne $last) { '  [{0:mm\:ss}] {1}' -f $sw.Elapsed, $line; $last = $line }
        if (@($set.items | Where-Object { $_.state -eq $State }).Count -gt 0) { Show-HsInstances $set; return }
        foreach ($i in @($set.items)) {
            if ($i.state -match 'STARTING|CREATING|RUNNING|RESTARTING') { $seenAlive[[string]$i.computerClusterId] = $true }
            $failed = ($i.state -eq 'ERROR') -or ($State -eq 'RUNNING' -and $i.state -eq 'STOPPED' -and $seenAlive[[string]$i.computerClusterId])
            if ($failed) { Show-HsInstances $set; throw ('compute instance {0} ended in state {1}' -f $i.computerClusterId, $i.state) }
        }
        Start-Sleep -Seconds $PollSec
    }
    Show-HsInstances (Get-HsInstances $OfTenant)
    throw "no compute instance reached state $State within $LimitSec seconds"
}

switch ($Action) {
    'Whoami' {
        $u = Invoke-Hs 'clusters/user_info'
        $t = Invoke-Hs 'clusters/tenants'
        'user {0}: HSConsole role = {1}' -f $u.user, $u.auth
        # clusters/tenants maps each tenant to "a new instance may be created here": false once it has one
        'tenants: ' + ((@($t.PSObject.Properties) | Sort-Object Name | ForEach-Object { $_.Name + $(if ($_.Value) { '' } else { ' (already has a compute instance)' }) }) -join ', ')
        if ($u.auth -ne 'admin') { 'note: "admin" requires the Manager groups hetuadmin + hetuuser and the tenant role; HSConsole needs a few minutes to notice a change' }
    }
    'Tenants' {
        $c = Invoke-Hs 'clusters/tenant_info?sort=asc&condition=tenant&size=50&page=0&filterType=tenant&filterContent='
        if (@($c.tenants).Count -eq 0) { 'no compute instance' } else { $c.tenants | Select-Object tenant, clusterCount, runningCount, stoppedCount, errorCount, totalMemory | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() } }
    }
    'List' { Show-HsInstances (Get-HsInstances $Tenant) }
    'Create' {
        if (-not $Tenant) { throw 'pass -Tenant' }
        if ($CnCount -lt 1 -or $WorkerCount -lt 1) { throw 'CnCount and WorkerCount must be at least 1' }
        $gb = [math]::Round(($CnCount * $CnMemoryMB + $WorkerCount * $WorkerMemoryMB) / 1024.0, 1)
        $what = 'create a compute instance in tenant "{0}": {1} Coordinator x {2} MB / {3} vcore, {4} Worker x {5} MB / {6} vcore (about {7} GB of Yarn memory), start now = {8}' -f $Tenant, $CnCount, $CnMemoryMB, $CnVcores, $WorkerCount, $WorkerMemoryMB, $WorkerVcores, $gb, (-not $NoStart)
        if (Assert-Confirmed $what) { return }
        $u = Invoke-Hs 'clusters/user_info'
        if ($u.auth -ne 'admin') { throw ('user {0} is not an HSConsole admin (auth={1}); add hetuadmin / hetuuser and the tenant role, then wait a few minutes' -f $u.user, $u.auth) }
        $t = Invoke-Hs 'clusters/tenants'
        if (-not ($t.PSObject.Properties[$Tenant] -and $t.$Tenant)) {
            $free = @($t.PSObject.Properties | Where-Object { $_.Value } | ForEach-Object { $_.Name })
            throw ('a new compute instance cannot be created in tenant "{0}" for {1}: the tenant already has one, or the user is not bound to it. Tenants without an instance: {2}' -f $Tenant, $u.user, ($free -join ', '))
        }
        $dc = Invoke-Hs 'clusters/default_config'
        if ($dc -is [string]) { $dc = $dc | ConvertFrom-Json }
        $body = @{
            flexType = 'MANUAL'; tenant = $Tenant; instanceNum = 1
            deployTimeoutSec = $(if ($DeployTimeoutSec -gt 0) { $DeployTimeoutSec } else { [int]$dc.yarnHetuserverEngineDeployTimeoutSec })
            cnMemory = $CnMemoryMB; cn = $CnCount; cnVcores = $CnVcores
            workerMemory = $WorkerMemoryMB; workerVcores = $WorkerVcores
            openDynamic = $false; maintenanceInstance = $false; queryRatio = 0.7; start = (-not $NoStart)
            seniorConfig = @{ customizeConfig = @{
                'coordinator.jvm.config' = @{ extraJavaOptions = [string]$dc.yarnHetuserverEngineCoordinatorJvm }
                'worker.jvm.config' = @{ extraJavaOptions = [string]$dc.yarnHetuserverEngineWorkerJvm }
            } }
            initWorker = $WorkerCount; curWorker = $WorkerCount; targetWorker = $WorkerCount
        }
        $null = Invoke-Hs 'clusters/config' 'Post' $body
        'submitted: compute instance for tenant {0}' -f $Tenant
        if ($Wait -or -not $NoStart) { Wait-Hs $Tenant $TimeoutSec }
    }
    { $_ -in 'Start', 'Stop', 'Restart', 'Delete' } {
        if (-not $Id) { throw 'pass -Id <compute instance id>' }
        $verb = $_.ToLower()
        if (Assert-Confirmed ("{0} compute instance {1}" -f $verb, $Id)) { return }
        if ($verb -eq 'delete') { $null = Invoke-Hs ('clusters/' + $Id + '/delete') 'Delete' } else { $null = Invoke-Hs ('clusters/' + $Id + '/' + $verb) 'Post' }
        '{0}: {1} submitted for compute instance {2}' -f $_, $verb, $Id
    }
    'Wait' { Wait-Hs $Tenant $TimeoutSec }
    default { throw "unknown action '$Action'" }
}
