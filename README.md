# Joiner / Mover / Leaver Automation with PowerShell + Microsoft Graph

Automates the full identity lifecycle in Microsoft Entra ID: onboarding new hires,
moving people between departments, and offboarding leavers. Every action is
logged, and every script has guardrails so it can't run against the wrong tenant.

> Lab project. Built and tested in a personal Entra ID Free test tenant.

## Why

In many companies, accounts are created by hand from a ticket, people who change
departments keep their old access ("access creep"), and departing employees keep
access longer than they should. Manual steps are slow, inconsistent and hard to
audit. This project automates all three stages and logs every action.

## What it does

**Joiner (`Invoke-Joiner.ps1`)**
- Reads new hires from a CSV (the "HR feed")
- Creates each user with a temporary password (must change at first sign-in)
- Adds them to a department security group (`SG-Finance`, `SG-IT`, `SG-HR`), creating the group if needed
- Skips users who already exist, and writes an audit log

**Mover (`Invoke-Mover.ps1`)**
- Updates the user's department (and job title, if given)
- Removes them from the old department group, **then** adds them to the new one
- Refuses to move a disabled user (a leaver) or a user already in that department
- Writes an audit log

**Leaver (`Invoke-Leaver.ps1`)**
- Blocks sign-in
- Revokes all active sessions
- Removes the user from all groups
- Writes an audit log

## Design choices

- **Group-based access:** access is granted through groups, never directly to users, so it's easy to review and remove.
- **Least privilege:** each script requests only the Graph permissions it needs (`User.ReadWrite.All`, `Group.ReadWrite.All`, and `Domain.Read.All` for the joiner). Consent was granted to the admin account only, not tenant-wide.
- **Fail closed (mover):** old access is removed before new access is added. If a run fails halfway, the user ends up with less access, not more.
- **Sessions revoked, not just disabled (leaver):** disabling an account doesn't end sessions that are already open. Revoking resets the user's `signInSessionsValidFromDateTime`, so older tokens are rejected.
- **Tenant guardrails:** every script requires `-TenantId`, checks it is signed in to that tenant, shows the account and tenant, and waits for the operator to type `YES` before changing anything.
- **No cached tokens:** `-ContextScope Process` keeps the sign-in token in the PowerShell window only, and each script signs out when it finishes.
- **Audit trail:** every action is logged to CSV with a timestamp, and every change also appears in the Entra audit log.

## How to run

Requires Windows PowerShell 5.1 or PowerShell 7 and the Microsoft Graph PowerShell SDK.

```powershell
Install-Module Microsoft.Graph -Scope CurrentUser

.\Invoke-Joiner.ps1 -CsvPath .\new_hires.csv -TenantId <your-tenant-id>

.\Invoke-Mover.ps1 -UserPrincipalName taylor.brooks@<yourtenant>.onmicrosoft.com `
    -NewDepartment Finance -NewJobTitle "Financial Systems Analyst" -TenantId <your-tenant-id>

.\Invoke-Leaver.ps1 -UserPrincipalName jordan.reyes@<yourtenant>.onmicrosoft.com -TenantId <your-tenant-id>
```

**Signing in on a managed (company) device:** interactive sign-in may offer the
device's work account first. Device code sign-in avoids the Windows account
picker entirely. Run this once in the PowerShell window before the scripts:

```powershell
$PSDefaultParameterValues['Connect-MgGraph:UseDeviceCode'] = $true
```

## Test results

| Test | Expected | Result |
|---|---|---|
| Joiner creates 3 users and 3 groups from CSV | Users created, each in the right `SG-` group | Passed |
| Leaver on Jordan Reyes | Sign-in blocked, sessions revoked, removed from SG-Finance | Passed |
| Mover: Taylor Brooks, IT to Finance | Department and title updated, removed from SG-IT, added to SG-Finance | Passed |
| Mover on a disabled user | Script stops, no changes | Passed |
| Mover into the user's current department | Script stops, no changes | Passed |
| Wrong tenant / failed sign-in | Script stops before any change | Passed |

Every result was checked in the Entra admin center and in the Entra audit log,
not only in the script output.

## Screenshots

**Joiner: script run and log**

![Joiner output](screenshots/01-joiner-output.png)
![Joiner log](screenshots/02-joiner-log.png)

**Joiner: verified in Entra**

![Users list](screenshots/03-users-list.png)
![SG groups](screenshots/04-sg-groups.png)

**Leaver: script run, verified in Entra, and in the audit log**

![Leaver output](screenshots/05-leaver-output.png)
![Leaver verified](screenshots/06-leaver-verified.png)
![Audit log](screenshots/07-audit-log.png)

**Mover: script run, guardrail tests, and verified in Entra**

![Mover output](screenshots/08-mover-output.png)
![Mover verified](screenshots/09-mover-verified.png)

## What I'd do differently in production

- **Source of truth:** trigger from the HR system instead of a CSV, or use Entra ID Governance Lifecycle Workflows (requires an Entra ID Governance license).
- **Authentication:** run unattended from Azure Automation with a managed identity or certificate-based app-only auth, instead of an admin signing in.
- **Narrower permissions:** use the User Administrator and Groups Administrator roles instead of Global Administrator, and narrower Graph scopes where possible (for example `User.RevokeSessions.All`).
- **Temporary passwords:** deliver them through a secure channel or use a Temporary Access Pass, instead of printing them to the console.
- **Mover:** revoke sessions when the old access is sensitive, so tokens holding old group membership expire immediately.
- **Logging:** also log refused runs (such as an attempt to move a leaver), and send logs to a central place like Log Analytics.
- **Dynamic groups:** with Entra ID P1, department groups can be dynamic (`user.department -eq "Finance"`), so membership follows the attribute automatically.
- **Testing:** add `-WhatIf` support and Pester tests.

## Next steps

- Hybrid version: create users in on-premises Active Directory and sync with Entra Connect
- Group-based licensing
- Schedule from Azure Automation
