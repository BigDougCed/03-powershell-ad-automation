<p align="center"><img src="assets/banner.svg" alt="PowerShell AD Automation" width="100%"></p>

<p align="center"><a href="https://github.com/BigDougCed/03-powershell-ad-automation/actions/workflows/ci.yml"><img src="https://github.com/BigDougCed/03-powershell-ad-automation/actions/workflows/ci.yml/badge.svg" alt="CI"></a> <img src="https://img.shields.io/badge/PowerShell-5391FE?style=flat-square&logo=powershell&logoColor=white" alt="PowerShell"> <img src="https://img.shields.io/badge/Active_Directory-0A4D8C?style=flat-square&logo=microsoft&logoColor=white" alt="Active Directory"> <img src="https://img.shields.io/badge/Pester-5391FE?style=flat-square" alt="Pester"></p>

> [!NOTE]
> **Kurzfassung (DE):** PowerShell-Skripte für typische Service-Desk- und Admin-Aufgaben im Active Directory: **Onboarding** neuer Mitarbeitender aus einer HR-CSV-Datei (inkl. Umlaut-Umwandlung ä→ae), **Offboarding** nach Austrittscheckliste, **Passwort-Reset/Entsperren** für den 1st-Level-Support und ein wöchentlicher **AD-Bericht** (inaktive, gesperrte und riskante Konten). Mit Protokollierung, `-WhatIf`-Vorschau und automatisierten Tests (Pester, GitHub Actions).

Runs against the lab domain from [01](https://github.com/BigDougCed/01-homelab-build) and the OU/group structure from [02](https://github.com/BigDougCed/02-active-directory-gpo).

## Scripts

| Script | Ticket type | What it does |
|---|---|---|
| [`New-UserOnboarding.ps1`](scripts/New-UserOnboarding.ps1) | Request: new hire | Creates users from HR's CSV in the right department OU, sets manager/title, random initial password, adds to `GG_<Department>`, writes a hand-over list |
| [`Invoke-UserOffboarding.ps1`](scripts/Invoke-UserOffboarding.ps1) | Request: leaver | Backs up group memberships, disables, scrambles the password, removes groups, documents ticket in the account, moves to `OU=Disabled` |
| [`Reset-HelpdeskPassword.ps1`](scripts/Reset-HelpdeskPassword.ps1) | Incident: locked out / forgot password | Shows account status (why was it locked?), unlocks, sets a temporary password that must be changed at next logon |
| [`Get-ADAccountReport.ps1`](scripts/Get-ADAccountReport.ps1) | Weekly hygiene | HTML + CSV report: inactive (90 d), locked, expiring passwords, "never expires", never logged on, leavers ready for cleanup |
| [`src/NordLichtTools.psm1`](src/NordLichtTools.psm1) | Shared module | Username builder (ä→ae, ß→ss, é→e, Turkish ı→i), secure password generator, audit logging |

## Usage
```powershell
# On DC01 (or a machine with RSAT), as an account with rights on OU=NordLicht
cd C:\Lab\03-powershell-ad-automation\scripts

# 1. Onboarding: preview, then run
.\New-UserOnboarding.ps1 -CsvPath ..\data\new-hires.csv -TicketNumber REQ-1001 -WhatIf
.\New-UserOnboarding.ps1 -CsvPath ..\data\new-hires.csv -TicketNumber REQ-1001

# 2. Help desk: user locked out
.\Reset-HelpdeskPassword.ps1 -SamAccountName juergen.mueller -TicketNumber INC-2001 -UnlockOnly

# 3. Offboarding (asks for confirmation, ConfirmImpact = High)
.\Invoke-UserOffboarding.ps1 -SamAccountName rene.lefevre -TicketNumber REQ-1002

# 4. Weekly report
.\Get-ADAccountReport.ps1 -Open
```

Sample input: [`data/new-hires.csv`](data/new-hires.csv) contains 10 fictional employees, including names with umlauts, accents and a Turkish ı to test the username logic.

## Design principles
- **Safe by default:** every change supports `-WhatIf` / `-Confirm`; offboarding has `ConfirmImpact = High`
- **Idempotent:** a duplicate name gets `anna.schmidt2` instead of an error
- **No secrets in code:** passwords are generated at runtime with a cryptographic RNG; the hand-over CSV is written to `output/`, which is git-ignored
- **Audit trail:** every action is logged to `logs/yyyy-MM-dd.log` with timestamp, admin and ticket number
- **Nothing is deleted:** leavers are disabled and moved; deletion is a separate, reviewed step
- **Tested:** the shared module has Pester unit tests; GitHub Actions parses every script, runs PSScriptAnalyzer and the tests on each push

## Lab evidence
- [ ] Onboarding run with `-WhatIf` and for real → `screenshots/onboarding.png`
- [ ] ADUC: new users in their department OUs → `screenshots/users-created.png`
- [ ] Offboarded user in `OU=Disabled` with description → `screenshots/offboarding.png`
- [ ] HTML report in the browser → `screenshots/report.png`
- [ ] Log file excerpt → `screenshots/log.png`

## Ideas for next steps
- Read new hires directly from a SharePoint list / HR system export
- Send the weekly report by e-mail via Microsoft Graph
- Extend onboarding to M365 licensing (see [project 04](https://github.com/BigDougCed/04-m365-entra-id))

## Skills shown
PowerShell (advanced functions, modules, `SupportsShouldProcess`, pipeline input, error handling) · ActiveDirectory module · Pester · PSScriptAnalyzer · GitHub Actions CI · identity lifecycle (joiner/mover/leaver)

---

<p align="center"><sub><a href="https://github.com/BigDougCed/02-active-directory-gpo">02 AD &amp; GPO</a> &nbsp;·&nbsp; <a href="https://github.com/BigDougCed">Portfolio</a> &nbsp;·&nbsp; <a href="https://github.com/BigDougCed/04-m365-entra-id">04 M365 &amp; Entra ID</a></sub></p>
