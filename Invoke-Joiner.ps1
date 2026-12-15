<#
.SYNOPSIS
    Joiner automation: creates Entra ID users from a CSV of new hires and adds
    each one to a security group based on their department.

.DESCRIPTION
    This is the automated version of a manual new-hire process:
    HR enters a hire -> a ticket comes in -> an admin creates the account ->
    the admin checks the user is in the right department group.

    Run this ONLY in your own test tenant. Never against a work tenant.

.EXAMPLE
    .\Invoke-Joiner.ps1 -CsvPath .\new_hires.csv -TenantId <your-lab-tenant-id>
#>

param(
    [Parameter(Mandatory)]
    [string]$CsvPath,

    # The lab tenant's ID (Entra admin center > Overview > Tenant ID).
    # Required so the script can never sign in to a different tenant by mistake.
    [Parameter(Mandatory)]
    [string]$TenantId
)

# 1. Connect to Microsoft Graph with only the permissions this script needs
#    (least privilege): create users, manage groups, and read the tenant's
#    domain list (Domain.Read.All is needed for Get-MgDomain in step 2).
#    -TenantId locks the sign-in to the lab tenant.
#    -ContextScope Process keeps the sign-in token in this PowerShell window
#    only, so nothing is cached on the computer after you close it.
Connect-MgGraph -TenantId $TenantId `
    -Scopes "User.ReadWrite.All", "Group.ReadWrite.All", "Domain.Read.All" `
    -ContextScope Process -NoWelcome

# 1a. Safety check: stop if we somehow landed in a different tenant.
$ctx = Get-MgContext
if ($ctx.TenantId -ne $TenantId) {
    throw "Signed in to tenant $($ctx.TenantId), expected $TenantId. Stopping."
}

# 2. Find the tenant's default domain (e.g. yourname.onmicrosoft.com)
#    so we can build each user's sign-in name (UPN).
$domain = (Get-MgDomain | Where-Object { $_.IsDefault }).Id

# 2a. Show who and where, and make the operator confirm before any change.
Write-Host "Signed in as $($ctx.Account) | Tenant $($ctx.TenantId) | Domain $domain" -ForegroundColor Cyan
$answer = Read-Host "Type YES to create the users in this tenant"
if ($answer -ne "YES") {
    Write-Host "Cancelled. No changes made."
    Disconnect-MgGraph | Out-Null
    return
}

# 3. Every action gets written to a log file. Auditors want to see who
#    was created, when, and what access they were given.
$logPath = ".\joiner_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$log = @()

# 4. Read the new hires and process them one at a time.
$newHires = Import-Csv -Path $CsvPath

foreach ($hire in $newHires) {

    $upn = "$($hire.FirstName).$($hire.LastName)@$domain".ToLower()
    $groupName = "SG-$($hire.Department)"   # e.g. SG-Finance

    try {
        # 4a. Skip anyone who already exists (avoids duplicate accounts).
        $existing = Get-MgUser -Filter "userPrincipalName eq '$upn'" -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Host "SKIP  $upn already exists" -ForegroundColor Yellow
            $log += [pscustomobject]@{ Time = Get-Date; User = $upn; Action = "Skipped - exists"; Group = $groupName }
            continue
        }

        # 4b. Temporary password. The user must change it at first sign-in.
        $tempPassword = "Tmp-" + [guid]::NewGuid().ToString().Substring(0, 12) + "!"

        # 4c. Create the user.
        $user = New-MgUser -DisplayName "$($hire.FirstName) $($hire.LastName)" `
            -GivenName $hire.FirstName `
            -Surname $hire.LastName `
            -UserPrincipalName $upn `
            -MailNickname "$($hire.FirstName).$($hire.LastName)".ToLower() `
            -Department $hire.Department `
            -JobTitle $hire.JobTitle `
            -AccountEnabled `
            -PasswordProfile @{ Password = $tempPassword; ForceChangePasswordNextSignIn = $true }

        # 4d. Find the department group. Create it if it doesn't exist yet.
        $group = Get-MgGroup -Filter "displayName eq '$groupName'"
        if (-not $group) {
            $group = New-MgGroup -DisplayName $groupName `
                -MailEnabled:$false -SecurityEnabled `
                -MailNickname $groupName.ToLower()
            Write-Host "NEW   group $groupName created" -ForegroundColor Cyan
        }

        # 4e. Give access through the group, not to the user directly.
        #     Group-based access is easier to review and clean up later.
        New-MgGroupMember -GroupId $group.Id -DirectoryObjectId $user.Id

        Write-Host "OK    $upn created and added to $groupName (temp password: $tempPassword)" -ForegroundColor Green
        $log += [pscustomobject]@{ Time = Get-Date; User = $upn; Action = "Created"; Group = $groupName }
    }
    catch {
        Write-Host "FAIL  $upn : $($_.Exception.Message)" -ForegroundColor Red
        $log += [pscustomobject]@{ Time = Get-Date; User = $upn; Action = "Failed: $($_.Exception.Message)"; Group = $groupName }
    }
}

# 5. Save the audit log.
$log | Export-Csv -Path $logPath -NoTypeInformation
Write-Host "`nLog saved to $logPath"

# 6. Sign out so the session doesn't stay open.
Disconnect-MgGraph | Out-Null
