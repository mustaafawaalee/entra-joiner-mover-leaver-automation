<#
.SYNOPSIS
    Leaver automation: offboards a user in Entra ID.

.DESCRIPTION
    The most common access problem in real companies is people who leave
    but keep their access. This script closes that gap in four steps:
      1. Block sign-in
      2. Revoke active sessions (kicks them out of anything already open)
      3. Remove them from every group (removes their access)
      4. Log every step for audit

    Run this ONLY in your own test tenant. Never against a work tenant.

.EXAMPLE
    .\Invoke-Leaver.ps1 -UserPrincipalName jordan.reyes@yourtenant.onmicrosoft.com -TenantId <your-lab-tenant-id>
#>

param(
    [Parameter(Mandatory)]
    [string]$UserPrincipalName,

    # The lab tenant's ID. Required so the script can never sign in to a
    # different tenant by mistake.
    [Parameter(Mandatory)]
    [string]$TenantId
)

# Connect with only the permissions needed, locked to the lab tenant.
# -ContextScope Process keeps the token in this window only (nothing cached on disk).
Connect-MgGraph -TenantId $TenantId `
    -Scopes "User.ReadWrite.All", "Group.ReadWrite.All" `
    -ContextScope Process -NoWelcome

# Safety check: stop if we landed in a different tenant.
$ctx = Get-MgContext
if ($ctx.TenantId -ne $TenantId) {
    throw "Signed in to tenant $($ctx.TenantId), expected $TenantId. Stopping."
}

# Show who and where, and make the operator confirm before offboarding.
Write-Host "Signed in as $($ctx.Account) | Tenant $($ctx.TenantId)" -ForegroundColor Cyan
$answer = Read-Host "Type YES to offboard $UserPrincipalName"
if ($answer -ne "YES") {
    Write-Host "Cancelled. No changes made."
    Disconnect-MgGraph | Out-Null
    return
}

$logPath = ".\leaver_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$log = @()

function Write-Step($action, $detail) {
    Write-Host "$action  $detail"
    $script:log += [pscustomobject]@{ Time = Get-Date; User = $UserPrincipalName; Action = $action; Detail = $detail }
}

# Look up the user.
$user = Get-MgUser -UserId $UserPrincipalName -ErrorAction Stop

# Step 1: Block sign-in.
Update-MgUser -UserId $user.Id -AccountEnabled:$false
Write-Step "DISABLED" "Sign-in blocked"

# Step 2: Revoke sessions. Disabling alone doesn't end sessions that are
# already open; this forces every app to make them sign in again (and fail).
Revoke-MgUserSignInSession -UserId $user.Id | Out-Null
Write-Step "REVOKED" "All active sessions revoked"

# Step 3: Remove from every group they belong to.
$groups = Get-MgUserMemberOf -UserId $user.Id -All |
    Where-Object { $_.AdditionalProperties.'@odata.type' -eq '#microsoft.graph.group' }

foreach ($g in $groups) {
    $name = $g.AdditionalProperties.displayName
    try {
        Remove-MgGroupMemberByRef -GroupId $g.Id -DirectoryObjectId $user.Id
        Write-Step "REMOVED" "From group $name"
    }
    catch {
        # Dynamic groups can't have members removed manually. Their rules
        # handle it. Log it so someone can check.
        Write-Step "CHECK" "Could not remove from $name : $($_.Exception.Message)"
    }
}

# Step 4: Save the audit log.
$log | Export-Csv -Path $logPath -NoTypeInformation
Write-Host "`nOffboarding complete. Log saved to $logPath" -ForegroundColor Green

# Sign out so the session doesn't stay open.
Disconnect-MgGraph | Out-Null
