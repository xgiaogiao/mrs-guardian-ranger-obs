param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Service = 'obs',
    [string]$Name = '',
    [int]$Id = 0,
    [string[]]$Groups = @(),
    [string[]]$Users = @(),
    [string[]]$Permissions = @('read', 'write'),
    [string[]]$Paths = @(),
    [string[]]$Database = @(),
    [string[]]$Table = @('*'),
    [string[]]$Column = @('*'),
    [string[]]$Catalog = @('hive'),
    [string[]]$Schema = @('*'),
    [string[]]$Url = @(),
    [string]$Description = '',
    [switch]$Replace,
    [string]$UserFile = 'rangeradmin_user.txt',
    [string]$PassFile = 'rangeradmin_pass.txt'
)
# Ranger policies through Ranger's own REST API (reached through the Manager gateway /mrsranger, single sign-on
# with the rangeradmin session). No browser. Only rangeradmin may write policies; admin is rejected by Ranger.
#
#   ranger-policy.ps1 -Action Services                     # Ranger services and their types
#   ranger-policy.ps1 -Action Defs                         # every service type with its resources
#   ranger-policy.ps1 -Action Def -Service obs              # resources / access types of one service type
#   ranger-policy.ps1 -Action List [-Service obs]
#   ranger-policy.ps1 -Action Get -Id 22            or:  -Action Get -Service obs -Name <policy name>
#
#   ranger-policy.ps1 -Action Create -Service obs -Name <GROUP>_user -Groups <GROUP> -Paths 'obs://<OBS_FS>/user/' -Permissions read,write
#   ranger-policy.ps1 -Action Create -Service Hive -Name hive_<GROUP> -Groups <GROUP> -Database <db> -Table '*' -Column '*' -Permissions select,update,create,drop,alter,index,lock,all
#   ranger-policy.ps1 -Action Create -Service Hive -Name hive_url_<GROUP> -Groups <GROUP> -Url 'obs://<OBS_FS>/<dir>/' -Permissions read,write
#   ranger-policy.ps1 -Action Create -Service HetuEngine -Name hetu_<GROUP> -Groups <GROUP> -Catalog hive -Schema '*' -Table '*' -Column '*' -Permissions select,insert,create,drop,delete,use,alter,show,update
#
#   ranger-policy.ps1 -Action Update -Id 22 -Groups <GROUP>            # add (or with -Replace: set) groups / paths
#   ranger-policy.ps1 -Action Update -Id 22 -Paths 'obs://<OBS_FS>/<dir>/'
#   ranger-policy.ps1 -Action Delete -Id 22
#
# OBS rules (official): groups only (no users), path = an existing directory that ends with '/', no '*' in it.
# Values are never printed; they come from the cred directory (rangeradmin_user.txt / rangeradmin_pass.txt).
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession -UserFile $UserFile -PassFile $PassFile
$origin = ([Uri]$api.Base).GetLeftPart([UriPartial]::Authority)
$ref = @{ Referer = "$origin/mrsranger/" }
function Rest($Path, [string]$Method = 'Get', $Body = $null) { return (Invoke-MgrApi $api ($origin + '/mrsranger/service/public/v2/api/' + $Path) -Method $Method -Body $Body -Headers $ref) }
function Split-List($Text) {
    # accepts 'a,b', @('a','b') or both mixed
    return @(@($Text) | ForEach-Object { ([string]$_).Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Build-Resources {
    $r = @{}
    switch ($Service.ToLower()) {
        'obs' { if (-not $Paths) { throw 'pass -Paths' }; $r['path'] = @{ values = @(Split-List $Paths); isExcludes = $false; isRecursive = $true } }
        'hacluster' { if (-not $Paths) { throw 'pass -Paths' }; $r['path'] = @{ values = @(Split-List $Paths); isExcludes = $false; isRecursive = $true } }
        'hive' {
            # table and column are part of a database policy by default: Ranger only matches table / column level
            # requests (select, insert...) against policies that carry those resource levels as well
            if ($Database) {
                $r['database'] = @{ values = @(Split-List $Database); isExcludes = $false; isRecursive = $false }
                if ($Table) { $r['table'] = @{ values = @(Split-List $Table); isExcludes = $false; isRecursive = $false } }
                if ($Column) { $r['column'] = @{ values = @(Split-List $Column); isExcludes = $false; isRecursive = $false } }
            }
            if ($Url) { $r['url'] = @{ values = @(Split-List $Url); isExcludes = $false; isRecursive = $true } }
        }
        'hetuengine' {
            $r['catalog'] = @{ values = @(Split-List $Catalog); isExcludes = $false; isRecursive = $false }
            $r['schema'] = @{ values = @(Split-List $Schema); isExcludes = $false; isRecursive = $false }
            $r['table'] = @{ values = @(Split-List $Table); isExcludes = $false; isRecursive = $false }
            $r['column'] = @{ values = @(Split-List $Column); isExcludes = $false; isRecursive = $false }
        }
        default { throw "unsupported service '$Service' (use obs, Hive, HetuEngine or hacluster)" }
    }
    return $r
}
function Show-Policies($List) {
    $List | Sort-Object service, name | ForEach-Object {
        $g = @($_.policyItems | ForEach-Object { $_.groups }) -join ','
        $u = @($_.policyItems | ForEach-Object { $_.users }) -join ','
        $a = @($_.policyItems | ForEach-Object { $_.accesses | ForEach-Object { $_.type } } | Sort-Object -Unique) -join ','
        $res = ($_.resources.PSObject.Properties | ForEach-Object { $_.Name + '=' + (@($_.Value.values) -join '|') }) -join ' ; '
        '{0,4}  {1,-11} {2,-34} groups=[{3}] users=[{4}] access=[{5}] enabled={6}' -f $_.id, $_.service, $_.name, $g, $u, $a, $_.isEnabled
        '      resources: ' + $res
    }
}
function Merge-Values($Existing, $Wanted, [bool]$DoReplace) {
    $e = @($Existing | Where-Object { $_ })
    if ($DoReplace) { return @(Split-List $Wanted) }
    foreach ($v in (Split-List $Wanted)) { if ($e -notcontains $v) { $e += $v } }
    return $e
}

switch ($Action) {
    'Services' { Rest 'service' | ForEach-Object { '{0,-12} id={1,-4} type={2,-8} enabled={3}' -f $_.name, $_.id, $_.type, $_.isEnabled } }
    'Defs' { Rest 'servicedef' | ForEach-Object { '{0,-12} resources: {1}' -f $_.name, (($_.resources | ForEach-Object { $_.name }) -join ', ') } }
    'Def' {
        $sd = Rest ('servicedef/name/' + $Service)
        'resources: ' + (($sd.resources | ForEach-Object { '{0} (recursive={1})' -f $_.name, $_.recursiveSupported }) -join ', ')
        'accesses: ' + (($sd.accessTypes | ForEach-Object { $_.name }) -join ', ')
    }
    'List' {
        $all = @(Rest 'policy')
        if ($Service) { $all = @($all | Where-Object { $_.service -eq $Service }) }
        'policies: {0}' -f $all.Count
        Show-Policies $all
    }
    'Get' {
        if ($Id) { $p = Rest ('policy/' + $Id) }
        else {
            if (-not $Name -or -not $Service) { throw 'pass -Id <id>  or  -Service <service> -Name <policy name>' }
            $p = @(Rest 'policy' | Where-Object { $_.service -eq $Service -and $_.name -eq $Name })
            if ($p.Count -eq 0) { throw "policy not found: $Service / $Name" }
            $p = $p[0]
        }
        $p | ConvertTo-Json -Depth 10
    }
    'Create' {
        if (-not $Name) { throw 'pass -Name' }
        $dup = @(Rest 'policy' | Where-Object { $_.name -eq $Name })
        if ($dup.Count -gt 0) { throw ('a policy named "{0}" already exists (id {1}, service {2}); use -Action Update or another name' -f $Name, $dup[0].id, $dup[0].service) }
        if (-not $Groups -and -not $Users) { throw 'pass -Groups and/or -Users' }
        $item = @{ accesses = @(Split-List $Permissions | ForEach-Object { @{ type = $_; isAllowed = $true } }); users = @(Split-List $Users); groups = @(Split-List $Groups); roles = @(); conditions = @(); delegateAdmin = $false }
        $body = @{ policyType = 0; policyPriority = 0; name = $Name; service = $Service; description = $(if ($Description) { $Description } else { $Name }); isAuditEnabled = $true; isEnabled = $true; resources = (Build-Resources); policyItems = @($item); denyPolicyItems = @(); allowExceptions = @(); denyExceptions = @(); dataMaskPolicyItems = @(); rowFilterPolicyItems = @(); options = @{}; validitySchedules = @(); policyLabels = @() }
        $p = Rest 'policy' 'Post' $body
        'created policy id={0} "{1}" service={2}' -f $p.id, $p.name, $p.service
        Show-Policies @($p)
    }
    'Update' {
        if (-not $Id) { throw 'pass -Id <policy id>' }
        $p = Rest ('policy/' + $Id)
        if ($Name) { $p.name = $Name }
        foreach ($resName in $p.resources.PSObject.Properties.Name) {
            $wanted = ''
            if ($resName -eq 'path') { $wanted = $Paths } elseif ($resName -eq 'url') { $wanted = $Url } elseif ($resName -eq 'database') { $wanted = $Database } elseif ($resName -eq 'table') { $wanted = $Table } elseif ($resName -eq 'column') { $wanted = $Column } elseif ($resName -eq 'schema') { $wanted = $Schema } elseif ($resName -eq 'catalog') { $wanted = $Catalog }
            if ($wanted) { $p.resources.$resName.values = @(Merge-Values $p.resources.$resName.values $wanted ([bool]$Replace)) }
        }
        $items = @($p.policyItems)
        if ($Groups -or $Users -or $PSBoundParameters.ContainsKey('Permissions')) {
            $item = @{ accesses = @(Split-List $Permissions | ForEach-Object { @{ type = $_; isAllowed = $true } }); users = @(Split-List $Users); groups = @(Split-List $Groups); roles = @(); conditions = @(); delegateAdmin = $false }
            if ($Replace) { $items = @($item) }
            else { $items += $item }
        }
        $p.policyItems = $items
        $r = Rest ('policy/' + $Id) 'Put' $p
        'updated policy id={0} "{1}" service={2} version={3}' -f $r.id, $r.name, $r.service, $r.version
        Show-Policies @($r)
    }
    'Delete' {
        if (-not $Id) { throw 'pass -Id <policy id>' }
        $p = Rest ('policy/' + $Id)
        'deleting policy id={0} "{1}" service={2}' -f $p.id, $p.name, $p.service
        $null = Rest ('policy/' + $Id) 'Delete'
        'deleted'
    }
    default { throw "unknown action '$Action'" }
}
