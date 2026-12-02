#Requires -Version 5.1
<#
.SYNOPSIS
Guided CLI for first-time setup, save, check, update and legacy migration.
.EXAMPLE
.\Start-DevSetup.ps1
.EXAMPLE
.\Start-DevSetup.ps1 -Action Check -Root C:\Dev\setup-data
.EXAMPLE
.\Start-DevSetup.ps1 -Action Migrate -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Root = $(if ($env:DEVSETUP_DATA_ROOT) { $env:DEVSETUP_DATA_ROOT } else { 'C:\Dev\setup-data' }),
    [ValidateSet('Menu','Initialize','Save','Check','Restore','Update','Migrate','Modules','CaptureConfig','CaptureWSL','CapturePosh','CaptureWinML','Help')]
    [string]$Action = 'Menu',
    [string]$LegacyRoot = (Join-Path $HOME '.powershell'),
    [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost,
    [string[]]$Distribution, [string]$ThemePath, [switch]$DryRun
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($DryRun) { $WhatIfPreference = $true }
Import-Module (Join-Path $PSScriptRoot 'DevSetup.psm1') -DisableNameChecking -ErrorAction Stop

function Show-DevSetupHelp {
    <#
    .SYNOPSIS
    Explains each menu action and the safe order of operations.
    .EXAMPLE
    Show-DevSetupHelp
    #>
    Write-Host @'
FIRST USE ON YOUR CURRENT MACHINE
  Choose 1 to initialize C:\Dev\setup-data outside Git, then review apps.txt.
  Capture Terminal/Git/SSH configuration explicitly, then review for secrets.
  Save captures .wslconfig and each installed distro's /etc/wsl.conf (starts them).
  To select distributions: -Action CaptureWSL -Distribution Ubuntu-24.04.
  To capture a custom prompt: -Action CapturePosh -ThemePath C:\path\theme.omp.json.
  Old multi-device setup? Preview migration, then migrate; custom code is preserved.
  Keep the toolkit in Git, and securely back up the data folder separately.

FRESH MACHINE
  Install App Installer/winget and Git. Clone code and restore the data backup.
  Preview restore, then restore in an elevated shell for C++ tools/HKLM/symlinks.
  No automatic elevation or execution-policy changes. Admin-only steps show guidance.

CHECK AND UPDATE
  Check is read-only; drift does not change apps.txt.
  Update upgrades ONLY curated apps (not every installed app) and ensures other tools.
  Rust crates and Ruby gems are not automatically upgraded; restore ensures presence.
  Shared modules: standard CurrentUser Documents path (may be OneDrive).
  Local modules: C:\Dev\PowerShell\Modules. Keep binaries out of the setup Git repo.
  Review the data folder's config\shared-modules.json before restoring.
  Save-DevModule -Name Terminal-Icons -Scope Shared
  Save-DevModule -Name Terminal-Icons -Scope Local

PREVIEW AND BACKUPS
  -DryRun or -WhatIf creates no files/logs, changes no settings, downloads nothing.
  Preview never starts a WSL distribution. Applying WSL restore starts it as root.
  Replaced files receive timestamped backups; old modules and config JSON stay put.
  Restore does not overwrite an unreviewed existing profile. Migrate it first.
  A symlink into C:\Dev is not a backup of its destination.
  Git never backs up machine data; store a separate protected copy.
  WinML inventory records model IDs only; reapply app preferences manually.

DIRECT COMMANDS (Root is a data folder outside any Git repository)
  .\Start-DevSetup.ps1 -Action Initialize -DryRun
  .\Start-DevSetup.ps1 -Action Check
  .\Install-DevSetup.ps1 -DryRun
  .\Install-DevSetup.ps1 -SkipApps -SkipRust -SkipRuby
  Import-Module .\DevSetup.psm1 -DisableNameChecking
  Get-Help Migrate-PowerShellSetup -Full
  Save-DevSetup -Root C:\Dev\setup-data -DryRun
Exit codes: 0 success/preview, 1 failure, 2 elevation/manual system action required.
'@
}

function Invoke-MenuAction {
    <#
    .SYNOPSIS
    Dispatches one action using the selected root and preview mode.
    .EXAMPLE
    Invoke-MenuAction Check
    #>
    param([string]$Selection)
    switch ($Selection) {
        'Initialize' { Initialize-DevData -Root $Root -WhatIf:$WhatIfPreference }
        'Save' { Save-DevSetup -Root $Root -WhatIf:$WhatIfPreference }
        'Check' { Test-DevSetup -Root $Root -Missing -Health | Format-Table Status,Name,Id -Wrap -AutoSize }
        'Restore' {
            $summary = Install-DevSetup -Root $Root -ProfilePath $ProfilePath -WhatIf:$WhatIfPreference
            $summary | Format-List Installed,Skipped,Failed,ActionsNeeded,ManualItems,Preview,Log
            if ($summary.Failed) { throw 'Restore has failures; review the summary and log.' }
        }
        'Update' {
            $summary = Install-DevSetup -Root $Root -ProfilePath $ProfilePath -UpdateApps -WhatIf:$WhatIfPreference
            $summary | Format-List Installed,Skipped,Failed,ActionsNeeded,ManualItems,Preview,Log
            if ($summary.Failed) { throw 'Update has failures; review the summary and log.' }
        }
        'Migrate' { Migrate-PowerShellSetup -Root $Root -LegacyRoot $LegacyRoot -ProfilePath $ProfilePath -WhatIf:$WhatIfPreference }
        'Modules' { Show-LocalModuleHelp; Get-OneDrivePSModules | Format-List }
        'CaptureConfig' { Save-ConfigFiles -Root $Root -ProfilePath $ProfilePath -WhatIf:$WhatIfPreference }
        'CaptureWSL' { Save-WslSettings -Root $Root -Distribution $Distribution -WhatIf:$WhatIfPreference }
        'CapturePosh' { Save-OhMyPoshSettings -Root $Root -ThemePath $ThemePath -WhatIf:$WhatIfPreference }
        'CaptureWinML' { Save-WinMLSettings -Root $Root -WhatIf:$WhatIfPreference }
        'Help' { Show-DevSetupHelp }
    }
}

if ($Action -ne 'Menu') {
    Invoke-MenuAction $Action
    return
}
$choices = @{
    '1' = 'Initialize'; '2' = 'CaptureConfig'; '3' = 'Save'; '4' = 'Check'
    '5' = 'Restore'; '6' = 'Update'; '7' = 'Migrate'; '8' = 'Modules'; '9' = 'Help'
    'A' = 'CaptureWSL'; 'B' = 'CapturePosh'; 'C' = 'CaptureWinML'
}
while ($true) {
    Write-Host "`nDev setup data | $Root | Preview: $WhatIfPreference" -ForegroundColor Cyan
    Write-Host @'
  1  Initialize separate data folder (never replaces existing files)
  2  Capture mapped configs (review for secrets)
  3  Save inventories, WSL, Oh My Posh and WinML metadata; display drift
  4  Check drift, missing apps, links and tool health (read-only)
  5  Restore / ensure missing tools, settings and links
  6  Update curated apps, ensure setup
  7  Migrate old powershell-multidevice-setup profiles
  8  Inspect OneDrive modules and show local installation help
  9  Help / first-time and migration instructions
  A  Capture WSL config (all installed distributions; may start them)
  B  Capture the known/default Oh My Posh theme
  C  Capture WinML package and Copilot model metadata (not binaries)
  P  Toggle preview mode
  Q  Quit
'@
    $choice = (Read-Host 'Choose an action').Trim().ToUpperInvariant()
    if ($choice -eq 'Q') { break }
    if ($choice -eq 'P') { $WhatIfPreference = -not $WhatIfPreference; continue }
    if (-not $choices.ContainsKey($choice)) { Write-Warning 'Choose 1-9, A-C, P or Q.'; continue }
    $selection = $choices[$choice]
    if (-not $WhatIfPreference -and $selection -in @('Initialize','CaptureConfig','CaptureWSL','CapturePosh','CaptureWinML','Save','Restore','Update','Migrate')) {
        if ((Read-Host "Run $selection with changes? Type YES to continue").Trim() -cne 'YES') { continue }
    }
    try { Invoke-MenuAction $selection }
    catch { Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red }
}
