param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string[]]$Services = @(),
    [string]$Path = '/tmp/FusionInsight-Client/',
    [string]$Platform = 'x86_64',
    [switch]$ConfigOnly,
    [switch]$NoWait,
    [int]$TimeoutSec = 3600
)
# Download a client package to the Manager node ("server side") through the Manager REST API (no browser).
#
#   mgr-client.ps1 -Action Platforms                         # platforms the cluster can build a client for
#   mgr-client.ps1 -Action Create -Services HetuEngine       # full client, selected components only (smaller)
#   mgr-client.ps1 -Action Create                            # full client, all components (large)
#   mgr-client.ps1 -Action Create -ConfigOnly                # configuration package only
#
# The result is a directory on the OMS node (default /tmp/FusionInsight-Client/, printed at the end): an outer
# tar, inside it the ...ClientConfig directory that holds install.sh. Generating a full client takes several
# minutes (all components: much longer); the script polls the progress until it is done unless -NoWait is given.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$api = New-MgrApiSession

switch ($Action) {
    'Platforms' { Invoke-MgrApi $api '/clusters/{cid}/client/platforms' | ForEach-Object { '{0}  supported={1}' -f $_.platform, $_.supported } }
    'Create' {
        if (-not $Path.EndsWith('/')) { $Path += '/' }
        $body = @{
            clientType = $(if ($ConfigOnly) { 'CONFIG_ONLY' } else { 'X86_ALL_IN_ONE' })
            services = @($Services | Where-Object { $_ })
            platform = $Platform
            creationPath = $Path
            retainOnServer = $true
            downloadToRemote = $false
            downloadClientToRemote = @{ remoteIp = ''; remotePort = ''; remoteUserName = ''; remotePwd = ''; remoteClientPath = ''; privateKeyLocation = '' }
            autoDeploy = $false
            deployPath = ''
        }
        $r = Invoke-MgrApi $api '/clusters/{cid}/client/create_asyn' -Method Post -Body $body
        if (-not $r.clientId) { ($r | ConvertTo-Json -Depth 4 -Compress); throw 'Manager did not return a client id' }
        'client task {0}: type={1} services=[{2}] path={3}' -f $r.clientId, $body.clientType, ($Services -join ','), $Path
        if ($NoWait) { return }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $last = -1
        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
            $p = Invoke-MgrApi $api ('/clusters/{cid}/client/progress/' + $r.clientId)
            if ([int]$p.progress -ne $last) { '  [{0:mm\:ss}] {1}%' -f $sw.Elapsed, $p.progress; $last = [int]$p.progress }
            if ([int]$p.progress -ge 100) {
                'state: {0}' -f $p.state
                if ($p.clientInfo) { 'server: {0}   path: {1}   name: {2}' -f $p.clientInfo.serverIp, $p.clientInfo.clientPath, $p.clientInfo.clientName }
                if ($p.state -ne 'SUCCESS') { throw ('client generation ended as ' + $p.state) }
                return
            }
            Start-Sleep -Seconds 5
        }
        throw "client generation did not finish within $TimeoutSec seconds"
    }
    default { throw "unknown action '$Action'" }
}
