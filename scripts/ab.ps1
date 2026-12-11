# Thin wrapper around the agent-browser CLI for driving the MRS Manager / Ranger web UIs.
#
#   ab.ps1 open https://<EIP>:9022/mrsmanager/
#   ab.ps1 snapshot -i -c
#   ab.ps1 click "@e3"            # ALWAYS quote refs: unquoted @e3 is PowerShell splatting and gets eaten
#   ab.ps1 fill "@e177" "fs.obs"
#   ab.ps1 -Session other snapshot -i
#
# What it takes care of on every call:
#   - clears HTTP_PROXY / HTTPS_PROXY / ALL_PROXY (agent-browser hands them to Chrome; a dead proxy
#     makes every page load fail) unless -KeepProxy is given
#   - AGENT_BROWSER_NO_VERSION_CHECK=1 (no Chrome-version warning on every launch)
#   - --ignore-https-errors (Manager and Ranger use the cluster's self-signed certificate)
#   - --session <name> (an isolated browser per task; never the shared default session)
#
# No param() block on purpose: with a [Parameter(ValueFromRemainingArguments)] parameter the binder
# silently drops the first positional argument (the sub-command). $args passes everything verbatim.
#
# Pass a JS snippet through eval --stdin or eval -b <base64>, not inline: PowerShell 5.1 strips
# embedded double quotes when it hands arguments to a native executable.

$session = 'mrs-mgr'
$keepProxy = $false
$rest = New-Object System.Collections.Generic.List[string]
$all = @($args)
for ($i = 0; $i -lt $all.Count; $i++) {
    $a = [string]$all[$i]
    if ($a -eq '-Session' -and $i + 1 -lt $all.Count) { $session = [string]$all[++$i] }
    elseif ($a -eq '-KeepProxy') { $keepProxy = $true }
    else { $rest.Add($a) }
}
if ($rest.Count -eq 0) {
    'usage: ab.ps1 [-Session name] <agent-browser args...>   e.g. ab.ps1 snapshot -i -c'
    exit 1
}

$env:AGENT_BROWSER_NO_VERSION_CHECK = '1'
if (-not $keepProxy) {
    $env:HTTP_PROXY = $null; $env:HTTPS_PROXY = $null; $env:ALL_PROXY = $null
    $env:http_proxy = $null; $env:https_proxy = $null; $env:all_proxy = $null
}
$restArr = $rest.ToArray()
& agent-browser --session $session --ignore-https-errors @restArr
exit $LASTEXITCODE
