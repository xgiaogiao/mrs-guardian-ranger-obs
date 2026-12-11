param(
    [Parameter(Mandatory = $true)][string]$ManagerUrl,
    [string]$Profile = 'mrs-mgr',
    [string]$CredDir = '',
    [string]$Session = 'mrs-mgr',
    [switch]$KeepProxy
)
# Log in to the MRS Manager (CAS login page) with the agent-browser auth vault.
#
#   ab-login.ps1 -ManagerUrl https://<EIP>:9022/mrsmanager/
#
# The Manager account is read from mgr_user.txt / mgr_pass.txt in CredDir. The password goes to
# `agent-browser auth save --password-stdin` through a cmd.exe pipe: piping from PowerShell 5.1
# does not reach the CLI's stdin ("Failed to read password from stdin"). It is stored encrypted in
# agent-browser's own vault (run `agent-browser auth delete <Profile>` to remove it).
$ErrorActionPreference = 'Stop'
if (-not $CredDir) {
    if ($env:MRS_CRED_DIR) { $CredDir = $env:MRS_CRED_DIR } else { $CredDir = Join-Path $env:USERPROFILE '.mrs\cred' }
}
$user = ([IO.File]::ReadAllText((Join-Path $CredDir 'mgr_user.txt'))).Trim()
$passFile = Join-Path $CredDir 'mgr_pass.txt'
if (-not (Test-Path -LiteralPath $passFile)) { throw "Missing $passFile" }
$pass = ([IO.File]::ReadAllText($passFile)).Trim()

$env:AGENT_BROWSER_NO_VERSION_CHECK = '1'
if (-not $KeepProxy) {
    $env:HTTP_PROXY = $null; $env:HTTPS_PROXY = $null; $env:ALL_PROXY = $null
    $env:http_proxy = $null; $env:https_proxy = $null; $env:all_proxy = $null
}

$known = (& agent-browser auth list 2>$null | Out-String)
if ($known -notmatch [regex]::Escape($Profile)) {
    # no-newline temp copy so the stored password has no trailing CR/LF
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('mrs-pw-' + [Guid]::NewGuid().ToString('N') + '.txt')
    try {
        [IO.File]::WriteAllText($tmp, $pass)
        & cmd.exe /c "type `"$tmp`" | agent-browser auth save $Profile --url $ManagerUrl --username $user --password-stdin"
        if ($LASTEXITCODE -ne 0) { throw 'agent-browser auth save failed' }
    }
    finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

& agent-browser --session $Session --ignore-https-errors auth login $Profile
exit $LASTEXITCODE
