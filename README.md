# Maintain-ChildAccount-Portable

A portable, fully documented Windows maintenance script for machines where a child account is managed via Microsoft Family Safety. Run it as a parent logged in as Administrator. It works on any Windows machine without modification and auto-detects everything at runtime including the child's account.

---

## TL;DR

Run this script as Administrator (parent account) on your child's Windows machine. It finds the child account automatically, takes a pre-change backup, applies privacy and performance settings that are safe alongside Microsoft Family Safety, verifies the result, installs Windows and application updates, registers two weekly maintenance tasks, and produces a colour-coded summary. Interactive mode lets you review and approve each change individually before it is applied.

---

## Why This Exists

Standard Windows hardening scripts disable services and telemetry settings that Microsoft Family Safety depends on. Running a generic hardening script on a child's machine will silently break parental controls, screen time enforcement, web content filtering, and activity reporting. This script applies a measured set of improvements that are specifically compatible with Family Safety while still meaningfully improving privacy and performance.

---

## Features

- **Fully portable** - no hardcoded usernames, account names, or machine names. Works for any parent and any child account setup.
- **Child account auto-detection** - finds enabled, non-admin, non-system accounts automatically. Confirms with you before proceeding. Prompts for manual entry if multiple candidates exist. Accounts are compared by SID, not name, so Microsoft-account users are identified correctly.
- **Profile path resolved by SID** - the child's profile folder is read from the registry profile list rather than assumed to match the username, so temp cleanup targets the right folder even when the two differ (as they usually do for Microsoft accounts).
- **Interactive or Automatic mode** - step through each section with full Info/Benefits/Considerations documentation, or apply everything unattended.
- **Pre-change backup** - captures registry state and service states before making any change. Stored in a dated subfolder and copied to `PRE-CHANGE-LATEST` for quick access.
- **Family Safety verification** - Phase 2 checks that Family Safety dependencies (CDPSvc, DiagTrack, telemetry value) are intact, not just that hardening settings applied.
- **Interruption protection** - Windows Update service is suspended during the run to prevent forced reboots mid-session and restored to its original state in a try/finally block regardless of how the script exits.
- **Windows Update integration** - installs OS patches via PSWindowsUpdate and upgrades all third-party applications via winget.
- **Weekly scheduled tasks** - registers `ChildWeeklyWingetUpgrade` (Sunday 08:00, runs as the parent account) and `ChildWeeklyTempCleanup` (Sunday 09:00, runs as SYSTEM) with `StartWhenAvailable`.
- **Colour-coded summary table** - every section, its status, and all verification results displayed clearly at the end.
- **Progress logging** - writes a log file after each section for audit and troubleshooting.

---

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1 (included in Windows). Run it from Windows PowerShell, not PowerShell 7: the WMI cmdlets the script relies on are absent there.
- Parent logged in as an Administrator account (the script refuses to start otherwise)
- Microsoft Family Safety configured on the child's account
- Internet access (for PSWindowsUpdate and winget upgrade phases)

---

## How to Use

1. Log in to the child's machine using the parent (Administrator) account
2. Download `Maintain-ChildAccount-Portable.ps1`
3. Open Windows PowerShell as Administrator
4. Run the following commands:

```powershell
Unblock-File .\Maintain-ChildAccount-Portable.ps1
Set-ExecutionPolicy RemoteSigned -Scope CurrentUser
.\Maintain-ChildAccount-Portable.ps1
```

5. Review the auto-detected machine context
6. Confirm or correct the detected child account username
7. Confirm you want to proceed
8. Select **I** for Interactive mode or **A** for Automatic mode
9. Follow the prompts

---

## What It Does

The script runs in four phases plus a final summary.

### Phase 0 - Detect
Auto-detects the admin username, profile path, machine name, and OneDrive path. Finds the child account automatically or prompts for it, comparing SIDs against the Administrators group. Validates the child account exists and resolves its profile folder from the registry by SID. Captures a full pre-change backup of all registry keys that will be modified.

### Phase 1 - Apply (8 sections)

| Section | What it does |
|---|---|
| 1. Safety Check | Confirms the child account's SID is not in the local Administrators group. Flags immediately if this check fails, and reports a warning (not a pass) if the group cannot be enumerated. |
| 2. Telemetry | Sets AllowTelemetry to **1 (Basic)**, not 0. Preserves Family Safety activity reporting. Home and Pro editions treat 0 as 1 anyway; the real dependency is the DiagTrack service, which is left running. |
| 3. Location Tracking | Disables Windows location services machine-wide. Clears location history. Does not affect Family Safety location tracking. |
| 4. Activity History | Disables Windows Timeline activity logging via policy keys. Does not disable CDPSvc (Family Safety depends on it). |
| 5. Power Plan | Applies High Performance on battery-powered machines (laptops), Ultimate Performance on desktops. Auto-detects via WMI. |
| 6. Temp File Cleanup | Clears Windows Temp, child and admin user Temp folders, and Prefetch. The child's folder comes from the registry profile list by SID. If the child has never signed in there is no profile yet and only the system and admin folders are cleared. |
| 7. Disk Health Check | Reports free space and flags if below 10GB. |
| 8. Startup Items Review | Lists non-Microsoft startup entries for parent review. Informational only, nothing removed automatically. |

### Phase 2 - Verify
Checks the state of every key control after changes are applied. Importantly, this also verifies that Family Safety dependencies are **intact**:

- Telemetry is value 1 (Basic), not 0
- CDPSvc is not disabled
- DiagTrack is not disabled
- Location tracking is disabled
- Child account is still a standard user
- Disk space is healthy

### Phase 3 - Tasks
Registers two weekly scheduled tasks with `StartWhenAvailable`:

| Task name | Schedule | Runs as | Purpose |
|---|---|---|---|
| ChildWeeklyWingetUpgrade | Every Sunday 08:00 | The parent account that ran the script | Upgrades all winget-managed packages |
| ChildWeeklyTempCleanup | Every Sunday 09:00 | SYSTEM | Clears temp files across system and user profiles |

The winget task runs as the parent account rather than SYSTEM because `winget` is a per-user app alias that SYSTEM cannot resolve; a SYSTEM task would fail silently every week. It therefore fires only while the parent account is signed in, and catches up at the next sign-in. To exclude an application from unattended upgrades, pin it with `winget pin add --id <PackageId>`.

### Phase 4 - Update
Installs PSWindowsUpdate module if not present. Applies all pending Windows OS and driver patches. Runs `winget upgrade --all` for third-party applications.

---

## What Is Deliberately NOT Done

The following settings from the adult hardening script are intentionally omitted here because they would break Microsoft Family Safety:

| Setting | Why it is omitted |
|---|---|
| Telemetry set to 0 | Breaks Family Safety activity reporting |
| DiagTrack disabled | Family Safety reporting relies on this service |
| CDPSvc disabled | Family Safety depends on Connected Devices Platform |
| LLMNR and NetBIOS disabled | Not necessary on a home network child machine |
| DNS over HTTPS system-wide | Can interfere with Family Safety web content filtering |
| Audit policy changes | Not relevant for a child machine |
| Cipher free space wipe | Not needed on a routinely maintained child machine |
| Ultimate Performance (on laptops) | Wrong for battery-powered devices |

---

## Output Files

All output is written to `Maintenance-Stuff` inside the admin's OneDrive Documents folder. If OneDrive is not present, falls back to `C:\Maintenance-Stuff`.

```
Maintenance-Stuff\
  2026-04-26\
    PRE-CHANGE\
      Registry_*.reg           ← pre-run registry snapshots
      Services_State_PRE.csv   ← pre-run service states
      README.txt
  PRE-CHANGE-LATEST\           ← copy of most recent pre-run state
  child-maintenance-log.txt    ← full run log
  child-maintenance-progress.log  ← section completion log
  winget-upgrade-log.txt       ← weekly winget upgrade output
  cleanup-log.txt              ← weekly temp cleanup output
```

---

## Family Safety - What This Script Does Not Replace

This script handles machine-level privacy and maintenance settings. It does not configure Microsoft Family Safety itself. Family Safety must be set up separately at family.microsoft.com and includes:

- Screen time limits per device and per app
- Web content filtering and age-appropriate browsing
- App and game purchase approval
- Weekly activity email reports to the parent
- Location sharing via the Family Safety app
- Ask to buy requests for Microsoft Store purchases

Check family.microsoft.com regularly to review your child's weekly activity report. The reminder is printed at the end of every script run.

---

## Compatibility

Tested on Windows 11 Home and Pro. Compatible with Windows 10. Microsoft Family Safety requires the child to be signed into a Microsoft account. Local-only accounts are not supported by Family Safety.

---

## Important Notes

- Run as the parent Administrator account, not the child's account, from Windows PowerShell 5.1.
- The child's account must be linked to a Microsoft account for Family Safety to function. This script does not change account types.
- If Family Safety activity reporting stops working after running this script, check that telemetry is value 1 (not 0) and that CDPSvc and DiagTrack are not disabled. The Phase 2 verification checks all of these automatically. The dependency of Family Safety reporting on these services is based on observed behaviour rather than a published Microsoft statement; treat it as a working assumption.
- A reboot is recommended after the script completes.
- Do not run the companion adult hardening script (`Harden-Windows-Portable-Documented`) on this machine. It will break Family Safety.

---

## Safety Notice

This script modifies Windows configuration. Review it before use and test on non-critical systems first. No warranty is provided.

---

## Licence

MIT. See [LICENSE](LICENSE).
