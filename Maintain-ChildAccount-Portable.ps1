#Requires -RunAsAdministrator
# =============================================================================
# Maintain-ChildAccount-Portable.ps1
# Portable Child Account Maintenance Script - Fully Documented Edition
# Auto-detects machine, admin account, and child account at runtime
# Last updated: September 2026
# Run as Administrator from Windows PowerShell 5.1 (not PowerShell 7)
# =============================================================================
#
# PURPOSE
# A portable maintenance script for Windows machines where a child account is
# managed via Microsoft Family Safety. Designed to be run by a parent logged
# in as an administrator. Works on any Windows machine without modification.
# All paths, usernames, and machine names are detected at runtime.
#
# This is NOT an aggressive hardening script. It applies a measured set of
# privacy and performance improvements that are safe alongside Microsoft
# Family Safety without breaking parental controls, activity reporting,
# screen time enforcement, or content filtering.
#
# HOW TO USE
# 1. Copy this script to the child's machine
# 2. Log in as the administrator (parent) account
# 3. Open Windows PowerShell as Administrator (the built-in 5.1, not pwsh 7)
# 4. Unblock-File .\Maintain-ChildAccount-Portable.ps1
# 5. Set-ExecutionPolicy RemoteSigned -Scope CurrentUser
# 6. .\Maintain-ChildAccount-Portable.ps1
# 7. At the prompt, confirm or enter the child account username
# 8. Select Interactive or Automatic mode
#
# PHASES
# Phase 0 - Detect:   machine context, child account detection, pre-change backup
# Phase 1 - Apply:    8 maintenance sections with optional interactive mode
# Phase 2 - Verify:   independent state checks after changes are applied
# Phase 3 - Tasks:    weekly scheduled task registration (winget + cleanup)
# Phase 4 - Update:   Windows OS patches via PSWindowsUpdate + winget now
# Final    - Summary: colour-coded results table
#
# WHAT IS DELIBERATELY NOT DONE
# The following settings from the adult hardening script are intentionally
# omitted here because they would break Microsoft Family Safety:
# - Telemetry set to 0 (breaks Family Safety activity reporting - set to 1 here)
# - CDPSvc and CDPUserSvc disabled (Family Safety depends on these)
# - DiagTrack disabled (Family Safety reporting relies on this)
# - Ultimate Performance power plan (wrong for a battery-powered laptop)
# - LLMNR and NetBIOS disabled (not necessary on a home network child machine)
# - Audit policy changes (not relevant for a child machine)
# - DNS over HTTPS system-wide (can break Family Safety web filtering)
# - Cipher free space wipe (not needed on a maintained child machine)
#
# ACCOUNT IDENTIFICATION
# Accounts are compared by SID, never by name. Microsoft-account users show
# up in the Administrators group as "MicrosoftAccount\name@example.com" while
# Get-LocalUser reports their short local name, so a name comparison never
# matches and would wrongly report an admin-level child as a standard user.
# Family Safety requires a Microsoft account, so this is the normal case.
#
# INTERRUPTION PROTECTION
# A progress log is written after each section. If the script is interrupted,
# the log shows exactly what completed. Windows Update service is suspended
# during Phase 1 to prevent forced reboots mid-run and restored to its
# original state in a try/finally block regardless of how the script exits.
#
# =============================================================================


# =============================================================================
# HELPER FUNCTIONS
# Defined before any code runs so they are available throughout the script.
# =============================================================================

function Write-Progress-Log {
    param([string]$Message)
    if ($script:ProgressLog) {
        "$((Get-Date -Format 'HH:mm:ss')) $Message" | Out-File $script:ProgressLog -Append -Encoding UTF8
    }
}

function Confirm-Section {
    param(
        [string]$SectionName,
        [string]$Info,
        [string]$Benefits,
        [string]$Considerations
    )
    if (-not $script:Interactive) { return $true }

    Write-Host "`n============================================================" -ForegroundColor DarkGray
    Write-Host "  SECTION: $SectionName" -ForegroundColor White
    Write-Host "------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  INFO:" -ForegroundColor Cyan
    $Info -split "`n" | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }
    Write-Host "`n  BENEFITS:" -ForegroundColor Green
    $Benefits -split "`n" | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }
    Write-Host "`n  CONSIDERATIONS:" -ForegroundColor Yellow
    $Considerations -split "`n" | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }
    Write-Host "============================================================" -ForegroundColor DarkGray

    $Choice = Read-Host "`nApply this section? (Y/N)"
    return ($Choice -eq "Y" -or $Choice -eq "y")
}

function Record-Section {
    param([string]$Name, [string]$Status)
    $script:SectionResults += [PSCustomObject]@{ Section = $Name; Status = $Status }
    Write-Progress-Log "SECTION $Name : $Status"
}

$SectionCount = 8

# Runs one maintenance section: interactive confirmation, the action itself,
# and result recording. The action may change $script:SectionStatus (default
# "APPLIED") to OK, WARNING or REVIEW. Inside the scriptblock, append to
# $script:Warnings (not $Warnings) so the value survives the scope boundary.
function Invoke-Section {
    param(
        [int]$Number,
        [string]$Key,
        [string]$Title,
        [string]$Info,
        [string]$Benefits,
        [string]$Considerations,
        [scriptblock]$Action
    )
    Write-Host "`n[$Number/$SectionCount] $Title..." -ForegroundColor Yellow

    if (-not (Confirm-Section -SectionName $Title -Info $Info -Benefits $Benefits -Considerations $Considerations)) {
        Write-Host "  Skipped." -ForegroundColor DarkGray
        Record-Section $Key "SKIPPED"
        return
    }
    $script:SectionStatus = "APPLIED"
    try {
        & $Action | Out-Null
        Record-Section $Key $script:SectionStatus
    } catch {
        Write-Host "  FAILED: $($_.Exception.Message)" -ForegroundColor Red
        $script:Warnings += "Section $Number ($Title) failed: $($_.Exception.Message)"
        Record-Section $Key "FAILED"
    }
}

# SIDs of every member of the local Administrators group, or $null if the
# group could not be enumerated. Get-LocalGroupMember throws on some Windows
# 11 builds when the group contains orphaned or Entra ID members; ADSI is
# used as a fallback because it tolerates them. Callers must treat $null as
# "unknown", never as "no administrators".
function Get-AdministratorSids {
    try {
        $Members = Get-LocalGroupMember -Group "Administrators" -ErrorAction Stop
        return @($Members | ForEach-Object { $_.SID.Value })
    } catch {
        try {
            $Group = [ADSI]"WinNT://./Administrators,group"
            $Sids = @()
            foreach ($Member in @($Group.Invoke("Members"))) {
                $Bytes = $Member.GetType().InvokeMember("objectSid", "GetProperty", $null, $Member, $null)
                $Sids += (New-Object System.Security.Principal.SecurityIdentifier($Bytes, 0)).Value
            }
            return $Sids
        } catch {
            return $null
        }
    }
}

function Restore-WindowsUpdateService {
    if ($script:WUOriginalStartType) {
        Set-Service -Name "wuauserv" -StartupType $script:WUOriginalStartType -ErrorAction SilentlyContinue
    }
    if ($script:WUWasRunning) {
        Start-Service -Name "wuauserv" -ErrorAction SilentlyContinue
    }
}


# =============================================================================
# PHASE 0: DETECT MACHINE CONTEXT
#
# INFO:
#   Everything the script needs is derived from Windows environment variables
#   and interactive prompts at runtime. The admin account running the script
#   is detected automatically. The child account is auto-detected when only
#   one candidate exists and confirmed interactively, so the script works
#   for any family setup without editing. OneDrive is detected via three
#   environment variables in priority order. If not found, backup falls back
#   to a local Maintenance-Stuff folder.
#
# BENEFITS:
#   Completely portable. Works for any admin account name, any child account
#   name, any machine name, with or without OneDrive. No editing required.
#   The child account auto-detection can find the account automatically if
#   only one enabled, non-admin, non-system account exists on the machine.
#
# CONSIDERATIONS APPLYING:
#   If OneDrive is not set up for the admin account, backups stay local at
#   C:\Maintenance-Stuff. Copy the backup folder to an external location.
#   The child account prompt accepts any valid local username. If the account
#   name entered does not exist on the machine, the script warns and exits.
#   The child's profile folder is resolved from the registry profile list by
#   SID rather than assumed to match the username. If the child has never
#   signed in there is no profile yet, and per-profile clean-up is skipped.
# =============================================================================

$AdminUser    = $env:USERNAME
$AdminProfile = $env:USERPROFILE
$MachineName  = $env:COMPUTERNAME
$CurrentUserId = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$AdminUser" } else { $AdminUser }
$Date         = Get-Date -Format "yyyy-MM-dd"
$DateDisplay  = Get-Date -Format "yyyy-MM-dd HH:mm"
$Warnings     = @()
$SectionResults = @()
$Interactive  = $false

Write-Host "`n=== Child Account Maintenance Script (Portable Edition) ===" -ForegroundColor Cyan
Write-Host "Detecting machine context..." -ForegroundColor Gray

# Detect OneDrive path
$OneDrivePath = $env:OneDrive
if (!$OneDrivePath) { $OneDrivePath = $env:OneDriveConsumer }
if (!$OneDrivePath) { $OneDrivePath = $env:OneDriveCommercial }

if ($OneDrivePath -and (Test-Path $OneDrivePath)) {
    $ScriptBase = "$OneDrivePath\Documents\Maintenance-Stuff"
    $BackupRoot = "$OneDrivePath\Documents\Maintenance-Stuff"
    Write-Host "  OneDrive detected: $OneDrivePath" -ForegroundColor Green
} else {
    $ScriptBase = "C:\Maintenance-Stuff"
    $BackupRoot = "C:\Maintenance-Stuff"
    Write-Host "  OneDrive not found. Using local path: C:\Maintenance-Stuff" -ForegroundColor Yellow
    $Warnings += "OneDrive not detected. Backup stored locally at C:\Maintenance-Stuff. Copy offsite manually."
}

$BackupPath  = "$BackupRoot\$Date"
$ProgressLog = "$ScriptBase\child-maintenance-progress.log"
$LogPath     = "$ScriptBase\child-maintenance-log.txt"

New-Item -ItemType Directory -Force -Path $BackupPath | Out-Null
New-Item -ItemType Directory -Force -Path $ScriptBase | Out-Null

# Local accounts and the Administrators group, compared by SID throughout
$AllLocalUsers = @(Get-LocalUser)
$LocalUsers    = $AllLocalUsers | Select-Object -ExpandProperty Name
$AdminAccount  = Get-LocalUser -Name $AdminUser -ErrorAction SilentlyContinue
$AdminSID      = if ($AdminAccount) { $AdminAccount.SID.Value } else { "" }
$AdminSids     = Get-AdministratorSids

# System accounts to exclude when auto-detecting child account
$SystemAccounts = @("Administrator","DefaultAccount","Guest","WDAGUtilityAccount")

if ($null -eq $AdminSids) {
    Write-Host "  WARNING: Could not enumerate the Administrators group. Child auto-detection will exclude only the current account." -ForegroundColor Yellow
    $Warnings += "Could not enumerate the Administrators group. The child privilege check could not be performed. Check membership manually in Settings > Accounts."
    $CandidateAccounts = @($AllLocalUsers | Where-Object { $_.Enabled -and $_.Name -notin $SystemAccounts -and $_.SID.Value -ne $AdminSID })
} else {
    $CandidateAccounts = @($AllLocalUsers | Where-Object { $_.Enabled -and $_.Name -notin $SystemAccounts -and $_.SID.Value -notin $AdminSids })
}

Write-Host "`n  Machine:       $MachineName" -ForegroundColor Gray
Write-Host "  Admin user:    $AdminUser" -ForegroundColor Gray
Write-Host "  Admin SID:     $AdminSID" -ForegroundColor Gray
Write-Host "  Profile path:  $AdminProfile" -ForegroundColor Gray
Write-Host "  Script base:   $ScriptBase" -ForegroundColor Gray
Write-Host "  Backup path:   $BackupPath" -ForegroundColor Gray
Write-Host "  Local users:   $($LocalUsers -join ', ')" -ForegroundColor Gray

# Determine child account
if ($CandidateAccounts.Count -eq 1) {
    $ChildUser = $CandidateAccounts[0].Name
    Write-Host "`n  Auto-detected child account: $ChildUser" -ForegroundColor Green
    $Confirm = Read-Host "  Use '$ChildUser' as the child account? (Y/N)"
    if ($Confirm -ne "Y" -and $Confirm -ne "y") {
        $ChildUser = Read-Host "  Enter the child account username"
    }
} elseif ($CandidateAccounts.Count -gt 1) {
    Write-Host "`n  Multiple non-admin accounts found: $($CandidateAccounts.Name -join ', ')" -ForegroundColor Yellow
    $ChildUser = Read-Host "  Enter the child account username to maintain"
} else {
    Write-Host "`n  No standard (non-admin) accounts found." -ForegroundColor Yellow
    $ChildUser = Read-Host "  Enter the child account username to maintain"
}

# Validate the child account exists
$ChildAccount = Get-LocalUser -Name $ChildUser -ErrorAction SilentlyContinue
if (!$ChildAccount) {
    Write-Host "`nERROR: Account '$ChildUser' not found on this machine. Exiting." -ForegroundColor Red
    exit 1
}
$ChildSID = $ChildAccount.SID.Value

# Resolve the child's profile folder from the profile list by SID. The folder
# name often differs from the username (Microsoft accounts get a shortened
# name, renamed accounts keep their old folder), so it is never assumed.
$ChildProfile = $null
$ProfileEntry = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$ChildSID" -ErrorAction SilentlyContinue
if ($ProfileEntry -and $ProfileEntry.ProfileImagePath) {
    $Candidate = [Environment]::ExpandEnvironmentVariables($ProfileEntry.ProfileImagePath)
    if (Test-Path $Candidate) { $ChildProfile = $Candidate }
}
if (-not $ChildProfile) {
    Write-Host "  NOTE: No profile folder found for '$ChildUser' (account has not signed in yet). Per-profile temp cleanup will be skipped." -ForegroundColor Yellow
    $Warnings += "No profile folder exists for '$ChildUser' yet. Re-run after the child has signed in once so temp cleanup covers their profile."
}

Write-Host "  Child account: $ChildUser" -ForegroundColor Green
Write-Host "  Child SID:     $ChildSID" -ForegroundColor Gray
Write-Host "  Child profile: $(if ($ChildProfile) { $ChildProfile } else { '(none yet)' })" -ForegroundColor Gray

"=== Child Account Maintenance - $DateDisplay - Machine: $MachineName - Admin: $AdminUser - Child: $ChildUser ===" | Out-File $LogPath -Encoding UTF8
Write-Progress-Log "=== Maintenance run started. Admin: $AdminUser. Child: $ChildUser. Machine: $MachineName ==="


# =============================================================================
# PRE-CHANGE BACKUP
#
# INFO:
#   Before making any changes, the current machine state is captured to a
#   clearly labelled pre-change backup folder. This includes registry exports
#   for all keys that will be modified and a services state CSV. The backup
#   lands in a dated subfolder and is also copied to PRE-CHANGE-LATEST in
#   Maintenance-Stuff root for easy access and rollback.
#
# BENEFITS:
#   Provides a rollback reference if anything goes wrong. Allows comparison
#   between pre and post maintenance state. Captured before the confirmation
#   prompt so a snapshot exists even if the run is aborted.
#
# CONSIDERATIONS APPLYING:
#   Registry keys not yet set on this machine will show as Skipped. This is
#   expected on a first run. PRE-CHANGE-LATEST is overwritten on each run so
#   it always reflects the most recent pre-run state. Rollback is manual:
#   import the .reg files as Administrator and set service startup types
#   from the CSV.
# =============================================================================
Write-Host "`n--- PRE-CHANGE BACKUP ---" -ForegroundColor Cyan
Write-Host "Capturing current state before any changes..." -ForegroundColor Gray

$PreBackupPath = "$BackupPath\PRE-CHANGE"
$PreCopyDest   = "$ScriptBase\PRE-CHANGE-LATEST"
New-Item -ItemType Directory -Force -Path $PreBackupPath | Out-Null

$PreRegistryExports = @{
    "Telemetry"       = "HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection"
    "ActivityHistory" = "HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System"
    "LocationTracking"= "HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors"
    "PowerSettings"   = "HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Power"
}

foreach ($Name in $PreRegistryExports.Keys) {
    reg export $PreRegistryExports[$Name] "$PreBackupPath\Registry_$Name.reg" /y 2>$null
    if ($LASTEXITCODE -eq 0) { Write-Host "  Exported: $Name" -ForegroundColor Green }
    else { Write-Host "  Skipped (key not yet present): $Name" -ForegroundColor Gray }
}

$PreServicesReport = @()
foreach ($SvcName in @("DiagTrack","CDPSvc","CDPUserSvc","WSearch","wuauserv")) {
    $Svc = Get-Service -Name $SvcName -ErrorAction SilentlyContinue
    if ($Svc) {
        $StartValue = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$SvcName" -Name "Start" -ErrorAction SilentlyContinue).Start
        $PreServicesReport += [PSCustomObject]@{ Name = $Svc.Name; Display = $Svc.DisplayName; Status = $Svc.Status; StartType = $Svc.StartType; StartValue = $StartValue }
    }
}
$PreServicesReport | Export-Csv "$PreBackupPath\Services_State_PRE.csv" -NoTypeInformation

"Pre-maintenance backup captured on $DateDisplay for $MachineName. Child account: $ChildUser ($ChildSID)." | Out-File "$PreBackupPath\README.txt" -Encoding UTF8

New-Item -ItemType Directory -Force -Path $PreCopyDest | Out-Null
Copy-Item "$PreBackupPath\*" -Destination $PreCopyDest -Recurse -Force
Write-Host "  Pre-change backup complete." -ForegroundColor Green
Write-Host "  Dated copy: $PreBackupPath" -ForegroundColor Gray
Write-Host "  Latest copy: $PreCopyDest" -ForegroundColor Gray
Write-Progress-Log "Pre-change backup complete."


# Confirmation prompt
Write-Host "`nReview the detected context above." -ForegroundColor Yellow
$Confirm = Read-Host "Proceed with maintenance on $MachineName for child account '$ChildUser'? (Y/N)"
if ($Confirm -ne "Y" -and $Confirm -ne "y") {
    Write-Host "Aborted. Pre-change backup retained at: $PreCopyDest" -ForegroundColor Yellow
    exit 0
}

# Mode selection
Write-Host "`n--- MODE SELECTION ---" -ForegroundColor Cyan
Write-Host "  I = Interactive (pause at each section, confirm before applying)" -ForegroundColor Gray
Write-Host "  A = Automatic   (apply all sections without pausing)" -ForegroundColor Gray
$ModeChoice = Read-Host "Select mode (I/A)"
$Interactive = ($ModeChoice -eq "I" -or $ModeChoice -eq "i")
$ModeUsed    = if ($Interactive) { "Interactive" } else { "Automatic" }

if ($Interactive) {
    Write-Host "`nInteractive mode. You will be prompted before each section." -ForegroundColor Yellow
} else {
    Write-Host "`nAutomatic mode. All sections will be applied." -ForegroundColor Green
}


# Suspend Windows Update to prevent forced reboots during the run. The
# original startup type and running state are recorded and restored afterwards.
$WUService = Get-Service -Name "wuauserv" -ErrorAction SilentlyContinue
$script:WUOriginalStartType = if ($WUService) { $WUService.StartType } else { $null }
$script:WUWasRunning = ($WUService -and $WUService.Status -eq "Running")
if ($script:WUWasRunning) {
    Stop-Service -Name "wuauserv" -Force -ErrorAction SilentlyContinue
    Write-Host "`n  Windows Update service suspended for duration of run." -ForegroundColor Gray
}


# =============================================================================
# PHASE 1: APPLY MAINTENANCE
# Wrapped in try/finally to ensure Windows Update is always restored
# =============================================================================
Write-Host "`n--- PHASE 1: APPLYING MAINTENANCE ---" -ForegroundColor Cyan

try {


# -----------------------------------------------------------------------------
# SECTION 1: SAFETY CHECK - CHILD ACCOUNT PRIVILEGES
# -----------------------------------------------------------------------------
Invoke-Section -Number 1 -Key "SafetyCheck" -Title "Safety Check - Child Account Privileges" `
    -Info "Verifies the child account is a standard user and not a member of the Administrators group. An administrator-level child account can bypass every control Microsoft Family Safety provides including screen time limits, content filters, purchase restrictions, and activity reporting." `
    -Benefits "Confirms the Family Safety model is intact before any maintenance is performed. If this check fails it is flagged clearly as a warning so the parent can investigate and fix it before the machine is returned to the child." `
    -Considerations "The check compares the child account's SID against the SIDs of the local Administrators group members. Names are not used: a Microsoft-account member appears in the group as MicrosoftAccount\name@example.com, which never matches the short local username. If the account has been granted admin rights deliberately (e.g. during troubleshooting and forgotten), this check will catch it. Remove admin rights via Settings > Accounts > Family & other users. If the group cannot be enumerated at all, the check reports a warning rather than a pass." `
    -Action {
    if ($null -eq $AdminSids) {
        Write-Host "  WARNING: Could not enumerate the Administrators group. Check $ChildUser's account type manually." -ForegroundColor Red
        $script:SectionStatus = "WARNING"
    } elseif ($AdminSids -contains $ChildSID) {
        $script:Warnings += "WARNING: '$ChildUser' has Administrator rights. Remove immediately via Settings > Accounts > Family & other users."
        Write-Host "  WARNING: $ChildUser has admin rights. Fix this immediately." -ForegroundColor Red
        $script:SectionStatus = "WARNING"
    } else {
        Write-Host "  OK: $ChildUser is a standard user." -ForegroundColor Green
        $script:SectionStatus = "OK"
    }
    "Safety check complete. Child account: $ChildUser ($ChildSID). Status: $($script:SectionStatus)" | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 2: TELEMETRY
# -----------------------------------------------------------------------------
Invoke-Section -Number 2 -Key "Telemetry" -Title "Telemetry" `
    -Info "Windows collects and transmits diagnostic and usage data to Microsoft continuously via the DiagTrack service. The AllowTelemetry policy controls how much data is collected. On a child machine this must be set to Basic (value 1) not Off (value 0). Value 0 can interfere with Microsoft Family Safety activity reporting which the parent relies on to understand what the child is doing online and on the machine." `
    -Benefits "Reduces the volume of data Microsoft collects while preserving the minimum telemetry that Microsoft Family Safety requires for activity reporting to function correctly. Value 1 (Basic) is the right balance for a Family Safety managed machine. It collects hardware and basic usage data but not browsing history or content details beyond what Family Safety needs." `
    -Considerations "Do NOT set this to 0 on a child machine. The adult portable hardening script sets telemetry to 0 which is why that script must never be run on this machine. Note that Home and Pro editions treat value 0 as 1 anyway; the real dependency is the DiagTrack service, which this script leaves running. If Family Safety activity reporting stops working (parent stops receiving weekly email reports, web activity is not logged), check this value is 1 and that DiagTrack is not disabled." `
    -Action {
    $TelemetryKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"
    If (!(Test-Path $TelemetryKey)) { New-Item -Path $TelemetryKey -Force | Out-Null }
    Set-ItemProperty -Path $TelemetryKey -Name "AllowTelemetry" -Value 1 -Type DWord

    Write-Host "  Done. Telemetry set to Basic (value 1, minimum safe for Family Safety)." -ForegroundColor Green
    "Telemetry set to Basic (1)." | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 3: LOCATION TRACKING
# -----------------------------------------------------------------------------
Invoke-Section -Number 3 -Key "LocationTracking" -Title "Location Tracking" `
    -Info "Windows includes a location service that allows applications to request the device's physical location via GPS, WiFi triangulation, or IP geolocation. Location history is stored locally in C:\ProgramData\Microsoft\Windows\LocationHistory and can be queried by applications in the background without prominent user notification. For a child's machine this creates an unnecessary privacy exposure." `
    -Benefits "Disabling Windows location services prevents applications from silently accessing location data. Clearing the stored location history removes any previously recorded location data. Reduces the amount of sensitive data stored on the machine accessible to any software installed by or for the child." `
    -Considerations "This disables Windows location services at the machine policy level via Group Policy registry keys, which is more persistent than the Settings toggle and survives user-level changes. Microsoft Family Safety location sharing runs through the Family Safety mobile app on the child's phone, not the Windows location service, and is not affected by this setting. VPNs use IP-based location which is also not affected." `
    -Action {
    $LocationKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors"
    If (!(Test-Path $LocationKey)) { New-Item -Path $LocationKey -Force | Out-Null }
    Set-ItemProperty -Path $LocationKey -Name "DisableLocation" -Value 1 -Type DWord

    $LocationHistory = "C:\ProgramData\Microsoft\Windows\LocationHistory"
    If (Test-Path $LocationHistory) {
        Get-ChildItem $LocationHistory -Recurse -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
    }

    Write-Host "  Done. Location services disabled and history cleared." -ForegroundColor Green
    "Location tracking disabled." | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 4: ACTIVITY HISTORY (WINDOWS TIMELINE)
# -----------------------------------------------------------------------------
Invoke-Section -Number 4 -Key "ActivityHistory" -Title "Activity History (Windows Timeline)" `
    -Info "Windows Activity History (formerly Windows Timeline) logs every application opened and file accessed, building a detailed record of machine usage. This data is stored locally in the ConnectedDevicesPlatform folder and was previously synced to Microsoft servers when signed into a Microsoft account. It is separate from Microsoft Family Safety activity reporting which runs through its own dedicated channel." `
    -Benefits "Disabling Windows Timeline activity logging removes an unnecessary local activity database that is not required on a child machine. Family Safety activity reporting via the portal at family.microsoft.com continues to work regardless of this setting because it uses a different data pipeline. Reducing local data stores limits what is exposed if the machine is accessed without parental oversight." `
    -Considerations "This section deliberately does NOT disable CDPSvc or CDPUserSvc (Connected Devices Platform services), unlike the adult hardening script. These services must remain active for Microsoft Family Safety to function correctly. Only the registry policy keys that control activity feed logging are set here. The CDP services themselves are left untouched." `
    -Action {
    $ActivityKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"
    If (!(Test-Path $ActivityKey)) { New-Item -Path $ActivityKey -Force | Out-Null }
    Set-ItemProperty -Path $ActivityKey -Name "EnableActivityFeed" -Value 0 -Type DWord
    Set-ItemProperty -Path $ActivityKey -Name "PublishUserActivities" -Value 0 -Type DWord
    Set-ItemProperty -Path $ActivityKey -Name "UploadUserActivities" -Value 0 -Type DWord

    Write-Host "  Done. Windows Timeline activity logging disabled." -ForegroundColor Green
    "Activity history (Windows Timeline) disabled." | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 5: POWER PLAN
# -----------------------------------------------------------------------------
Invoke-Section -Number 5 -Key "PowerPlan" -Title "Power Plan" `
    -Info "Windows power plans control CPU frequency scaling, disk spin-down, display sleep, and other hardware behaviour. The default Balanced plan reduces CPU clock speeds during low-load periods to save power. High Performance keeps the CPU running at a higher frequency. This script always applies High Performance rather than Ultimate Performance because child machines are typically battery-powered laptops where battery life matters alongside performance." `
    -Benefits "High Performance makes the machine more responsive than the default Balanced plan, reducing frustration for a child who may be watching video, gaming, or doing schoolwork. It is an appropriate compromise between performance and battery life for a laptop used around the home. The machine stays plugged in more than an adult mobile worker's machine, making the battery tradeoff acceptable." `
    -Considerations "The script checks for battery presence via WMI Win32_Battery. If no battery is detected (desktop machine), it applies Ultimate Performance instead. If a battery is detected, High Performance is applied. Never apply Ultimate Performance on a battery-powered device as it disables all power saving features and dramatically reduces battery life. Plan names are matched in English; on other display languages the plan is reported as not found and should be set manually." `
    -Action {
    $IsBattery = $null -ne (Get-WmiObject Win32_Battery -ErrorAction SilentlyContinue)

    if ($IsBattery) {
        $HighPerf = powercfg /list 2>$null | Select-String "High performance"
        if ($HighPerf) {
            $PlanGUID = ($HighPerf -split '\s+')[3]
            powercfg /setactive $PlanGUID 2>$null
            Write-Host "  Battery detected. High Performance plan activated." -ForegroundColor Green
        } else {
            Write-Host "  High Performance plan not found. Set manually via Control Panel > Power Options." -ForegroundColor Yellow
            $script:Warnings += "High Performance power plan not found. Set manually via Control Panel > Power Options."
            $script:SectionStatus = "WARNING"
        }
    } else {
        $ExistingUltimate = powercfg /list 2>$null | Select-String "Ultimate Performance"
        if ($ExistingUltimate) {
            $PlanGUID = ($ExistingUltimate -split '\s+')[3]
            powercfg /setactive $PlanGUID 2>$null
            Write-Host "  No battery detected. Ultimate Performance plan activated." -ForegroundColor Green
        } else {
            $NewPlan = powercfg /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>$null
            if ($NewPlan) {
                $PlanGUID = ($NewPlan | Select-String -Pattern '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}').Matches[0].Value
                powercfg /setactive $PlanGUID 2>$null
                Write-Host "  No battery detected. Ultimate Performance plan created and activated." -ForegroundColor Green
            }
        }
    }
    "Power plan set." | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 6: TEMP FILE CLEANUP
# -----------------------------------------------------------------------------
Invoke-Section -Number 6 -Key "TempCleanup" -Title "Temp File Cleanup" `
    -Info "Windows maintains several temporary file locations that accumulate data over time: the system Temp folder in C:\Windows\Temp, each user account's AppData Temp folder, and the Prefetch folder in C:\Windows\Prefetch. On a child's machine these can fill up quickly due to game installations, video streaming, app downloads, and browser activity. The cleanup task registered later in this script runs this automatically each week, but running it now clears any current backlog." `
    -Benefits "Frees disk space immediately, which directly improves machine performance on machines with limited storage. Low disk space causes Windows to slow down as it struggles to write temp files and page file data. Removes potentially sensitive fragments of downloaded or cached content. The weekly scheduled task ensures the machine stays clean without requiring the parent to manually run this script regularly." `
    -Considerations "The cleanup uses -ErrorAction SilentlyContinue throughout, meaning files that are currently locked by a running application are silently skipped rather than causing an error. It is safe to run this section while the child is logged in and using the machine. The child's Temp folder path comes from the profile list in the registry (resolved by SID), so it is correct even when the profile folder name differs from the username. If the child has not signed in yet there is no profile and only the system and admin Temp folders are cleared." `
    -Action {
    $TempFolders = @("C:\Windows\Temp", "$AdminProfile\AppData\Local\Temp")
    if ($ChildProfile) { $TempFolders += "$ChildProfile\AppData\Local\Temp" }

    $TotalCleared = 0
    foreach ($folder in $TempFolders) {
        if (Test-Path $folder) {
            $files = Get-ChildItem $folder -Recurse -ErrorAction SilentlyContinue
            $TotalCleared += $files.Count
            $files | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
        }
    }

    $PrefetchFolder = "C:\Windows\Prefetch"
    If (Test-Path $PrefetchFolder) {
        Get-ChildItem $PrefetchFolder -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }

    Write-Host "  Done. Approximately $TotalCleared temporary files cleared." -ForegroundColor Green
    "Temp cleanup: $TotalCleared files cleared." | Out-File $LogPath -Append
}


# -----------------------------------------------------------------------------
# SECTION 7: DISK HEALTH CHECK
# -----------------------------------------------------------------------------
Invoke-Section -Number 7 -Key "DiskCheck" -Title "Disk Health Check" `
    -Info "Reports current free space on the C: drive and flags if it falls below a defined threshold. A machine with very little free space slows down noticeably because Windows cannot write temporary files, update caches, or expand the page file (virtual memory). Children frequently fill drives with game downloads, video recordings, screenshots, and app installations without realising the impact on performance." `
    -Benefits "Provides an early warning before disk space becomes a performance problem. The flag threshold of 10GB is a practical minimum for a Windows 11 machine running current software. Catching disk space issues early allows the parent to investigate what is consuming space (usually game downloads or videos) and address it before the machine becomes frustratingly slow for the child." `
    -Considerations "10GB is a conservative minimum threshold. On machines with a small SSD (128GB or less), consider raising the alert threshold in the script to 15GB or 20GB to give more warning before the machine degrades. The check uses Get-PSDrive which reads the current logical volume state and is accurate. It does not scan for what is consuming the space, only how much is remaining." `
    -Action {
    $Disk = Get-PSDrive -Name C -ErrorAction SilentlyContinue
    if ($Disk) {
        $FreeGB  = [math]::Round($Disk.Free / 1GB, 1)
        $UsedGB  = [math]::Round($Disk.Used / 1GB, 1)
        $TotalGB = [math]::Round(($Disk.Free + $Disk.Used) / 1GB, 1)
        Write-Host "  C: ${UsedGB}GB used of ${TotalGB}GB. ${FreeGB}GB free." -ForegroundColor Gray

        if ($FreeGB -lt 10) {
            $script:Warnings += "Low disk space: Only ${FreeGB}GB free on C:. Investigate large files and clear space."
            Write-Host "  WARNING: Low disk space. ${FreeGB}GB remaining." -ForegroundColor Red
            $script:SectionStatus = "WARNING"
        } else {
            Write-Host "  OK: Disk space is healthy." -ForegroundColor Green
            $script:SectionStatus = "OK"
        }
        "Disk: ${UsedGB}GB used of ${TotalGB}GB. ${FreeGB}GB free." | Out-File $LogPath -Append
    } else {
        Write-Host "  Could not read drive C:." -ForegroundColor Yellow
        $script:SectionStatus = "WARNING"
    }
}


# -----------------------------------------------------------------------------
# SECTION 8: STARTUP ITEMS CHECK
# -----------------------------------------------------------------------------
Invoke-Section -Number 8 -Key "StartupCheck" -Title "Startup Items Review" `
    -Info "Lists all non-Microsoft startup items registered on the machine. Startup items are programs configured to launch automatically when Windows starts or when a user logs in. Children can inadvertently install software that adds startup entries, including free games with bundled adware, browser toolbars, or media players with background services. This section is informational only and does not remove anything automatically." `
    -Benefits "Provides visibility into what is launching automatically on the child's machine without the parent's awareness. Catching unexpected startup entries early prevents performance degradation from too many background processes and identifies potentially unwanted software before it becomes a larger problem. Regular review is a good habit on any machine used by a child." `
    -Considerations "This section lists startup entries that do not match Microsoft or Windows in their command path. Some legitimate entries from third-party software (cloud backup, antivirus, family safety apps) will appear in this list. Review each entry and research any unfamiliar ones before deciding whether to remove them. Removal should be done via Task Manager > Startup tab or by uninstalling the parent application rather than deleting the registry key directly." `
    -Action {
    $StartupItems = Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue |
        Where-Object { $_.Command -notlike "*Microsoft*" -and $_.Command -notlike "*Windows*" } |
        Select-Object Name, Command, Location, User

    if ($StartupItems) {
        Write-Host "  Non-Microsoft startup items found:" -ForegroundColor Yellow
        foreach ($item in $StartupItems) {
            Write-Host "  - $($item.Name): $($item.Command)" -ForegroundColor Gray
        }
        Write-Host "  Review these items. Nothing removed automatically." -ForegroundColor Gray
        $script:SectionStatus = "REVIEW"
    } else {
        Write-Host "  OK: No unexpected startup items." -ForegroundColor Green
        $script:SectionStatus = "OK"
    }
    "Startup check complete." | Out-File $LogPath -Append
}


} finally {
    # Always restore Windows Update to its original state regardless of how the script exits
    Restore-WindowsUpdateService
    Write-Host "`n  Windows Update service restored to pre-run state." -ForegroundColor Gray
    Write-Progress-Log "Windows Update service restored."
}


# =============================================================================
# PHASE 2: VERIFY STATE
#
# INFO:
#   After applying maintenance settings, the script independently verifies the
#   current state of each key control. Verification results are collected and
#   displayed clearly. Unlike the adult hardening script, the verification
#   here checks that Family Safety dependencies are INTACT rather than disabled.
#
# BENEFITS:
#   Immediately confirms whether each setting applied correctly. Flags any
#   drift where Family Safety services have been accidentally disabled.
#   Gives the parent confidence the machine is in the expected state.
#
# CONSIDERATIONS APPLYING:
#   Verification checks the state at the moment it runs. Some changes require
#   a reboot to take full effect (power plan, some registry changes). If a
#   verification fails, investigate before returning the machine to the child.
# =============================================================================
Write-Host "`n--- PHASE 2: VERIFYING STATE ---" -ForegroundColor Cyan

$VerifyFailed = @()

# Check telemetry is Basic (1) not Off (0)
$Telemetry = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" -Name "AllowTelemetry" -ErrorAction SilentlyContinue).AllowTelemetry
if ($Telemetry -eq 0) { $VerifyFailed += "FAIL: AllowTelemetry is 0 (Off). Family Safety reporting may be broken. Set to 1." }
elseif ($Telemetry -eq 1) { Write-Host "  OK: Telemetry set to Basic (1) - Family Safety compatible." -ForegroundColor Green }
else { Write-Host "  NOTE: AllowTelemetry not yet set via policy. May be controlled by Windows default." -ForegroundColor Gray }

# Check CDPSvc is NOT disabled (Family Safety depends on it)
$CDPSvcStart = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\CDPSvc" -Name "Start" -ErrorAction SilentlyContinue).Start
if ($CDPSvcStart -eq 4) { $VerifyFailed += "FAIL: CDPSvc is Disabled. Microsoft Family Safety reporting will not work. Re-enable via Services." }
else { Write-Host "  OK: CDPSvc is active (required for Family Safety)." -ForegroundColor Green }

# Check DiagTrack is NOT disabled (Family Safety relies on it)
$DiagTrack = Get-Service -Name "DiagTrack" -ErrorAction SilentlyContinue
if ($DiagTrack -and $DiagTrack.StartType -eq "Disabled") { $VerifyFailed += "FAIL: DiagTrack is Disabled. Family Safety activity reporting may not function correctly." }
else { Write-Host "  OK: DiagTrack is active (required for Family Safety reporting)." -ForegroundColor Green }

# Check location tracking is disabled
$LocationDisabled = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors" -Name "DisableLocation" -ErrorAction SilentlyContinue).DisableLocation
if ($LocationDisabled -ne 1) { $VerifyFailed += "FAIL: Location tracking not disabled. Check Section 3 applied correctly." }
else { Write-Host "  OK: Location tracking disabled." -ForegroundColor Green }

# Check child account is still a standard user (by SID, re-read in case membership changed)
$AdminSidsNow = Get-AdministratorSids
if ($null -eq $AdminSidsNow) { $VerifyFailed += "REVIEW: Could not enumerate the Administrators group. Confirm $ChildUser is a standard user in Settings > Accounts." }
elseif ($AdminSidsNow -contains $ChildSID) { $VerifyFailed += "FAIL: $ChildUser still has Administrator rights. Remove immediately." }
else { Write-Host "  OK: $ChildUser is a standard user." -ForegroundColor Green }

# Check disk space
$DiskCheck = Get-PSDrive -Name C -ErrorAction SilentlyContinue
if ($DiskCheck) {
    $FreeGBCheck = [math]::Round($DiskCheck.Free / 1GB, 1)
    if ($FreeGBCheck -lt 10) { $VerifyFailed += "FAIL: Only ${FreeGBCheck}GB free on C:. Performance will be affected." }
    else { Write-Host "  OK: Disk space healthy (${FreeGBCheck}GB free)." -ForegroundColor Green }
}

if ($VerifyFailed.Count -gt 0) {
    Write-Host "`n  VERIFICATION FAILURES:" -ForegroundColor Red
    foreach ($f in $VerifyFailed) { Write-Host "  $f" -ForegroundColor Red }
} else {
    Write-Host "`n  All verification checks passed." -ForegroundColor Green
}

Write-Progress-Log "Phase 2 verification complete. Failures: $($VerifyFailed.Count)"


# =============================================================================
# PHASE 3: REGISTER SCHEDULED TASKS
#
# INFO:
#   Two weekly scheduled tasks are registered. The winget upgrade task runs
#   every Sunday at 08:00 keeping all installed applications current. The
#   temp cleanup task runs every Sunday at 09:00, one hour later so the two
#   tasks do not overlap. StartWhenAvailable means a missed run (machine off
#   at scheduled time) fires automatically when next possible.
#
#   The winget task runs as the parent admin account with an interactive
#   logon type, not as SYSTEM: winget is a per-user app execution alias that
#   is not on SYSTEM's path, so a SYSTEM task fails silently every week. It
#   therefore fires only while the parent account is signed in, and catches
#   up at the next sign-in. The cleanup task runs as SYSTEM because it needs
#   no per-user tooling and must reach every profile.
#
# BENEFITS:
#   Keeps the machine current and clean automatically without requiring the
#   parent to remember to run maintenance. Logs are written locally so the
#   parent can review what was updated or cleaned each week.
#
# CONSIDERATIONS APPLYING:
#   Task names are prefixed with "Child" to distinguish from tasks on the
#   parent's machine. If the script is run on multiple children's machines,
#   the same task names are used on each, which is fine since each machine
#   manages its own task scheduler independently. Logs are stored locally
#   since the admin account may not have OneDrive configured on this machine.
#   To exclude an application from unattended upgrades, pin it with
#   "winget pin add --id <PackageId>".
# =============================================================================
Write-Host "`n--- PHASE 3: REGISTERING SCHEDULED TASKS ---" -ForegroundColor Cyan

# Winget upgrade task (runs as the parent admin account, see INFO above)
$WingetTaskName = "ChildWeeklyWingetUpgrade"
$WingetLogPath  = "$ScriptBase\winget-upgrade-log.txt"

$WingetAction    = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"winget upgrade --all --accept-source-agreements --accept-package-agreements 2>&1 | Out-File '$WingetLogPath' -Append`""
$WingetTrigger   = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At "08:00"
$WingetPrincipal = New-ScheduledTaskPrincipal -UserId $CurrentUserId -LogonType Interactive -RunLevel Highest
$WingetSettings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 60) -MultipleInstances IgnoreNew -StartWhenAvailable

$ExistingWinget = Get-ScheduledTask -TaskName $WingetTaskName -ErrorAction SilentlyContinue
if ($ExistingWinget) { Unregister-ScheduledTask -TaskName $WingetTaskName -Confirm:$false }
Register-ScheduledTask -TaskName $WingetTaskName -Description "Weekly winget upgrade on child machine. Sunday 08:00 while the parent account is signed in. Catches up at next sign-in if missed." -Trigger $WingetTrigger -Action $WingetAction -Principal $WingetPrincipal -Settings $WingetSettings -Force | Out-Null

if (Get-ScheduledTask -TaskName $WingetTaskName -ErrorAction SilentlyContinue) {
    Write-Host "  ChildWeeklyWingetUpgrade registered. Runs Sunday 08:00 as $CurrentUserId." -ForegroundColor Green
    Record-Section "TaskWinget" "REGISTERED"
} else {
    $Warnings += "ChildWeeklyWingetUpgrade task registration failed."
    Write-Host "  WARNING: Winget task registration failed." -ForegroundColor Red
    Record-Section "TaskWinget" "WARNING"
}

# Temp cleanup task (runs as SYSTEM)
$CleanupTaskName = "ChildWeeklyTempCleanup"
$CleanupLogPath  = "$ScriptBase\cleanup-log.txt"

$CleanupFolders = @("C:\Windows\Temp", "$AdminProfile\AppData\Local\Temp", "C:\Windows\Prefetch")
if ($ChildProfile) { $CleanupFolders += "$ChildProfile\AppData\Local\Temp" }
$CleanupFolderList = ($CleanupFolders | ForEach-Object { "'$_'" }) -join ','

$CleanupScript   = "& { `$f=@($CleanupFolderList); `$c=0; foreach(`$p in `$f){if(Test-Path `$p){`$i=Get-ChildItem `$p -Recurse -EA SilentlyContinue;`$c+=`$i.Count;`$i|Remove-Item -Force -Recurse -EA SilentlyContinue}}; `"Cleanup `$(Get-Date -f 'yyyy-MM-dd HH:mm'): `$c files cleared`" | Out-File '$CleanupLogPath' -Append }"

$CleanupAction    = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"$CleanupScript`""
$CleanupTrigger   = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At "09:00"
$CleanupPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$CleanupSettings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew -StartWhenAvailable

$ExistingCleanup = Get-ScheduledTask -TaskName $CleanupTaskName -ErrorAction SilentlyContinue
if ($ExistingCleanup) { Unregister-ScheduledTask -TaskName $CleanupTaskName -Confirm:$false }
Register-ScheduledTask -TaskName $CleanupTaskName -Description "Weekly temp cleanup on child machine. Sunday 09:00. Catches up on next startup if off." -Trigger $CleanupTrigger -Action $CleanupAction -Principal $CleanupPrincipal -Settings $CleanupSettings -Force | Out-Null

if (Get-ScheduledTask -TaskName $CleanupTaskName -ErrorAction SilentlyContinue) {
    Write-Host "  ChildWeeklyTempCleanup registered. Runs Sunday 09:00." -ForegroundColor Green
    Record-Section "TaskCleanup" "REGISTERED"
} else {
    $Warnings += "ChildWeeklyTempCleanup task registration failed."
    Write-Host "  WARNING: Cleanup task registration failed." -ForegroundColor Red
    Record-Section "TaskCleanup" "WARNING"
}

Write-Progress-Log "Phase 3 scheduled tasks registered."


# =============================================================================
# PHASE 4: WINDOWS UPDATE AND APPLICATION UPDATES
#
# INFO:
#   Runs winget upgrade immediately to patch all third-party applications now,
#   and checks for Windows OS patches via PSWindowsUpdate. A child machine is
#   particularly important to keep patched because the child may visit a wider
#   range of websites and install more varied software than an adult, increasing
#   exposure to vulnerabilities in outdated software. Patching at the time of
#   running maintenance closes any gap since the last automatic update cycle.
#
# BENEFITS:
#   Ensures the machine is fully patched at the OS and application level
#   immediately after maintenance rather than waiting for the next automatic
#   update cycle. PSWindowsUpdate handles OS and driver patches that winget
#   does not cover. Winget handles third-party applications. Together they
#   provide comprehensive patch coverage in a single run.
#
# CONSIDERATIONS APPLYING:
#   PSWindowsUpdate requires internet access and the PowerShell Gallery for
#   initial module installation. If the machine is behind a restrictive proxy
#   or has no internet, this phase will fail gracefully with a warning rather
#   than stopping the script. Some Windows updates require a reboot. The script
#   flags any pending reboots in the warnings section but does not force one.
#   Always reboot the machine after maintenance if updates were installed.
# =============================================================================
Write-Host "`n--- PHASE 4: WINDOWS UPDATE AND APPLICATION UPDATES ---" -ForegroundColor Cyan

# Install PSWindowsUpdate if not present
if (!(Get-Module -ListAvailable -Name PSWindowsUpdate)) {
    Write-Host "  Installing PSWindowsUpdate module..." -ForegroundColor Yellow
    try {
        Install-Module -Name PSWindowsUpdate -Force -Scope CurrentUser -ErrorAction Stop
        Write-Host "  PSWindowsUpdate installed." -ForegroundColor Green
    } catch {
        Write-Host "  PSWindowsUpdate installation failed. Skipping OS update check." -ForegroundColor Red
        $Warnings += "PSWindowsUpdate could not be installed. Run Windows Update manually via Settings."
    }
}

if (Get-Module -ListAvailable -Name PSWindowsUpdate) {
    Import-Module PSWindowsUpdate -ErrorAction SilentlyContinue
    Write-Host "  Checking for Windows updates..." -ForegroundColor Yellow
    try {
        $Updates = Get-WindowsUpdate -MicrosoftUpdate -AcceptAll -ErrorAction Stop
        if ($Updates.Count -eq 0) {
            Write-Host "  No Windows updates pending. Machine is fully patched." -ForegroundColor Green
        } else {
            Write-Host "  $($Updates.Count) update(s) found. Installing..." -ForegroundColor Yellow
            Install-WindowsUpdate -MicrosoftUpdate -AcceptAll -IgnoreReboot -ErrorAction SilentlyContinue |
                ForEach-Object { Write-Host "  Installed: $($_.Title)" -ForegroundColor Green }
            $RebootRequired = (Get-WURebootStatus -Silent)
            if ($RebootRequired) {
                $Warnings += "Windows updates installed. Reboot required to complete installation."
                Write-Host "  Reboot required after updates. Do not skip this." -ForegroundColor Yellow
            }
        }
    } catch {
        Write-Host "  Windows Update check failed: $_" -ForegroundColor Red
        $Warnings += "Windows Update check failed. Run Windows Update manually via Settings."
    }
} else {
    Write-Host "  PSWindowsUpdate not available. Skipping OS update check." -ForegroundColor Yellow
}

# Run winget upgrade now
Write-Host "`n  Running winget upgrade for all installed applications..." -ForegroundColor Yellow
try {
    winget upgrade --all --accept-source-agreements --accept-package-agreements 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  Winget upgrade complete." -ForegroundColor Green
        Record-Section "Updates" "APPLIED"
    } else {
        Write-Host "  Winget upgrade exited with code $LASTEXITCODE. Run manually: winget upgrade --all" -ForegroundColor Red
        $Warnings += "Winget upgrade exited with code $LASTEXITCODE. Run manually after script completes."
        Record-Section "Updates" "WARNING"
    }
} catch {
    Write-Host "  Winget upgrade failed. Run manually: winget upgrade --all" -ForegroundColor Red
    $Warnings += "Winget upgrade failed. Run manually after script completes."
    Record-Section "Updates" "WARNING"
}

Write-Progress-Log "Phase 4 update check complete."


# =============================================================================
# FINAL SUMMARY
# =============================================================================
Write-Host "`n--- FINAL SUMMARY ---" -ForegroundColor Cyan
Write-Host ("=" * 65) -ForegroundColor DarkGray
Write-Host ("{0,-35} {1,-15} {2}" -f "SECTION", "STATUS", "NOTE") -ForegroundColor White
Write-Host ("-" * 65) -ForegroundColor DarkGray

foreach ($result in $SectionResults) {
    $colour = switch ($result.Status) {
        "APPLIED"     { "Green" }
        "OK"          { "Green" }
        "REGISTERED"  { "Green" }
        "SKIPPED"     { "DarkGray" }
        "WARNING"     { "Yellow" }
        "FAILED"      { "Red" }
        "REVIEW"      { "Gray" }
        default       { "Gray" }
    }
    $note = switch ($result.Status) {
        "APPLIED"     { "Change applied successfully" }
        "OK"          { "Check passed" }
        "REGISTERED"  { "Scheduled task registered" }
        "SKIPPED"     { "Operator chose to skip" }
        "WARNING"     { "Needs attention - see warnings" }
        "FAILED"      { "Error during section - see warnings" }
        "REVIEW"      { "Review output above" }
        default       { "" }
    }
    Write-Host ("{0,-35} {1,-15} {2}" -f $result.Section, $result.Status, $note) -ForegroundColor $colour
}

Write-Host ("-" * 65) -ForegroundColor DarkGray

Write-Host "`nVERIFICATION:" -ForegroundColor White
if ($VerifyFailed.Count -eq 0) {
    Write-Host "  All checks passed." -ForegroundColor Green
} else {
    foreach ($f in $VerifyFailed) { Write-Host "  $f" -ForegroundColor Red }
}

if ($Warnings.Count -gt 0) {
    Write-Host "`nWARNINGS:" -ForegroundColor Yellow
    foreach ($w in $Warnings) { Write-Host "  $w" -ForegroundColor Yellow }
}

Write-Host "`nMachine:       $MachineName" -ForegroundColor Green
Write-Host "Admin:         $AdminUser" -ForegroundColor Green
Write-Host "Child account: $ChildUser" -ForegroundColor Green
Write-Host "Mode:          $ModeUsed" -ForegroundColor Green
Write-Host "Log:           $LogPath" -ForegroundColor Green
Write-Host ("=" * 65) -ForegroundColor DarkGray

Write-Progress-Log "=== Maintenance run completed. Verify failures: $($VerifyFailed.Count) ==="

Write-Host "`nReminder: Check family.microsoft.com to review $ChildUser's weekly activity report." -ForegroundColor Cyan
Write-Host "Weekly tasks registered: ChildWeeklyWingetUpgrade (Sun 08:00, as $CurrentUserId) and ChildWeeklyTempCleanup (Sun 09:00, SYSTEM)." -ForegroundColor Gray
