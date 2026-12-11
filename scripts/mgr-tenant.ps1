param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Name = '',
    [int]$Capacity = 20,
    [int]$MaxCapacity = 100,
    [string]$Description = '',
    [string]$Parent = ''
)
# Tenants (resource pools) of MRS Manager through its REST API (no browser).
#
#   mgr-tenant.ps1 -Action List                         # tenants of the cluster
#   mgr-tenant.ps1 -Action Queues                       # Yarn queue of every tenant
#   mgr-tenant.ps1 -Action Get -Name default
#   mgr-tenant.ps1 -Action Create -Name <TENANT> -Capacity 20 [-Parent <tenant>] [-Description '...']
#
# A new tenant is a leaf tenant with a Yarn computing resource and no storage resource (nothing is created
# on HDFS). Creating it also creates a Manager role with the same name; bind it to the users that should use it
# (mgr-user.ps1 -Action Set -AddRoles <tenant>).
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession

function Get-TenantTree {
    $r = Invoke-MgrApi $api '/tenant/tenants' -Query @{ with_resources = 'false'; with_resources_pool_name = '' }
    $list = @($r.tenants | Where-Object { $_ })
    foreach ($c in @($r | Where-Object { $_ -is [array] })) { $list += @($c.tenants) }
    return $list
}

switch ($Action) {
    'List' {
        Get-TenantTree | Select-Object name, id, leafTenant, status, description | Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { $_.TrimEnd() }
    }
    'Queues' {
        $r = Invoke-MgrApi $api '/clusters/{cid}/tenants/queue_config_by_page/super_scheduler' -Query @{ parent_tenant_name = ''; limit = 100; offset = 0; filter = ''; with_launcher_job = 'true' }
        $r.queues | Select-Object tenantName, queueName, status, @{n = 'running'; e = { $_.queueConfigs.runningApplications }} | Format-Table -AutoSize | Out-String -Width 200 | ForEach-Object { $_.TrimEnd() }
    }
    'Get' {
        if (-not $Name) { throw 'pass -Name' }
        $t = @(Get-TenantTree | Where-Object { $_.name -eq $Name })[0]
        if (-not $t) { throw "tenant not found: $Name" }
        $full = Invoke-MgrApi $api ('/clusters/{cid}/tenants/' + $t.id)
        $full | ConvertTo-Json -Depth 10
    }
    'Create' {
        if (-not $Name) { throw 'pass -Name' }
        if ($Name -notmatch '^[_a-zA-Z0-9]+$') { throw 'tenant name: letters, digits and underscore only' }
        $tree = Get-TenantTree
        if (@($tree | Where-Object { $_.name -eq $Name }).Count -gt 0) { throw "tenant already exists: $Name" }
        $parentId = ''
        if ($Parent) {
            $p = @($tree | Where-Object { $_.name -eq $Parent })[0]
            if (-not $p) { throw "parent tenant not found: $Parent" }
            $parentId = [string]$p.id
        }
        $mode = Invoke-MgrApi $api '/clusters/{cid}/tenants/calc_resource/scheduler_mode'
        $sched = [string]$mode.schedulerMode
        if ($sched -eq 'SUPER') {
            $alloc = @{ resourceWeight = $Capacity; minResourcePercent = $Capacity; maxCpuVCores = 0; maxResourcePercent = $(if ($Capacity -eq 0) { 0 } else { 100 }); maxResourceValue = 0; minCpuVCores = 0; minResourceValue = 0; reservedCpuVCores = 0; reservedResourcePercent = 0; reservedResourceValue = 0 }
            $calc = @{ capacitySchedulerProperties = @{}; resourceType = 'CALC_RESOURCE'; relationType = 'SHARE'; configMode = 'SUPER'; serviceName = 'Yarn'; superSchedulerProperties = @{ resourceAllocations = @(@{ resourceAllocation = $alloc }) } }
        }
        elseif ($sched -eq 'CAPACITY') {
            $calc = @{ superSchedulerProperties = @{}; resourceType = 'CALC_RESOURCE'; relationType = 'SHARE'; configMode = 'CAPACITY'; serviceName = 'Yarn'; capacitySchedulerProperties = @{ resourceAllocation = @(@{ capacity = $Capacity; maxCapacity = $MaxCapacity }) } }
        }
        else { throw "unknown Yarn scheduler mode '$sched'" }
        $body = @{ name = $Name; id = ''; description = $Description; childrenTenant = @(); hasChildren = $false; leafTenant = $true; parentId = $parentId; resourceModel = @{ calcResource = $calc; serviceResources = @(); storageResource = @() } }
        $null = Invoke-MgrApi $api '/clusters/{cid}/tenants' -Method Post -Body $body
        $t = @((Get-TenantTree) | Where-Object { $_.name -eq $Name })[0]
        if (-not $t) { throw "tenant $Name was not created (not in the tenant list)" }
        'tenant {0} created: id={1} leaf={2} status={3} role={4} ({5} scheduler, capacity {6}%)' -f $t.name, $t.id, $t.leafTenant, $t.status, $t.roleName, $sched, $Capacity
        'Yarn queue: root.{0}' -f $t.name
    }
    default { throw "unknown action '$Action'" }
}
