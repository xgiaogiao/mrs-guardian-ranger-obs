param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('put', 'get')][string]$Action,
    [Parameter(Mandatory = $true, Position = 1)][string]$Path,
    [Parameter(Mandatory = $true, Position = 2)][string]$Destination,
    [string]$RemoteHost = '',
    [string]$RemoteUser = '',
    [string]$PassFile = '',
    [string]$CredDir = ''
)
# Copy a file to ("put") or from ("get") an MRS node over SCP (Posh-SSH). Same credential files as mrs-ssh.ps1.
#
#   mrs-scp.ps1 put  C:\local\run.sh           /tmp/run.sh
#   mrs-scp.ps1 get  /var/log/Bigdata/x/a.log   C:\out\a.log
#
# "put": -Path is a local file, -Destination is the remote file path (uploaded into its parent directory).
# "get": -Path is the remote file, -Destination is the full local file path.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
if (-not $CredDir) {
    if ($env:MRS_CRED_DIR) { $CredDir = $env:MRS_CRED_DIR } else { $CredDir = Join-Path $env:USERPROFILE '.mrs\cred' }
}
if (-not $RemoteHost) { $RemoteHost = ([IO.File]::ReadAllText((Join-Path $CredDir 'node_host.txt'))).Trim() }
if (-not $RemoteUser) { $RemoteUser = ([IO.File]::ReadAllText((Join-Path $CredDir 'node_user.txt'))).Trim() }
if (-not $PassFile) { $PassFile = Join-Path $CredDir 'node_pass.txt' }
$pass = ([IO.File]::ReadAllText($PassFile)).Trim()

Import-Module Posh-SSH
$sec = ConvertTo-SecureString $pass -AsPlainText -Force
$cred = New-Object Management.Automation.PSCredential($RemoteUser, $sec)
$staging = Join-Path ([IO.Path]::GetTempPath()) ('mrs-scp-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $staging | Out-Null
try {
    if ($Action -eq 'put') {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Local file not found: $Path" }
        $name = Split-Path -Leaf $Destination
        $remoteDir = $Destination.Substring(0, $Destination.Length - $name.Length)
        if (-not $name -or -not $remoteDir) { throw "-Destination must be a full remote file path" }
        # -NewName gives the uploaded file the wanted remote name (Posh-SSH 4.x: the switch is -ComputerName).
        Set-SCPItem -ComputerName $RemoteHost -Credential $cred -AcceptKey -Path $Path -Destination $remoteDir -NewName $name -Force -WarningAction SilentlyContinue | Out-Null
        "put: $Path -> ${RemoteHost}:$Destination"
    }
    else {
        $localDir = Split-Path -Parent $Destination
        if ($localDir -and -not (Test-Path -LiteralPath $localDir)) { New-Item -ItemType Directory -Force -Path $localDir | Out-Null }
        # Get-SCPItem always writes into a directory and keeps the remote file name.
        $inbox = Join-Path $staging 'in'
        New-Item -ItemType Directory -Force -Path $inbox | Out-Null
        Get-SCPItem -ComputerName $RemoteHost -Credential $cred -AcceptKey -PathType File -Path $Path -Destination $inbox -WarningAction SilentlyContinue | Out-Null
        $got = Get-ChildItem -LiteralPath $inbox | Select-Object -First 1
        if (-not $got) { throw "Nothing downloaded for $Path" }
        Move-Item -LiteralPath $got.FullName -Destination $Destination -Force
        "get: ${RemoteHost}:$Path -> $Destination"
    }
}
finally {
    Remove-Item -Recurse -Force -LiteralPath $staging -ErrorAction SilentlyContinue
}
