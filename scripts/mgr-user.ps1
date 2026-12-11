param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Name = '',
    [string]$Description = '',
    [string]$PrimaryGroup = '',
    [string]$Groups = '',
    [string]$AddGroups = '',
    [string]$RemoveGroups = '',
    [string]$Roles = '',
    [string]$AddRoles = '',
    [string]$UserFile = 'mgr_user.txt',          # <user>_user.txt of the acting user (admin by default)
    [string]$PasswordFile = '',
    [string]$NewPasswordFile = '',
    [string]$KeytabPath = '',              # -Action ExportKeytab: where the keytab is written on the OMS node
    [switch]$SavePassword
)
# Users, groups and passwords of MRS Manager through its REST API (no browser).
#
#   mgr-user.ps1 -Action ListGroups
#   mgr-user.ps1 -Action Get -Name <USER>                         # groups and roles of a user
#   mgr-user.ps1 -Action CreateGroup -Name <GROUP> -Description 'OBS access group'
#   mgr-user.ps1 -Action Create -Name <USER> -PrimaryGroup <GROUP> -Groups <GROUP> -Roles default -PasswordFile testuser_pass.txt
#   mgr-user.ps1 -Action Set -Name <USER> -AddGroups 'hive,hadoop' -AddRoles <TENANT>
#   mgr-user.ps1 -Action Set -Name <USER> -Groups '<GROUP>,hive' -Roles default       # give the complete lists
#   mgr-user.ps1 -Action ChangePassword -Name rangeradmin -UserFile rangeradmin_user.txt -PasswordFile rangeradmin_pass.txt -SavePassword
#       (first-login change; new value generated unless -NewPasswordFile is given, then stored in -PasswordFile)
#   mgr-user.ps1 -Action ResetPassword -Name <USER> -NewPasswordFile testuser_pass.txt -PasswordFile testuser_pass.txt -SavePassword
#                                                                                                      # as admin, old password not needed
#   mgr-user.ps1 -Action ExportKeytab -Name <USER>                # keytab of the user, dropped on the OMS node
#   mgr-user.ps1 -Action Lock -Name x  /  -Action Unlock -Name x
#
# Passwords never appear on a command line: they are read from files in the cred directory
# (%USERPROFILE%\.mrs\cred). -SavePassword stores the new password in -NewPasswordFile after a successful
# change, so the file keeps the value that works.
#
# Pure ASCII on purpose: PowerShell 5.1 parses BOM-less files with the ANSI codepage.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mgr-api.ps1')
$credDir = if ($env:MRS_CRED_DIR) { $env:MRS_CRED_DIR } else { Join-Path $env:USERPROFILE '.mrs\cred' }

function Split-List([string]$Text) { return @($Text.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
function Read-Pwd([string]$File) {
    if (-not $File) { throw 'pass -PasswordFile / -NewPasswordFile (a file name inside the cred directory)' }
    return (Read-MgrCred $File)
}
function New-RandomPassword {
    # one character of each class (upper, lower, digit, special) + 12 more, shuffled: satisfies the default policy
    $sets = @('ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnpqrstuvwxyz', '23456789', '@#%+~')
    $all = ($sets -join '').ToCharArray()
    $rnd = New-Object System.Random
    $chars = @()
    foreach ($set in $sets) { $chars += $set[$rnd.Next($set.Length)] }
    $chars += @(1..12 | ForEach-Object { $all[$rnd.Next($all.Length)] })
    return (-join ($chars | Sort-Object { $rnd.Next() }))
}

switch ($Action) {
    'ListGroups' {
        $api = New-MgrApiSession
        $r = Invoke-MgrApi $api '/permission/user_groups' -Query @{ limit = 500; offset = 0 }
        $r.userGroups | Select-Object name, groupSource, @{n = 'roles'; e = { (@($_.userRoles) -join ',') } }, @{n = 'users'; e = { (@($_.users) -join ',') }} | Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { $_.TrimEnd() }
    }
    'ListRoles' {
        $api = New-MgrApiSession
        $r = Invoke-MgrApi $api '/permission/user_roles' -Query @{ limit = 500; offset = 0 }
        $r.userRoles | Select-Object name, sysUserRole, description, @{n = 'users'; e = { (@($_.users) -join ',') }} | Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { $_.TrimEnd() }
    }
    'ListUsers' {
        $api = New-MgrApiSession
        $r = Invoke-MgrApi $api '/permission/users' -Query @{ limit = 500; offset = 0; name = $Name }
        $r.users | Select-Object userName, userType, primaryGroup, locked, defaultUser, @{n = 'groups'; e = { (@($_.userGroups) -join ',') }}, @{n = 'roles'; e = { (@($_.userRoles) -join ',') }} | Format-Table -AutoSize | Out-String -Width 220 | ForEach-Object { $_.TrimEnd() }
        'total: {0}' -f $r.totalCount
    }
    'Get' {
        if (-not $Name) { throw 'pass -Name' }
        $api = New-MgrApiSession
        $u = Invoke-MgrApi $api ('/permission/users/' + $Name)
        'user {0}: type={1} primaryGroup={2} locked={3}' -f $u.userName, $u.userType, $u.primaryGroup, $u.locked
        '  groups: ' + (@($u.userGroups) -join ', ')
        '  roles : ' + (@($u.userRoles) -join ', ')
    }
    'CreateGroup' {
        if (-not $Name) { throw 'pass -Name' }
        $api = New-MgrApiSession
        $body = @{ name = $Name; isImaUserGroup = $false; description = $Description; userRoles = @(Split-List $Roles); users = @() }
        $null = Invoke-MgrApi $api '/permission/user_groups' -Method Post -Body $body
        $g = Invoke-MgrApi $api ('/permission/user_groups/' + $Name)
        'group {0} created (source {1}, roles: {2})' -f $g.name, $g.groupSource, (@($g.userRoles) -join ', ')
    }
    'Create' {
        if (-not $Name -or -not $PrimaryGroup) { throw 'pass -Name and -PrimaryGroup' }
        $pwd = Read-Pwd $PasswordFile
        $api = New-MgrApiSession
        $body = @{ userName = $Name; userType = 'HM'; description = $Description; primaryGroup = $PrimaryGroup; userGroups = @(Split-List $Groups); userRoles = @(Split-List $Roles); pwdPolicy = 'default'; password = (ConvertTo-MgrEncoded $pwd) }
        $null = Invoke-MgrApi $api '/permission/users' -Method Post -Body $body -Headers @{ isEncoded = 'true' }
        $u = Invoke-MgrApi $api ('/permission/users/' + $Name)
        $fl = Invoke-MgrApi $api '/permission/user/is_first_login' -Query @{ user_name = $Name }
        'user {0} created: primaryGroup={1} groups={2} roles={3} firstLogin={4}' -f $u.userName, $u.primaryGroup, (@($u.userGroups) -join ','), (@($u.userRoles) -join ','), $fl.firstLogin
        'A new user must change its password before it can be used (kinit): run -Action ChangePassword.'
    }
    'Set' {
        if (-not $Name) { throw 'pass -Name' }
        $api = New-MgrApiSession
        $u = Invoke-MgrApi $api ('/permission/users/' + $Name)
        $g = @($u.userGroups); $r = @($u.userRoles)
        if ($PSBoundParameters.ContainsKey('Groups')) { $g = @(Split-List $Groups) }
        if ($PSBoundParameters.ContainsKey('Roles')) { $r = @(Split-List $Roles) }
        foreach ($x in (Split-List $AddGroups)) { if ($g -notcontains $x) { $g += $x } }
        foreach ($x in (Split-List $RemoveGroups)) { $g = @($g | Where-Object { $_ -ne $x }) }
        foreach ($x in (Split-List $AddRoles)) { if ($r -notcontains $x) { $r += $x } }
        $body = @{ userName = $u.userName; userType = $u.userType; description = [string]$u.description; primaryGroup = $(if ($PrimaryGroup) { $PrimaryGroup } else { [string]$u.primaryGroup }); userGroups = $g; userRoles = $r; pwdPolicy = [string]$u.pwdPolicy }
        $null = Invoke-MgrApi $api ('/permission/users/' + $Name) -Method Put -Body $body
        $a = Invoke-MgrApi $api ('/permission/users/' + $Name)
        'user {0}: primaryGroup={1}' -f $a.userName, $a.primaryGroup
        '  groups: ' + (@($a.userGroups) -join ', ')
        '  roles : ' + (@($a.userRoles) -join ', ')
    }
    'ChangePassword' {
        # the user changes its own password (what a new user is forced to do at first login), so the old value
        # is needed. New value: -NewPasswordFile, or generated when not given.
        if (-not $Name) { throw 'pass -Name' }
        $old = Read-Pwd $PasswordFile
        if ($NewPasswordFile) { $new = Read-Pwd $NewPasswordFile } else { $new = New-RandomPassword }
        $base = Get-MgrBaseUrl ''
        $cas = Invoke-MgrCasLogin -Base $base -User $Name -Pass $old
        if ($cas.State -eq 'FAILED') { throw "login as $Name with the old password failed (wrong password or locked)" }
        if ($cas.State -eq 'OK') {
            $api = New-MgrApiSession -UserFile $UserFile -PassFile $PasswordFile -Fresh
            if ($api.User -ne $Name) { throw ('the session user {0} is not {1}; pass -UserFile <name>_user.txt' -f $api.User, $Name) }
            $how = 'in the session of ' + $Name
        }
        else {
            # first login: CAS delivered no ticket, but accepts the change-password request of this CAS session
            $api = @{ Base = $base; CredDir = $script:ApiCredDir; UserFile = $UserFile; PassFile = $PasswordFile; User = $Name; WebSession = $cas.WebSession; Token = ''; ClusterId = $null; ClusterName = '' }
            $how = 'as a first-login change'
        }
        $body = @{ newPassword = (ConvertTo-MgrEncoded $new); oldPassword = (ConvertTo-MgrEncoded $old) }
        $null = Invoke-MgrApi $api ('/permission/users/' + $Name + '/password') -Method Put -Body $body -Headers @{ isEncoded = 'true' } -NoRetry
        # store the new value first: from here on the old password is dead
        if ($SavePassword) { [IO.File]::WriteAllText((Join-Path $credDir $PasswordFile), $new); 'new password stored in {0}' -f $PasswordFile }
        else { 'new password NOT stored (pass -SavePassword to write it into {0}); its length is {1}' -f $PasswordFile, $new.Length }
        $null = New-MgrApiSession -UserFile $UserFile -Password $new -Fresh       # proves the new password works
        'password changed ({0}); login with the new value succeeded' -f $how
        $fl = Invoke-MgrApi $api '/permission/user/is_first_login' -Query @{ user_name = $Name }
        'password of {0} changed; login with the new value succeeded (firstLogin={1})' -f $Name, $fl.firstLogin
    }
    'ResetPassword' {
        # an administrator sets a new password; the old one is not needed
        if (-not $Name) { throw 'pass -Name' }
        $new = Read-Pwd $NewPasswordFile
        $api = New-MgrApiSession
        $null = Invoke-MgrApi $api ('/permission/users/' + $Name + '/password/reset') -Method Post -Body @{ newPassword = (ConvertTo-MgrEncoded $new) } -Headers (Get-MgrOpAuthHeaders $api)
        if ($SavePassword) { [IO.File]::WriteAllText((Join-Path $credDir $PasswordFile), $new); 'new password stored in {0}' -f $PasswordFile }
        $fl = Invoke-MgrApi $api '/permission/user/is_first_login' -Query @{ user_name = $Name }
        'password of {0} was reset (firstLogin={1}: the user may have to change it at first login)' -f $Name, $fl.firstLogin
    }
    'Lock' { $api = New-MgrApiSession; $null = Invoke-MgrApi $api ('/permission/users/' + $Name + '/lock') -Method Post -Body @{}; "user $Name locked" }
    'Unlock' { $api = New-MgrApiSession; $null = Invoke-MgrApi $api ('/permission/users/' + $Name + '/unlock') -Method Post -Body @{}; "user $Name unlocked" }
    'ExportKeytab' {
        # the keytab is written on the OMS node (server side); fetch it with scripts/mrs-scp.ps1 get
        if (-not $Name) { throw 'pass -Name' }
        if (-not $KeytabPath) { $KeytabPath = '/tmp/' + $Name + '.keytab' }
        $api = New-MgrApiSession
        $body = @{ downloadToServer = $true; downloadKeytabToServer = @{ downloadToRemote = $false; keytabPath = $KeytabPath } }
        $r = Invoke-MgrApi $api ('/permission/users/' + $Name + '/export_keytab') -Method Post -Body $body
        'keytab of {0}: serverIp={1} path={2}' -f $Name, $r.serverIp, $r.keytabPath
    }
    default { throw "unknown action '$Action'" }
}
