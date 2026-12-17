<p align="center"><img src="assets/banner.svg" alt="PowerShell AD Automation" width="100%"></p>

<p align="center"><a href="https://github.com/BigDougCed/03-powershell-ad-automation/actions/workflows/ci.yml"><img src="https://github.com/BigDougCed/03-powershell-ad-automation/actions/workflows/ci.yml/badge.svg" alt="CI"></a> <img src="https://img.shields.io/badge/PowerShell-5391FE?style=flat-square&logo=powershell&logoColor=white" alt="PowerShell"> <img src="https://img.shields.io/badge/Active_Directory-0A4D8C?style=flat-square&logo=microsoft&logoColor=white" alt="Active Directory"> <img src="https://img.shields.io/badge/Pester-5391FE?style=flat-square" alt="Pester"></p>

> [!IMPORTANT]
> **Status: tested in my lab (17 Dec 2026).** All scripts except the stale-computer cleanup were run against the Northwind domain; every box under [Lab evidence](#lab-evidence) has a screenshot. The lab runs found and fixed three real issues (group count with a single group, an empty report page, duplicate people in HR lists).
> *DE: Im Lab getestet – Ergebnisse und Screenshots siehe „Lab evidence“.*

> [!NOTE]
> **Kurzfassung (DE):** PowerShell-Skripte für typische Service-Desk- und Admin-Aufgaben im Active Directory: der komplette Mitarbeiter-Lebenszyklus (**Eintritt, Abteilungswechsel, Austritt**) inkl. Prüfung der HR-Daten vor dem Anlegen, **Passwort-Reset/Entsperren**, eine **Client-Diagnose** für den 1st-Level-Support (Netzwerk, DNS, Zeitabweichung, Speicherplatz, GPO) als Bericht fürs Ticket, **Hardware-Inventar** per CIM, Bereinigung **veralteter Computerkonten**, eine **Berechtigungsprüfung** der Dateifreigaben (DSGVO) und ein **Service-Desk-Menü**, das alles bündelt. Mit Protokollierung, `-WhatIf`-Vorschau und 33 automatisierten Tests (Pester, GitHub Actions).

Runs against the lab domain from [01](https://github.com/BigDougCed/01-homelab-build) and the OU/group structure from [02](https://github.com/BigDougCed/02-active-directory-gpo).

## The toolkit at a glance

```mermaid
flowchart LR
    HR(["HR ticket"]) --> J["New-UserOnboarding<br/>joiner"]
    J --> M["Invoke-UserMover<br/>department change"]
    M --> L["Invoke-UserOffboarding<br/>leaver"]
    SD(["Service desk call"]) --> D["Invoke-ClientDiagnostics<br/>first look on the PC"]
    SD --> P["Reset-HelpdeskPassword<br/>unlock / reset"]
    W(["Weekly / monthly"]) --> R["Get-ADAccountReport<br/>account hygiene"]
    W --> I["Get-ComputerInventory<br/>hardware & BitLocker"]
    W --> S["Invoke-StaleComputerCleanup<br/>old devices"]
    W --> A["Get-AccessReview<br/>who can open what"]
    T{{"Start-HelpdeskToolkit<br/>menu for all of it"}} -.-> J & M & L & D & P & R & I & S & A
    classDef s fill:#0B1F3A,stroke:#5FB3FF,color:#fff
    class J,M,L,D,P,R,I,S,A s
    style T fill:#5391FE,stroke:#0B1F3A,color:#fff
```

## Scripts

### Identity lifecycle (joiner / mover / leaver)
| Script | Ticket type | What it does |
|---|---|---|
| [`New-UserOnboarding.ps1`](scripts/New-UserOnboarding.ps1) | Request: new hire | **Validates every CSV row first** (department, dates, empty fields; nothing is created if one row is wrong), then creates users in the department OU with manager/title, random initial password, `GG_<Department>`, hand-over list |
| [`Invoke-UserMover.ps1`](scripts/Invoke-UserMover.ps1) | Request: department change | Backs up groups, removes the old department access (or all role groups with `-ResetRoleGroups`), adds the new one, moves the OU, updates title/manager. Prevents "permission creep" |
| [`Invoke-UserOffboarding.ps1`](scripts/Invoke-UserOffboarding.ps1) | Request: leaver | Backs up group memberships, disables, scrambles the password, removes groups, documents the ticket in the account, moves to `OU=Disabled` |

### Service desk
| Script | Ticket type | What it does |
|---|---|---|
| [`Start-HelpdeskToolkit.ps1`](scripts/Start-HelpdeskToolkit.ps1) | Any | Text menu for 1st-level colleagues: asks for ticket and user, always shows a `-WhatIf` preview before changes |
| [`Reset-HelpdeskPassword.ps1`](scripts/Reset-HelpdeskPassword.ps1) | Incident: locked out / forgot password | Shows account status (why was it locked?), unlocks, sets a temporary password that must be changed at next logon |
| [`Invoke-ClientDiagnostics.ps1`](scripts/Invoke-ClientDiagnostics.ps1) | Incident: "something doesn't work" | Runs on the user's PC without admin rights: IP/APIPA, DNS server, DC lookup, LDAP/SMB reachability, **time skew vs. DC (Kerberos)**, free disk, uptime, pending reboot, last GPO refresh, drives, printer. Every finding comes with a hint (ticket/KB reference). HTML report to attach to the ticket |

### Operations & compliance
| Script | When | What it does |
|---|---|---|
| [`Get-ADAccountReport.ps1`](scripts/Get-ADAccountReport.ps1) | Weekly | Inactive (90 d), locked, expiring passwords, "never expires", never logged on, leavers ready for cleanup |
| [`Get-ComputerInventory.ps1`](scripts/Get-ComputerInventory.ps1) | Monthly / audit | Model, **serial number**, CPU, RAM, OS build, last boot, free disk, **BitLocker status**, logged-on user for every computer via CIM/WinRM; offline devices listed with last AD logon |
| [`Invoke-StaleComputerCleanup.ps1`](scripts/Invoke-StaleComputerCleanup.ps1) | Quarterly | Report of computers inactive > 90 days; with `-Disable` + ticket: disable, note, move to `OU=Disabled`. Servers are never touched, nothing is deleted |
| [`Get-AccessReview.ps1`](scripts/Get-AccessReview.ps1) | Half-yearly (GDPR) | Resolves every `DL_FS_*` group down to the person: who has Read/Modify on which share and **via which group**. Flags disabled accounts still in groups and users added directly (bypassing AGDLP) |

### Shared module: [`src/NorthwindTools.psm1`](src/NorthwindTools.psm1)
| Function | Purpose |
|---|---|
| `ConvertTo-NLUsername` | `firstname.lastname`, handles ä→ae, ß→ss, é→e, Turkish ı→i, max. 20 characters |
| `New-NLRandomPassword` | Cryptographically random, all character classes, no ambiguous characters (0/O, 1/l) |
| `Test-NLNewHireRow` | Validates HR data before anything is created |
| `Get-NLHealthStatus` | Turns a value into OK / WARN / CRIT against thresholds (disk %, time skew, uptime) |
| `ConvertTo-NLHtmlReport` | Same styled, HTML-encoded report layout for every script |
| `Write-NLLog` | Audit log: timestamp, admin, ticket, to `logs/yyyy-MM-dd.log` |

## Usage
```powershell
# On NW-DC01 (or a machine with RSAT), as an account with rights on OU=Northwind
cd C:\Lab\03-powershell-ad-automation\scripts

# Easiest: the menu
.\Start-HelpdeskToolkit.ps1

# Or directly:
.\New-UserOnboarding.ps1 -CsvPath ..\data\new-hires.csv -TicketNumber REQ-1001 -WhatIf
.\Invoke-UserMover.ps1 -SamAccountName sophie.krueger -NewDepartment Sales -NewManager anna.schmidt -TicketNumber REQ-1031 -WhatIf
.\Invoke-UserOffboarding.ps1 -SamAccountName rene.lefevre -TicketNumber REQ-1014
.\Reset-HelpdeskPassword.ps1 -SamAccountName juergen.mueller -TicketNumber INC-2001 -UnlockOnly
.\Get-ComputerInventory.ps1 -Open
.\Invoke-StaleComputerCleanup.ps1                 # report only
.\Get-AccessReview.ps1 -Open

# On the user's PC (no admin, no RSAT needed):
.\Invoke-ClientDiagnostics.ps1 -TicketNumber INC-1004 -Open
```

Sample input: [`data/new-hires.csv`](data/new-hires.csv) contains 10 fictional employees, including names with umlauts, accents and a Turkish ı to test the username logic. [`data/new-hires-invalid.csv`](data/new-hires-invalid.csv) contains typical HR mistakes to show the validation.

### Example: client diagnostics output
```text
=== Client diagnostics: NW-WS-002 / kwame.mensah / INC-1004 ===
[OK  ] Network  Adapter                      Ethernet (1 Gbps)
[OK  ] Network  IP address                   10.10.10.134 / gateway 10.10.10.1
[CRIT] Network  DNS servers                  8.8.8.8, 8.8.4.4
       -> Expected 10.10.10.10. Manually set public DNS? (ticket INC-1004)
[CRIT] Domain   DC lookup (SRV)              Domain controller not found in DNS
       -> DNS server wrong or DC/DNS down
[OK  ] Domain   LDAP (logon)                 nw-dc01.corp.northwind.internal:389 reachable
[OK  ] Domain   Time difference to DC        0.4 s
[WARN] System   Free space C:                11.2 % (26.6 GB)
       -> Storage Sense, OneDrive Files On-Demand (ticket INC-1012)
[OK  ] Policy   Last computer GPO refresh    2026-11-26 08:12 (1.5 h ago)
[WARN] User     Mapped drives                none
       -> Group membership? Sign out/in? (KB-DE-03)
```
*(Illustrative output. The real lab run of the same scenario: [broken](screenshots/diagnostics-broken.png) and [fixed](screenshots/diagnostics-fixed.png).)*

## Design principles
- **Safe by default:** every change supports `-WhatIf` / `-Confirm`; offboarding has `ConfirmImpact = High`
- **Idempotent:** a person who already exists (same first and last name) is skipped with a warning; a *different* person with the same name gets `anna.schmidt2` with `-AllowDuplicateName`
- **No secrets in code:** passwords are generated at runtime with a cryptographic RNG; the hand-over CSV is written to `output/`, which is git-ignored
- **Audit trail:** every action is logged to `logs/yyyy-MM-dd.log` with timestamp, admin and ticket number
- **Nothing is deleted:** leavers are disabled and moved; deletion is a separate, reviewed step
- **Validate first, change second:** onboarding checks the whole CSV before creating a single account
- **Least privilege for the service desk:** diagnostics run as the user, reports are read-only, only lifecycle scripts change AD
- **Tested:** the shared module has 33 Pester unit tests; GitHub Actions parses every script, runs PSScriptAnalyzer and the tests on each push

## Lab evidence
- [x] Onboarding preview with `-WhatIf` (3 users, Leyla skipped as already existing; no Fischer in AD before the run) → [screenshot](screenshots/onboarding.png)
- [x] Real run (REQ-1006): René Lefèvre, Mia Fischer, Jonas Weber created with title, department and manager; René and Jonas in `GG_Warehouse` → [screenshot](screenshots/users-created.png)
- [x] Offboarding (REQ-1014): René Lefèvre disabled, password scrambled, removed from `GG_Warehouse`, moved to `OU=Disabled`, ticket in the description → [screenshot](screenshots/offboarding.png). The run exposed a counting bug (*"removed from  group(s)"* with one group), fixed in the script
- [x] Help desk unlock: Jürgen (locked, BadLogonCount 5) shown with status and unlocked for INC-1001; René (leaver, disabled) **refused** with a warning → [screenshot](screenshots/helpdesk-reset.png)
- [x] Weekly AD account report (HTML): summary, findings and an overview of all 13 accounts; René flagged as leaver, passwords expiring within the chosen window → [screenshot](screenshots/report.png). The first lab run produced an empty page (a new domain has no findings), so the report now always lists all accounts and says *No entries* for empty sections
- [x] Audit log of the day: onboarding REQ-1006, mover REQ-1031, offboarding REQ-1014, unlock INC-1001, refused unlock INC-1015, each with time, admin and ticket → [screenshot](screenshots/log.png)
- [x] Onboarding stopped by validation with `new-hires-invalid.csv`: department `Vertrieb` (the INC-1005 cause), empty first name, German date format; the one valid row (Mia Fischer) was **not** created either → [screenshot](screenshots/validation.png)
- [x] Mover (REQ-1031): Sophie Krüger Warehouse → Sales: removed from `GG_Warehouse`, added to `GG_Sales`, moved to `OU=Sales`, title/manager/description updated → [screenshot](screenshots/mover.png)
- [x] Client diagnostics on NW-WS-001 as in ticket INC-1004 (DNS set to 8.8.8.8): 4 CRIT (DNS servers, DC lookup, LDAP, SMB) with hints → [report](screenshots/diagnostics.png) · [console](screenshots/diagnostics-broken.png); after resetting DNS everything is green except *Mapped drives* (the Administrator has none, correct) → [console](screenshots/diagnostics-fixed.png)
- [x] Inventory via CIM/WinRM: first run NW-WS-001 *Online: No* (WinRM is off on Windows 11 clients by default); after `Enable-PSRemoting` both machines report model, serial, CPU, RAM, build and disk. BitLocker **CRIT** on the client (lab VM not encrypted, handled in project 05) → [screenshot](screenshots/inventory.png)
- [x] Access review with two planted mistakes: Kwame added directly to `DL_FS_Sales_R` (**WARN**, bypasses AGDLP) and leaver René back in `GG_Warehouse` (**CRIT**). René shows up **twice**, because `GG_Warehouse` is nested in `GG_AllStaff`, which has Modify on Public: one wrong membership opened two shares → [report](screenshots/access-review.png). After removing both: 0 issues on every share → [console](screenshots/access-review-clean.png)
- [x] Service desk menu → [screenshot](screenshots/toolkit.png); mover for Mia Fischer through the menu: `-WhatIf` preview, answered *N* → *Cancelled*, nothing changed → [screenshot](screenshots/toolkit-preview.png)

## Ideas for next steps
- Read new hires directly from a SharePoint list / HR system export
- Send the weekly report by e-mail via Microsoft Graph
- Extend onboarding to M365 licensing (see [project 04](https://github.com/BigDougCed/04-m365-entra-id))

## Skills shown
PowerShell (advanced functions, modules, `SupportsShouldProcess`, pipeline input, error handling, CIM/WinRM, HTML reporting) · ActiveDirectory module · client troubleshooting · asset inventory · access reviews (GDPR) · Pester (data-driven tests) · PSScriptAnalyzer · GitHub Actions CI · identity lifecycle (joiner/mover/leaver)

---

<p align="center"><sub><a href="https://github.com/BigDougCed/02-active-directory-gpo">02 AD &amp; GPO</a> &nbsp;·&nbsp; <a href="https://github.com/BigDougCed">Portfolio</a> &nbsp;·&nbsp; <a href="https://github.com/BigDougCed/04-m365-entra-id">04 M365 &amp; Entra ID</a></sub></p>
