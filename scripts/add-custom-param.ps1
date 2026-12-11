param(
    [Parameter(Mandatory = $true)][string]$RowKey,
    [Parameter(Mandatory = $true)][string]$Name,
    [Parameter(Mandatory = $true)][string]$Value,
    [string]$Session = 'mrs-mgr'
)
# Add one custom key/value to a custom-config row of an MRS Manager service configuration page.
# Run it after opening the service config page, switching to "all config" and clicking the
# role/service custom node (see references/manager-ui-recipes.md).
#
#   add-custom-param.ps1 -RowKey mapred.core-site.customized.configs -Name mapreduce.jobhistory.always-scan-user-dir -Value true
#   add-custom-param.ps1 -RowKey custom -Name spark.sql.warehouse.location.first -Value true
#
# RowKey is the exact text of the first cell of the row (the parameter file entry, for example
# "custom" or "hive.hive-site.customized.configs"). It does NOT click Save: check the confirmation
# list, then save.
#
# The widget only commits a row to the form model through a specific sequence (found by trial):
# add a row with "+", drop the other row with "-", type name + Enter, value + Enter, then a real
# scroll event. Typing into the initial blank row, Tab, or JS events leave the Save button disabled.
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
$ab = Join-Path $PSScriptRoot 'ab.ps1'

function Invoke-Ab {
    param([string[]]$A)
    $out = & $ab -Session $Session @A 2>&1
    return ($out | Out-String).Trim()
}
function Invoke-Js {
    param([string]$Js)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Js))
    return (Invoke-Ab @('eval', '-b', $b64))
}
function Test-SaveEnabled {
    # the button label is the Chinese word for "Save", written as escapes to keep this file ASCII
    $r = Invoke-Js '(function(){var b=[...document.querySelectorAll("button")].filter(function(x){return x.textContent.trim()==="\u4fdd\u5b58";})[0];return b?("disabled="+b.disabled):"no save button";})()'
    return ($r -match 'disabled=false')
}

$findRow = 'var tds=[...document.querySelectorAll("td")];var td=tds.find(function(t){return t.textContent.trim()==="' + $RowKey + '";});if(!td){return "ROWKEY_NOT_FOUND";}var row=td.parentElement;var vc=row.cells[td.cellIndex+1];if(!vc){return "NO_VALUE_CELL";}'

# 1. click the row's "+" so that a model-bound row exists
$r = Invoke-Js ('(function(){' + $findRow + 'var add=vc.querySelector("tp-icon[name=\"cloud-action-add\"]");if(!add){return "NO_ADD";}add.setAttribute("data-mrs","add");return "ok";})()')
if ($r -notmatch 'ok') { throw "step1 failed: $r" }
Invoke-Ab @('click', '[data-mrs=add]') | Out-Null
Start-Sleep -Milliseconds 800

# 2. drop the first row with its "-", keep the row created in step 1
$r = Invoke-Js ('(function(){' + $findRow + 'var red=vc.querySelectorAll("tp-icon[name=\"cloud-action-reduce\"]");if(red.length<1){return "NO_REDUCE";}red[0].setAttribute("data-mrs","reduce1");return "ok";})()')
if ($r -notmatch 'ok') { throw "step2 failed: $r" }
Invoke-Ab @('click', '[data-mrs=reduce1]') | Out-Null
Start-Sleep -Milliseconds 800

# 3. type the name and press Enter
$r = Invoke-Js ('(function(){' + $findRow + 'var ins=[...vc.querySelectorAll("input[type=text]")].filter(function(e){return e.getBoundingClientRect().width>0;});if(ins.length<2){return "NO_INPUTS:"+ins.length;}ins[0].setAttribute("data-mrs","name");return "ok";})()')
if ($r -notmatch 'ok') { throw "step3 failed: $r" }
Invoke-Ab @('fill', '[data-mrs=name]', $Name) | Out-Null
Invoke-Ab @('press', 'Enter') | Out-Null
Start-Sleep -Milliseconds 800

# 4. type the value and press Enter (re-mark first: the row may have been re-rendered)
$r = Invoke-Js ('(function(){' + $findRow + 'var ins=[...vc.querySelectorAll("input[type=text]")].filter(function(e){return e.getBoundingClientRect().width>0;});if(ins.length<2){return "NO_INPUTS:"+ins.length;}ins[1].setAttribute("data-mrs","value");return "ok";})()')
if ($r -notmatch 'ok') { throw "step4 failed: $r" }
Invoke-Ab @('fill', '[data-mrs=value]', $Value) | Out-Null
Invoke-Ab @('press', 'Enter') | Out-Null
Start-Sleep -Milliseconds 800

# 5. a real scroll event makes the form accept the change
$enabled = $false
for ($i = 0; $i -lt 6 -and -not $enabled; $i++) {
    Invoke-Ab @('scroll', 'down', '120') | Out-Null
    Start-Sleep -Milliseconds 600
    $enabled = Test-SaveEnabled
    if (-not $enabled) {
        Invoke-Ab @('scroll', 'up', '60') | Out-Null
        Start-Sleep -Milliseconds 600
        $enabled = Test-SaveEnabled
    }
}
Invoke-Ab @('scroll', 'up', '600') | Out-Null
$rowText = Invoke-Js ('(function(){' + $findRow + 'return vc.textContent.replace(/\s+/g," ").trim().slice(0,200);})()')
"row: $rowText"
"save enabled: $enabled"
if ($enabled) { exit 0 } else { exit 1 }
