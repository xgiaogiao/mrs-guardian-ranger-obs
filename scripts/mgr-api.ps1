# mgr-api.ps1 -- thin client for the MRS Manager REST API (/mrsmanager/api/v2/...); no browser involved.
# Dot-source it:  . (Join-Path $PSScriptRoot 'mgr-api.ps1')
#
#   $api = New-MgrApiSession                                              # logs in with mgr_user.txt / mgr_pass.txt
#   Invoke-MgrApi $api '/clusters/{cid}/services/Guardian/configs'         # GET, returns parsed JSON
#   Invoke-MgrApi $api '/clusters/{cid}/commands' -Method Post -Body @{ ... }   # hashtable -> JSON body
#   Invoke-MgrApi $api '/clusters/{cid}/commands/123' -Raw                 # response text as is
#
# Login = CAS form (username / password / lt) + POST session/login_check. Every later request carries the token
# in the X-HW-FI-Auth-Token header AND in the FI_Auth_Token cookie; without the cookie Manager answers 403.
# Sessions are cached in <cred dir>\mgr_session_<user>.json and reused while they pass a probe call.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.

# credential directory: -CredDir of New-MgrApiSession > $env:MRS_CRED_DIR > %USERPROFILE%\.mrs\cred
# one user agent for every request: through the gateway (/mrsranger) a browser-like or WindowsPowerShell user agent
# gets an empty 400 from Ranger, and the CAS single sign-on session only works with the agent it was created with
$script:MgrUserAgent = 'mrs-skill/1.0 (mgr-api.ps1)'
# the gateway (/mrsranger) only starts the CAS single sign-on redirect for a browser-like agent
$script:MgrBrowserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36'

function Ensure-MgrGatewaySession([hashtable]$Session) {
    # Ranger sits behind the Knox gateway (/mrsranger), protected by CAS single sign-on. Two rules found by
    # trial: the gateway starts the single sign-on only for a browser-like user agent, and the Ranger
    # application behind it only accepts REST calls (in particular POST) from a non-browser agent.
    # So one browser-like GET opens the gateway session, then the real calls use the script's own agent.
    if ($Session.GatewayReady) { return }
    $origin = ([Uri]$Session.Base).GetLeftPart([UriPartial]::Authority)
    # the probe itself may be answered with an error status; the real request reports a failed single sign-on
    try { $null = Invoke-WebRequest -Uri ($origin + '/mrsranger/service/public/v2/api/servicedef') -UseBasicParsing -WebSession $Session.WebSession -MaximumRedirection 10 -UserAgent $script:MgrBrowserAgent -Headers @{ Accept = 'application/json' } } catch { }
    $Session.GatewayReady = $true
}
$script:ApiCredDir = if ($env:MRS_CRED_DIR) { $env:MRS_CRED_DIR } else { Join-Path $env:USERPROFILE '.mrs\cred' }

function Get-MgrBaseUrl([string]$Manager) {
    # Accepts https://host:9022, https://host:9022/ or https://host:9022/mrsmanager/ and returns the API base.
    if (-not $Manager) {
        if ($env:MRS_MANAGER) { $Manager = $env:MRS_MANAGER }
        elseif ($script:ApiCredDir -and (Test-Path -LiteralPath (Join-Path $script:ApiCredDir 'mgr_url.txt'))) { $Manager = ([IO.File]::ReadAllText((Join-Path $script:ApiCredDir 'mgr_url.txt'))).Trim() }
        else { $Manager = 'https://' + (Read-MgrCred 'node_host.txt') + ':9022' }    # the entry node is also the Manager node
    }
    $Manager = $Manager.TrimEnd('/')
    if ($Manager -notmatch '/mrsmanager$') { $Manager = $Manager + '/mrsmanager' }
    return $Manager
}

function Read-MgrCred([string]$File) {
    $p = Join-Path $script:ApiCredDir $File
    if (-not (Test-Path -LiteralPath $p)) { throw "missing credential file: $p" }
    return ([IO.File]::ReadAllText($p)).Trim()
}

function Initialize-MgrHttp {
    # self-signed cluster certificate, TLS 1.2, and no system proxy (a stale proxy variable breaks every call)
    if (-not ('MgrTrustAll' -as [type])) {
        Add-Type @"
using System.Net; using System.Security.Cryptography.X509Certificates;
public class MgrTrustAll : ICertificatePolicy { public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; } }
"@
    }
    [System.Net.ServicePointManager]::CertificatePolicy = New-Object MgrTrustAll
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    [System.Net.WebRequest]::DefaultWebProxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
    # .NET opens POSTs with "Expect: 100-continue"; the Knox gateway (/mrsranger, Jetty) answers those with 400
    [System.Net.ServicePointManager]::Expect100Continue = $false
}

function Invoke-MgrCasLogin {
    # CAS form login only. State: OK (ticket delivered), MUST_CHANGE_PASSWORD (first login: CAS sends no ticket
    # but a redirect stub to the change-password page) or FAILED (wrong password / locked).
    param([string]$Base, [string]$User, [string]$Pass)
    Initialize-MgrHttp
    $ws = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $r = Invoke-WebRequest -Uri "$Base/" -UseBasicParsing -WebSession $ws -MaximumRedirection 5 -UserAgent $script:MgrUserAgent
    $lt = [regex]::Match($r.Content, 'name="lt"\s+value="([^"]+)"').Groups[1].Value
    if (-not $lt) { throw 'could not find the lt field on the CAS login page' }
    $loginUrl = $r.BaseResponse.ResponseUri.AbsoluteUri
    $origin = ([Uri]$Base).GetLeftPart([UriPartial]::Authority)
    $form = @{ username = $User; password = $Pass; lt = $lt; _eventId = 'submit' }
    $r2 = Invoke-WebRequest -Uri $loginUrl -Method Post -Body $form -UseBasicParsing -WebSession $ws -MaximumRedirection 10 -Headers @{ Origin = $origin; Referer = $loginUrl } -UserAgent $script:MgrUserAgent
    $state = 'OK'
    if ($r2.BaseResponse.ResponseUri.AbsoluteUri -match '/mrscas/login') {
        $html = [Text.Encoding]::UTF8.GetString($r2.RawContentStream.ToArray())
        if ($html -match 'loginModifyPassword') { $state = 'MUST_CHANGE_PASSWORD' } else { $state = 'FAILED' }
    }
    return @{ State = $state; WebSession = $ws; LoginUrl = $loginUrl; Origin = $origin }
}

function Invoke-MgrLogin {
    # CAS form login + login_check; fills the session's WebSession (cookies), Token, ClusterId and ClusterName.
    param([hashtable]$S, [string]$Pass)
    $base = $S.Base
    $cas = Invoke-MgrCasLogin -Base $base -User $S.User -Pass $Pass
    if ($cas.State -eq 'FAILED') { throw ('Manager login failed for user {0}: wrong password or account locked' -f $S.User) }
    if ($cas.State -eq 'MUST_CHANGE_PASSWORD') { throw ('user {0} must change its password at first login: mgr-user.ps1 -Action ChangePassword -Name {0} -UserFile <name>_user.txt -PasswordFile <name>_pass.txt -SavePassword' -f $S.User) }
    $ws = $cas.WebSession
    $h = @{ 'X-Requested-With' = 'XMLHttpRequest'; 'X-HW-FI-Auth-Token' = ''; Accept = 'application/json, text/javascript, */*; q=0.01'; Referer = "$base/" }
    $lc = Invoke-RestMethod -Uri "$base/api/v2/session/login_check" -Method Post -Headers $h -WebSession $ws -ContentType 'application/json' -Body '' -UserAgent $script:MgrUserAgent
    if ($lc.needOTP) { throw 'Manager asks for a one-time password (OTP) for this user; API login is not possible' }
    if ($lc.pwdExpired) { throw ('password of {0} has expired; change it in Manager first' -f $S.User) }
    if (-not $lc.token) { throw 'session/login_check returned no token' }
    $token = [string]$lc.token
    # the token must also travel as a cookie (double submit); "lan" picks the language of messages
    $hostName = ([Uri]$base).Host
    $ws.Cookies.Add((New-Object Net.Cookie('FI_Auth_Token', $token, '/', $hostName)))
    $lan = if ($env:MRS_LAN) { $env:MRS_LAN } else { 'zh-cn' }
    $ws.Cookies.Add((New-Object Net.Cookie('lan', $lan, '/', $hostName)))
    $S.WebSession = $ws
    $S.Token = $token
    $u = Invoke-MgrApi $S '/session/user' -NoRetry
    if (-not $u.userName) { throw ('session/user did not return a user for {0}' -f $S.User) }
    Set-MgrClusterInfo $S
}

function Set-MgrClusterInfo([hashtable]$S) {
    # Loads the cluster id; users without the cluster privilege (e.g. rangeradmin) simply keep it empty.
    try {
        $cl = @(Invoke-MgrApi $S '/clusters' -NoRetry)
        if ($cl.Count -ge 1) { $S.ClusterId = $cl[0].id; $S.ClusterName = [string]$cl[0].name }
    } catch { $S.ClusterId = $null; $S.ClusterName = '' }
}

function Save-MgrApiSession([hashtable]$S) {
    # cookies of every gateway path: /mrscas (TGC = single sign-on ticket cookie) is what lets /mrsranger and
    # /component/... accept the session without a new login, so it has to survive the cache as well
    $origin = ([Uri]$S.Base).GetLeftPart([UriPartial]::Authority)
    $all = @{}
    foreach ($p in '/mrsmanager/', '/mrscas/', '/gateway/', '/mrsranger/', '/component/', '/') {
        foreach ($c in $S.WebSession.Cookies.GetCookies($origin + $p)) { if (-not $all.ContainsKey($c.Name)) { $all[$c.Name] = $c } }
    }
    $cookies = @($all.Values | ForEach-Object { @{ name = $_.Name; value = $_.Value; path = $_.Path; domain = $_.Domain } })
    $o = @{ time = (Get-Date).ToString('o'); user = $S.User; base = $S.Base; token = $S.Token; cookies = $cookies }
    [IO.File]::WriteAllText((Join-Path $S.CredDir ('mgr_session_' + $S.User + '.json')), ($o | ConvertTo-Json -Depth 5 -Compress))
}

function New-MgrApiSession {
    param(
        [string]$Manager = '',
        [string]$UserFile = 'mgr_user.txt',
        [string]$PassFile = 'mgr_pass.txt',
        [string]$CredDir = '',
        [string]$Password = '',           # given -> used instead of reading PassFile
        [switch]$Fresh                    # ignore the cached session and log in again
    )
    $ErrorActionPreference = 'Stop'
    if (-not $script:ApiCredDir) { $script:ApiCredDir = Join-Path $env:USERPROFILE '.mrs\cred' }
    if (-not $CredDir) { $CredDir = $script:ApiCredDir }
    $script:ApiCredDir = $CredDir
    Initialize-MgrHttp
    $s = @{ Base = (Get-MgrBaseUrl $Manager); CredDir = $CredDir; UserFile = $UserFile; PassFile = $PassFile; User = ''; WebSession = $null; Token = ''; ClusterId = $null; ClusterName = '' }
    $s.User = Read-MgrCred $UserFile
    $cache = Join-Path $CredDir ('mgr_session_' + $s.User + '.json')
    if (-not $Fresh -and (Test-Path -LiteralPath $cache)) {
        try {
            $c = [IO.File]::ReadAllText($cache) | ConvertFrom-Json
            if ($c.base -eq $s.Base -and ((Get-Date) - [DateTime]$c.time).TotalMinutes -lt 25) {
                $ws = New-Object Microsoft.PowerShell.Commands.WebRequestSession
                foreach ($k in @($c.cookies)) { $ws.Cookies.Add((New-Object Net.Cookie([string]$k.name, [string]$k.value, [string]$k.path, [string]$k.domain))) }
                $s.WebSession = $ws; $s.Token = [string]$c.token
                $u = Invoke-MgrApi $s '/session/user' -NoRetry
                if ($u -and $u.userName -eq $s.User) {
                    Set-MgrClusterInfo $s
                    return $s
                }
            }
        } catch { }
    }
    $s.WebSession = $null; $s.Token = ''
    if (-not $Password) { $Password = Read-MgrCred $PassFile }
    Invoke-MgrLogin -S $s -Pass $Password
    Save-MgrApiSession $s
    return $s
}

function Invoke-MgrApi {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Session,
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateSet('Get', 'Post', 'Put', 'Delete', 'Patch')][string]$Method = 'Get',
        $Body = $null,                           # hashtable / array -> JSON; string -> sent as is
        # no "; charset" here: Ranger behind the Knox gateway (/mrsranger) rejects such requests with an empty 404/400
        [string]$ContentType = 'application/json',
        [hashtable]$Query = @{},
        [hashtable]$Headers = @{},               # extra request headers
        [switch]$Raw,                            # return the response text instead of parsed JSON
        [switch]$NoRetry                         # do not re-login on 401/403 (used by the probe itself)
    )
    # {cid} in the path is replaced by the cluster id. Relative paths gain the /api/v2 prefix.
    $isGateway = $false
    if ($Path -match '^https?://') { $isGateway = -not $Path.StartsWith($Session.Base) }
    if ($isGateway) { Ensure-MgrGatewaySession $Session }
    if ($Path -notmatch '^https?://') {
        if (-not $Path.StartsWith('/')) { $Path = '/' + $Path }
        if ($Path -notmatch '^/api/') { $Path = '/api/v2' + $Path }
        $Path = $Session.Base + $Path
    }
    $url = $Path
    if ($url.Contains('{cid}')) {
        if (-not $Session.ClusterId) { Set-MgrClusterInfo $Session }
        if (-not $Session.ClusterId) { throw ('user {0} cannot read the cluster list; cluster-level API calls are not possible for it' -f $Session.User) }
        $url = $url.Replace('{cid}', [string]$Session.ClusterId)
    }
    if ($Query.Count -gt 0) {
        $url += '?' + (($Query.GetEnumerator() | ForEach-Object { '{0}={1}' -f [Uri]::EscapeDataString([string]$_.Key), [Uri]::EscapeDataString([string]$_.Value) }) -join '&')
    }
    $hdr = @{ 'X-Requested-With' = 'XMLHttpRequest'; 'X-HW-FI-Auth-Token' = $Session.Token; Accept = 'application/json, text/plain, */*'; Referer = ($Session.Base + '/') }
    foreach ($k in $Headers.Keys) { $hdr[$k] = $Headers[$k] }
    # a caller may replace the token header with its own (HSConsole wants the token of its session/token);
    # the retry after a re-login may only refresh the header when the caller did not override it
    $callerToken = $Headers.ContainsKey('X-HW-FI-Auth-Token')
    for ($try = 1; $try -le 2; $try++) {
        if (-not $callerToken) { $hdr['X-HW-FI-Auth-Token'] = $Session.Token }
        $a = @{ Uri = $url; Method = $Method; Headers = $hdr; WebSession = $Session.WebSession; UseBasicParsing = $true }
        # Ranger's Tomcat answers the default WindowsPowerShell user agent with 400; send a plain one
        $a.UserAgent = $script:MgrUserAgent
        if ($null -ne $Body) {
            if ($Body -is [string]) { $a.Body = $Body } else { $a.Body = (ConvertTo-Json $Body -Depth 30 -Compress) }
            $a.ContentType = $ContentType
        }
        try { $r = Invoke-WebRequest @a }
        catch {
            $resp = $_.Exception.Response
            $text = ''
            if ($resp) { try { $rd = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8); $text = $rd.ReadToEnd() } catch { } }
            $code = 0; if ($resp) { $code = [int]$resp.StatusCode }
            if (($code -eq 401 -or $code -eq 403) -and $try -eq 1 -and -not $NoRetry) {
                # session expired: log in again once and repeat
                Invoke-MgrLogin -S $Session -Pass (Read-MgrCred $Session.PassFile)
                Save-MgrApiSession $Session
                continue
            }
            $short = $url.Replace($Session.Base, '')
            $brief = ($text -replace '\s+', ' ').Trim()
            if ($brief.Length -gt 400) { $brief = $brief.Substring(0, 400) + '...' }
            throw ('Manager API {0} {1} -> HTTP {2} {3}' -f $Method, $short, $code, $brief)
        }
        $text = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
        $finalUrl = ''
        try { $finalUrl = $r.BaseResponse.ResponseUri.AbsoluteUri } catch { }
        if ($finalUrl -match '/mrscas/login') { throw ('Manager API {0} {1} -> redirected to the CAS login page: the session is not valid for this gateway path' -f $Method, ($url -replace [regex]::Escape($Session.Base), '')) }
        if ($Raw) { return $text }
        if ($text -match '^\s*[{[]') { return ($text | ConvertFrom-Json) }
        return $text
    }
}

function Get-MgrCommand([hashtable]$Session, $Id, [switch]$Details) {
    # Commands are addressed at the top level (no cluster id in the path).
    if ($Details) { return (Invoke-MgrApi $Session ('/commands/' + $Id) -Query @{ include_details = 'true' }) }
    return (Invoke-MgrApi $Session ('/commands/' + $Id))
}

function Wait-MgrCommand {
    # Polls a cluster command until it leaves INPROGRESS / ABORTING; throws unless the result is SUCCESS.
    param([hashtable]$Session, $Id, [int]$TimeoutSec = 3600, [int]$PollSec = 5, [switch]$Quiet)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $c = Get-MgrCommand $Session $Id
        $line = '{0} {1}%' -f $c.state, $c.progress
        if ($line -ne $last -and -not $Quiet) { ('  [{0:mm\:ss}] {1}' -f $sw.Elapsed, $line); $last = $line }
        if ($c.state -ne 'INPROGRESS' -and $c.state -ne 'ABORTING') {
            # configuration commands report state=SUCCESS with an empty result; operation commands end as
            # FINISHED with result=SUCCESS / FAILED
            $result = [string]$c.result
            $ok = ($c.state -eq 'SUCCESS') -or ($c.state -eq 'FINISHED' -and $result -eq 'SUCCESS')
            if (-not $ok) { throw ('command {0} ended as {1} / {2}' -f $Id, $c.state, $result) }
            return $c
        }
        Start-Sleep -Seconds $PollSec
    }
    throw ('command {0} still running after {1}s' -f $Id, $TimeoutSec)
}

function Get-MgrServices([hashtable]$Session) {
    return @(Invoke-MgrApi $Session '/clusters/{cid}/service_list')
}

function Get-MgrParam {
    # Flat view of a service configuration: one object per parameter with its role and file.
    #   Get-MgrParam $api Guardian | Where-Object { $_.name -like 'fs.obs*' }
    param([hashtable]$Session, [string]$Service)
    $cfg = Invoke-MgrApi $Session ('/clusters/{cid}/services/' + $Service + '/configs')
    $out = @()
    foreach ($p in @($cfg.configurations | Where-Object { $_ })) { $out += [pscustomobject]@{ role = ''; name = [string]$p.name; value = [string]$p.value; type = [string]$p.valueType; file = [string]$p.configFile; class = [string]$p.classification; scope = [string]$p.scope; readonly = [string]$p.readonly } }
    foreach ($role in @($cfg.rolesConfigurations | Where-Object { $_ })) {
        $groups = @($role.configurations) + @($role.instanceGroupsConfigurations | Where-Object { $_ } | ForEach-Object { $_.configurations })
        foreach ($grp in @($groups | Where-Object { $_ })) {
            foreach ($p in @($grp | Where-Object { $_ })) { $out += [pscustomobject]@{ role = [string]$role.name; name = [string]$p.name; value = [string]$p.value; type = [string]$p.valueType; file = [string]$p.configFile; class = [string]$p.classification; scope = [string]$p.scope; readonly = [string]$p.readonly } }
        }
    }
    return $out
}

function ConvertTo-MgrEncoded([string]$Text) {
    # The Manager front-end sends passwords as <123 random chars><base64><125 random chars> and flags the value
    # with isEncoded=true (operation-auth header, password fields). Mirror that format exactly.
    $alphabet = '1234567890abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ=$@#*!'.ToCharArray()
    $rnd = New-Object System.Random
    $pre = -join (1..123 | ForEach-Object { $alphabet[$rnd.Next($alphabet.Length)] })
    $post = -join (1..125 | ForEach-Object { $alphabet[$rnd.Next($alphabet.Length)] })
    return $pre + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)) + $post
}

function Get-MgrOpAuthHeaders([hashtable]$Session) {
    # Extra headers that authorize a dangerous operation (restart, stop, password reset): the operating
    # user's own password. Pass the result to Invoke-MgrApi -Headers.
    return @{ 'operation-auth' = (ConvertTo-MgrEncoded (Read-MgrCred $Session.PassFile)); isEncoded = 'true' }
}

function Get-MgrInstances([hashtable]$Session, [string]$Service, [string]$Role = '') {
    $all = @()
    $offset = 0
    do {
        $page = Invoke-MgrApi $Session ('/clusters/{cid}/services/' + $Service + '/instances') -Query @{ limit = 100; offset = $offset }
        $list = @($page.instances | Where-Object { $_ })
        $all += $list
        $offset += 100
    } while ($list.Count -eq 100)
    if ($Role) { $all = @($all | Where-Object { $_.roleName -eq $Role }) }
    return $all
}

function Get-MgrServiceStatus([hashtable]$Session) {
    # One line per service: health, config state, instance counts, host list of each role.
    $r = Invoke-MgrApi $Session '/clusters/{cid}/services' -Query @{ no_page = 'true' }
    return @($r.services | ForEach-Object {
        [pscustomobject]@{ name = $_.name; health = $_.runningStatus; config = $_.configStatus; roles = (@($_.roleList | ForEach-Object { $_.name }) -join ', '); maintenance = $_.maintenanceMode }
    })
}

function Show-MgrCommandResult($Command, [int]$Tail = 0) {
    # Prints the steps of a command (state, progress); with -Tail also the last N lines of each step's log.
    # When a step did not succeed its log tail is always printed. Returns $true when every step succeeded.
    $ok = $true
    foreach ($s in @($Command.steps | Where-Object { $_ })) {
        $title = [string]$s.title; if (-not $title) { $title = [string]$s.name }
        '  step [{0}] {1} {2}%  {3}' -f $s.state, $title, $s.progress, $s.name
        $good = ($s.state -eq 'SUCCESS') -or ($s.state -eq 'FINISHED')
        if (-not $good) { $ok = $false }
        $log = [string]$s.detailMessage
        if ($log -and (($Tail -gt 0) -or -not $good)) {
            $n = $Tail; if ($n -le 0) { $n = 25 }
            $lines = @($log -split "`n" | Where-Object { $_.Trim() })
            $lines | Select-Object -Last $n | ForEach-Object { '      ' + $_.TrimEnd() }
        }
    }
    if ($Command.errorDescription) { '  error: ' + $Command.errorDescription; $ok = $false }
    return $ok
}
