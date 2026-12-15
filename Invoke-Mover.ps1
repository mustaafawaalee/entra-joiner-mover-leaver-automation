<#
.SYNOPSIS
    Mover automation: moves an Entra ID user to a new department and swaps
    their department security group.

.DESCRIPTION
    The mover is the step most companies get wrong. When someone changes
    departments, they get the new access but often keep the old access too.
    Over time they collect access they no longer need ("access creep").

    This script does the move in one controlled run:
      1. Update the user's Department (and Job title, if given)
      2. Remove them from the OLD department group (SG-<old department>)
      3. Add them to the NEW department group (SG-<new department>),
         creating the group if it doesn't exist yet
      4. Log every step for audit

    Old access is removed BEFORE new access is added. If anything fails
    halfway, the user ends up with less access, not more ("fail closed").

    Run this ONLY in your own test tenant. Never against a work tenant.

.EXAMPLE
    .\Invoke-Mover.ps1 -UserPrincipalName taylor.brooks@yourtenant.onmicrosoft.com -NewDepartment Finance -NewJobTitle "Financial Systems Analyst" -TenantId <your-lab-tenant-id>
#>

param(
    [Parameter(Mandatory)]
    [string]$UserPrincipalName,

    # The department the user is moving to, e.g. Finance.
    [Parameter(Mandatory)]
    [string]$NewDepartment,

    # Optional: the user's new job title.
    [string]$NewJobTitle,

    # The lab tenant's ID. Required so the script can never sign in to a
    # different tenant by mistake.
    [Parameter(Mandatory)]
    [string]$TenantId
)

# 1. Connect with only the permissions needed, locked to the lab tenant.
#    -ContextScope Process keeps the token in this window only (nothing cached on disk).
Connect-MgGraph -TenantId $TenantId `
    -Scopes "User.ReadWrite.All", "Group.ReadWrite.All" `
    -ContextScope Process -NoWelcome

# 1a. Safety check: stop if we landed in a different tenant.
$ctx = Get-MgContext
if ($ctx.TenantId -ne $TenantId) {
    throw "Signed in to tenant $($ctx.TenantId), expected $TenantId. Stopping."
}

# 2. Audit log, same format as the leaver script.
$logPath = ".\mover_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$log = @()

function Write-Step($action, $detail) {
    Write-Host "$action  $detail"
    $script:log += [pscustomobject]@{ Time = Get-Date; User = $UserPrincipalName; Action = $action; Detail = $detail }
}

# Helper: find a group by its exact name. Single quotes are doubled so a
# name like "O'Brien Team" can't break the search filter.
function Get-GroupByName($name) {
    $safeName = $name.Replace("'", "''")
    Get-MgGroup -Filter "displayName eq '$safeName'"
}

# 3. Look up the user. Department and AccountEnabled aren't returned by
#    default, so we ask for them by name.
$user = Get-MgUser -UserId $UserPrincipalName `
    -Property Id, DisplayName, Department, JobTitle, AccountEnabled -ErrorAction Stop

$oldDepartment = $user.Department
$oldGroupName  = "SG-$oldDepartment"
$newGroupName  = "SG-$NewDepartment"

# 3a. Guard rails: don't "move" someone who has left, or who is already
#     in that department.
if (-not $user.AccountEnabled) {
    Write-Host "STOP  $UserPrincipalName is disabled (a leaver). Not moving them." -ForegroundColor Red
    Disconnect-MgGraph | Out-Null
    return
}
if ($oldDepartment -eq $NewDepartment) {
    Write-Host "STOP  $UserPrincipalName is already in $NewDepartment. Nothing to do." -ForegroundColor Yellow
    Disconnect-MgGraph | Out-Null
    return
}

# 4. Show exactly what will change, and make the operator confirm.
Write-Host "Signed in as $($ctx.Account) | Tenant $($ctx.TenantId)" -ForegroundColor Cyan
Write-Host "Move $($user.DisplayName): $oldDepartment -> $NewDepartment ($oldGroupName -> $newGroupName)" -ForegroundColor Cyan
$answer = Read-Host "Type YES to move this user"
if ($answer -cne "YES") {
    Write-Host "Cancelled. No changes made."
    Disconnect-MgGraph | Out-Null
    return
}

try {
    # 5. Update the user's job information.
    $update = @{ Department = $NewDepartment }
    if ($NewJobTitle) { $update.JobTitle = $NewJobTitle }
    Update-MgUser -UserId $user.Id -BodyParameter $update
    Write-Step "UPDATED" "Department $oldDepartment -> $NewDepartment$(if ($NewJobTitle) { ", Job title -> $NewJobTitle" })"

    # 6. Remove the OLD access first (fail closed).
    $oldGroup = Get-GroupByName $oldGroupName
    if ($oldGroup) {
        $isMember = Get-MgGroupMember -GroupId $oldGroup.Id -All | Where-Object { $_.Id -eq $user.Id }
        if ($isMember) {
            Remove-MgGroupMemberByRef -GroupId $oldGroup.Id -DirectoryObjectId $user.Id
            Write-Step "REMOVED" "From group $oldGroupName"
        }
        else {
            Write-Step "CHECK" "Was not a member of $oldGroupName"
        }
    }
    else {
        Write-Step "CHECK" "Old group $oldGroupName not found"
    }

    # 7. Grant the NEW access through the new department group.
    $newGroup = Get-GroupByName $newGroupName
    if (-not $newGroup) {
        # Mail nickname can't contain spaces or symbols, so strip them out.
        $nickname = ($newGroupName -replace '[^a-zA-Z0-9-]', '').ToLower()
        $newGroup = New-MgGroup -DisplayName $newGroupName `
            -MailEnabled:$false -SecurityEnabled `
            -MailNickname $nickname
        Write-Step "NEW" "Group $newGroupName created"
    }
    New-MgGroupMember -GroupId $newGroup.Id -DirectoryObjectId $user.Id
    Write-Step "ADDED" "To group $newGroupName"
}
catch {
    Write-Step "FAIL" $_.Exception.Message
}

# 8. Save the audit log and sign out.
$log | Export-Csv -Path $logPath -NoTypeInformation
Write-Host "`nMove complete. Log saved to $logPath" -ForegroundColor Green
Disconnect-MgGraph | Out-Null
