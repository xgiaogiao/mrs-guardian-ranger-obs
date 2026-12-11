param(
    [Parameter(Mandatory = $true)][string]$User,
    [string]$Groups = '',
    [string]$Roles = '',
    [string]$ManagerUrl = 'https://<EIP>:9022/mrsmanager',
    [string]$Session = 'mrs-mgr'
)
# Add user groups and/or roles to an existing MRS Manager user (Manager > System > Permission > User > Modify).
#
#   add-user-groups.ps1 -User <USER> -Groups hetuadmin,hetuuser,yarnviewgroup -Roles default,<TENANT>
#
# Requires a logged-in Manager browser session (scripts/ab-login.ps1). The Manager UI text is Chinese; the
# labels are written as JS escapes to keep this file ASCII (PowerShell 5.1 parses BOM-less files as ANSI).
$ErrorActionPreference = 'Stop'
$ab = Join-Path $PSScriptRoot 'ab.ps1'

function Invoke-Ab {
    param([string[]]$A)
    $out = & $ab -Session $Session @A 2>&1
    return ($out | Out-String).Trim()
}
function Invoke-Js {
    param([string]$Js)
    # wrap in a function so top-level "return" is legal
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('(function(){' + $Js + '})()'))
    $r = Invoke-Ab @('eval', '-b', $b64)
    return ($r -replace '^"|"$', '')
}

# The Add link of a picker row (first = groups, second = roles). "Add" = tian jia.
$clickAdd = 'var idx=IDX;var as=[...document.querySelectorAll("*")].filter(function(e){return String(e.className).indexOf("action-menu-item")>=0&&e.textContent.trim()==="\u6dfb\u52a0"&&e.getBoundingClientRect().width>0;});if(as.length<idx+1){return "NO_ADD:"+as.length;}as[idx].click();return "ok";'
# Mark the visible search box of the picker dialog (placeholder "please enter keyword").
$markSearch = 'var ins=[...document.querySelectorAll("input")].filter(function(e){return e.placeholder==="\u8bf7\u8f93\u5165\u5173\u952e\u5b57"&&e.getBoundingClientRect().width>0;});if(!ins.length){return "NO_SEARCH";}ins[0].setAttribute("data-mrs","search");return "ok";'
# Tick the checkbox of the row whose leaf text equals NAME (click its label).
$checkRow = 'var name=NAME;var el=[...document.querySelectorAll("span,div,td,label")].find(function(e){return e.children.length===0&&e.textContent.trim()===name&&e.getBoundingClientRect().width>0;});if(!el){return "NOT_FOUND";}var box=el;var cb=null;for(var k=0;k<8&&box.parentElement;k++){box=box.parentElement;cb=box.querySelector("input[type=checkbox]");if(cb){break;}}if(!cb){return "NO_CHECKBOX";}if(cb.checked){return "already";}var lab=document.querySelector("label[for=\""+cb.id+"\"]");if(lab){lab.click();}else{cb.click();}return cb.checked?"checked":"click_failed";'
# Click the confirm button (OK) of the top dialog.
$confirm = 'var bs=[...document.querySelectorAll(".ti3-modal button")].filter(function(b){return b.textContent.trim()==="\u786e\u5b9a"&&b.getBoundingClientRect().width>0;});if(!bs.length){return "NO_OK";}bs[bs.length-1].click();return "ok";'

function Add-PickerItems {
    param([int]$Index, [string[]]$Names)
    if (-not $Names -or $Names.Count -eq 0) { return }
    $r = Invoke-Js ($clickAdd.Replace('IDX', [string]$Index))
    if ($r -ne 'ok') { throw "could not open picker #$Index : $r" }
    Start-Sleep -Seconds 2
    foreach ($n in $Names) {
        $r = Invoke-Js $markSearch
        if ($r -ne 'ok') { throw "picker search box not found: $r" }
        Invoke-Ab @('fill', '[data-mrs=search]', $n) | Out-Null
        Start-Sleep -Seconds 2
        $r = Invoke-Js ($checkRow.Replace('NAME', ('"' + $n + '"')))
        "  $n : $r"
        Invoke-Ab @('fill', '[data-mrs=search]', '') | Out-Null
        Start-Sleep -Milliseconds 800
    }
    $r = Invoke-Js $confirm
    if ($r -ne 'ok') { throw "could not confirm picker: $r" }
    Start-Sleep -Seconds 2
}

Invoke-Ab @('open', "$ManagerUrl/system/jurisdiction/user/modify?userName=$User") | Out-Null
Start-Sleep -Seconds 7
$groupList = @($Groups.Split(',') | Where-Object { $_.Trim() })
$roleList = @($Roles.Split(',') | Where-Object { $_.Trim() })
if ($groupList.Count -gt 0) {
    "--- groups ---"
    Add-PickerItems -Index 0 -Names $groupList
}
if ($roleList.Count -gt 0) {
    "--- roles ---"
    Add-PickerItems -Index 1 -Names $roleList
}
$state = Invoke-Js 'var out=[];["\u7528\u6237\u7ec4\uff1a","\u89d2\u8272\uff1a"].forEach(function(lb){var el=[...document.querySelectorAll("td,ti3-layout-table-cell")].find(function(e){return e.textContent.trim()===lb;});out.push(lb+(el&&el.nextElementSibling?" "+el.nextElementSibling.textContent.replace(/\s+/g," ").trim().slice(0,160):" ?"));});return out.join(" | ");'
"state: $state"
if ($state -match 'NOT_FOUND|\?') { throw "could not read back the user's groups/roles" }
Invoke-Ab @('scroll', 'up', '800') | Out-Null
Start-Sleep -Milliseconds 800
# Submit the form: the OK button in the page footer (not in a dialog).
$r = Invoke-Js 'var bs=[...document.querySelectorAll("button")].filter(function(b){return b.textContent.trim()==="\u786e\u5b9a"&&b.getBoundingClientRect().width>0&&!b.closest(".ti3-modal")&&!b.disabled;});if(!bs.length){return "NO_SUBMIT";}bs[bs.length-1].click();return "ok";'
if ($r -ne 'ok') { throw "could not submit the user form: $r" }
Start-Sleep -Seconds 8
"url: " + (Invoke-Ab @('get', 'url'))
