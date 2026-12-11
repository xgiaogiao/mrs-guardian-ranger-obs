param(
    [Parameter(Mandatory = $true)][string]$Cmd,
    [string]$User = '',
    [string]$PasswordFile = 'mgr_pass.txt',
    [int]$TimeoutSec = 600,
    [string]$RemoteHost = '',
    [string]$RemoteUser = '',
    [string]$CredDir = ''
)
# Run a Hadoop client command on the entry node as omm (built-in client /opt/Bigdata/client), optionally
# authenticated with kinit as -User first. The password is typed into kinit through the SSH stdin, so it
# never shows up on a command line; it is read from <cred dir>\-PasswordFile.
#
#   node-client.ps1 -User admin -PasswordFile mgr_pass.txt -Cmd 'hdfs dfs -ls obs://<OBS_FS>/'
#   node-client.ps1 -User <USER> -PasswordFile testuser_pass.txt -Cmd 'hdfs dfs -mkdir -p obs://<OBS_FS>/user/<USER>'
#   node-client.ps1 -Cmd 'ls /opt/Bigdata/client'          # no kinit
#
# Prints the command output followed by "exit=<code>". Long jobs (beeline inserts, spark-sql) should be started
# with nohup on the node and polled, not run through here.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
if (-not $CredDir) { if ($env:MRS_CRED_DIR) { $CredDir = $env:MRS_CRED_DIR } else { $CredDir = Join-Path $env:USERPROFILE '.mrs\cred' } }
if (-not $RemoteHost) { $RemoteHost = ([IO.File]::ReadAllText((Join-Path $CredDir 'node_host.txt'))).Trim() }
if (-not $RemoteUser) { $RemoteUser = ([IO.File]::ReadAllText((Join-Path $CredDir 'node_user.txt'))).Trim() }
$nodePass = ([IO.File]::ReadAllText((Join-Path $CredDir 'node_pass.txt'))).Trim()

$inner = 'source /opt/Bigdata/client/bigdata_env >/dev/null 2>&1; cd /tmp; '
if ($User) {
    $pwFile = Join-Path $CredDir $PasswordFile
    if (-not (Test-Path -LiteralPath $pwFile)) { throw "missing password file: $pwFile" }
    $userPass = ([IO.File]::ReadAllText($pwFile)).Trim()
    # every client runs as omm and would share one default ticket cache; use a private one so that the kdestroy
    # at the end (and a concurrent run with another user) cannot wipe a ticket someone else is using
    $ccache = '/tmp/krb5cc_mrs_' + [Guid]::NewGuid().ToString('N')
    $inner += 'export KRB5CCNAME=' + $ccache + '; kinit ' + $User + ' 2>&1 || { echo KINIT_FAILED; kdestroy >/dev/null 2>&1; rm -f ' + $ccache + '; exit 97; }; '
}
$inner += $Cmd + '; echo __EXIT=$?; kdestroy >/dev/null 2>&1; rm -f ${KRB5CCNAME:-/tmp/krb5cc_none}'
$quoted = "su - omm -c '" + $inner.Replace("'", "'\''") + "'"

Import-Module Posh-SSH
$sec = ConvertTo-SecureString $nodePass -AsPlainText -Force
$cred = New-Object Management.Automation.PSCredential($RemoteUser, $sec)
$sess = New-SSHSession -ComputerName $RemoteHost -Credential $cred -AcceptKey
try {
    # Posh-SSH 4.x only opens an interactive shell: send the command line, answer kinit's password prompt when
    # it shows up, then read until the exit marker. The terminal echoes typed text, but kinit switches echo
    # off for the password, so the password never appears in the transcript either.
    $stream = New-SSHShellStream -SSHSession $sess -Columns 2000 -Rows 50 -Width 2000 -Height 50 -BufferSize 1048576
    $sb = New-Object Text.StringBuilder
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $sent = $false; $answered = -not [bool]$User
    $done = $false
    while (-not $done -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if ($stream.DataAvailable) { $null = $sb.Append($stream.Read()) }
        $text = $sb.ToString() -replace "`r", ''
        if (-not $sent -and $text -match '[#$]\s*$') { $stream.WriteLine($quoted); $sent = $true; Start-Sleep -Milliseconds 300; continue }
        if ($sent -and -not $answered -and $text -match '(?m)^Password for ') { $stream.WriteLine($userPass); $answered = $true; Start-Sleep -Milliseconds 300; continue }
        if ($answered -and $text -match 'Password expired\.  You must change it now') { throw ('the password of {0} must be changed at first login: mgr-user.ps1 -Action ChangePassword -Name {0} -UserFile <name>_user.txt -PasswordFile <name>_pass.txt -SavePassword' -f $User) }
        if ($sent -and $text -match '__EXIT=(\d+)') { $done = $true; break }
        Start-Sleep -Milliseconds 200
    }
    if (-not $done) {
        $soFar = $sb.ToString() -replace "`r", ''
        if ($userPass) { $soFar = $soFar.Replace($userPass, '<password>') }
        throw ("remote command did not finish within {0} seconds; output so far:`n{1}" -f $TimeoutSec, $soFar)
    }
    $text = $sb.ToString() -replace "`r", ''
    $code = ''
    if ($text -match '__EXIT=(\d+)') { $code = $Matches[1] }
    # drop the login banner, the echoed (wrapped) command line and the trailing root prompt
    $lines = @($text -split "`n" | Where-Object { $_ -notmatch '^Last login:|su - omm -c |^\s*source /opt/Bigdata/client/bigdata_env|^\s*(dev|null|in |roy |=\$\?;|\|\|\s)' -and $_ -notmatch '^\s*\[root@' })
    $clean = ($lines -join "`n") -replace '__EXIT=\d+', ''
    $clean.TrimEnd()
    if ($code -ne '') { "exit=$code" }
}
finally { Remove-SSHSession $sess | Out-Null }
