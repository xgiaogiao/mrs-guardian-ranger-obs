param(
    [string]$Cmd = '',
    [string]$ScriptFile = '',
    [string]$RemoteHost = '',
    [string]$RemoteUser = '',
    [string]$PassFile = '',
    [string]$CredDir = '',
    [int]$TimeoutSec = 120,
    [switch]$AsBase64
)
# Run a shell command on a remote Linux host (MRS node) over SSH with password auth (Posh-SSH).
#
#   mrs-ssh.ps1 -Cmd "hostname; cat /etc/hosts"
#   mrs-ssh.ps1 -ScriptFile C:\path\to\script.sh            # sends the file content as the command
#   mrs-ssh.ps1 -Cmd @'
#   ...multi-line bash...
#   '@
#
# Connection info is read from plain text files (one value per file) in CredDir, so passwords
# never appear on a command line or in a skill file:
#   node_host.txt  node_user.txt  node_pass.txt
# CredDir resolution order: -CredDir, $env:MRS_CRED_DIR, %USERPROFILE%\.mrs\cred
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
if ($ScriptFile -and -not $Cmd) { $Cmd = [IO.File]::ReadAllText($ScriptFile) }
if (-not $Cmd) { throw 'Provide -Cmd or -ScriptFile.' }

if (-not $CredDir) {
    if ($env:MRS_CRED_DIR) { $CredDir = $env:MRS_CRED_DIR } else { $CredDir = Join-Path $env:USERPROFILE '.mrs\cred' }
}
$read = {
    param($name)
    $p = Join-Path $CredDir $name
    if (Test-Path -LiteralPath $p) { return ([IO.File]::ReadAllText($p)).Trim() }
    return ''
}
if (-not $RemoteHost) { $RemoteHost = & $read 'node_host.txt' }
if (-not $RemoteUser) { $RemoteUser = & $read 'node_user.txt' }
if (-not $PassFile) { $PassFile = Join-Path $CredDir 'node_pass.txt' }
if (-not $RemoteHost -or -not $RemoteUser -or -not (Test-Path -LiteralPath $PassFile)) {
    throw "Missing connection info. Expected node_host.txt / node_user.txt / node_pass.txt in $CredDir (or pass -RemoteHost/-RemoteUser/-PassFile)."
}
$pass = ([IO.File]::ReadAllText($PassFile)).Trim()

# Non-ASCII in the command would be mangled by the SSH channel on some codepages; ship it base64-encoded
# and decode on the far side when -AsBase64 is set (or when the command is not pure ASCII).
$bytes = [Text.Encoding]::UTF8.GetBytes($Cmd)
$needB64 = $AsBase64 -or (@($bytes | Where-Object { $_ -gt 127 }).Count -gt 0)
if ($needB64) {
    $b64 = [Convert]::ToBase64String($bytes)
    $Cmd = "echo $b64 | base64 -d | bash"
}

Import-Module Posh-SSH
$sec = ConvertTo-SecureString $pass -AsPlainText -Force
$cred = New-Object Management.Automation.PSCredential($RemoteUser, $sec)
$sess = New-SSHSession -ComputerName $RemoteHost -Credential $cred -AcceptKey
try {
    $r = Invoke-SSHCommand -SSHSession $sess -Command $Cmd -TimeOut $TimeoutSec
    $r.Output
    if ($r.Error) { '--- stderr ---'; $r.Error }
    "exit=$($r.ExitStatus)"
}
finally {
    Remove-SSHSession $sess | Out-Null
}
