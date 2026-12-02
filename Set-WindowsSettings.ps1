#Requires -Version 5.1
<#
.SYNOPSIS
Applies only the listed Windows 11 settings; never imports whole registry hives.
.EXAMPLE
.\Set-WindowsSettings.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param([switch]$NoRestartExplorer, [switch]$DryRun)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($DryRun) { $WhatIfPreference = $true }
Import-Module (Join-Path $PSScriptRoot 'DevSetup.psm1') -DisableNameChecking -ErrorAction Stop
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try {
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    $admin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} finally { $identity.Dispose() }
$advanced = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$settings = @(
    @{ Path=$advanced; Name='HideFileExt'; Value=0; Type='DWord'; Scope='User'; Explorer=$true }
    @{ Path=$advanced; Name='Hidden'; Value=1; Type='DWord'; Scope='User'; Explorer=$true }
    @{ Path=$advanced; Name='LaunchTo'; Value=1; Type='DWord'; Scope='User'; Explorer=$true }
    @{ Path=$advanced; Name='TaskbarAl'; Value=0; Type='DWord'; Scope='User'; Explorer=$true }
    @{ Path=$personalize; Name='AppsUseLightTheme'; Value=0; Type='DWord'; Scope='User'; Explorer=$false }
    @{ Path=$personalize; Name='SystemUsesLightTheme'; Value=0; Type='DWord'; Scope='User'; Explorer=$false }
    @{ Path='HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'; Name='LongPathsEnabled'; Value=1; Type='DWord'; Scope='Machine'; Explorer=$false }
    @{ Path='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'; Name='AllowDevelopmentWithoutDevLicense'; Value=1; Type='DWord'; Scope='Machine'; Explorer=$false }
)
$restart = $false
foreach ($setting in $settings) {
    $current = Get-ItemProperty -LiteralPath $setting.Path -Name $setting.Name -ErrorAction SilentlyContinue
    $value = if ($current) { $current.PSObject.Properties[$setting.Name].Value } else { $null }
    if ($null -ne $value -and $value -eq $setting.Value) {
        Write-Host "[SKIP] $($setting.Name) already $value" -ForegroundColor DarkGray
        [pscustomobject]@{Item=$setting.Name;Status='SKIP';Detail='Setting already matches'}
        continue
    }
    if ($setting.Scope -eq 'Machine' -and -not $admin) {
        Write-Warning "Elevation required: $($setting.Name). Run .\Set-WindowsSettings.ps1 in an elevated PowerShell."
        if (-not $WhatIfPreference) {
            [pscustomobject]@{Item=$setting.Name;Status='ACTION';Detail='Elevation required'}
            continue
        }
    }
    if ($PSCmdlet.ShouldProcess("$($setting.Path)\$($setting.Name)", "Set $($setting.Type) to $($setting.Value)")) {
        if (-not (Test-Path -LiteralPath $setting.Path)) { New-Item -Path $setting.Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $setting.Path -Name $setting.Name -Value $setting.Value -PropertyType $setting.Type -Force | Out-Null
        Write-Host "[OK] $($setting.Name) = $($setting.Value)" -ForegroundColor Green
        [pscustomobject]@{Item=$setting.Name;Status='OK';Detail='Setting applied'}
        if ($setting.Explorer) { $restart = $true }
    }
}
if ($restart -and -not $NoRestartExplorer -and $PSCmdlet.ShouldProcess('Explorer processes in this session', 'Restart Explorer for changed Explorer/taskbar settings')) {
    $session = (Get-Process -Id $PID).SessionId
    foreach ($process in @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -EQ $session)) {
        Stop-Process -Id $process.Id -ErrorAction Stop
    }
    Start-Process explorer.exe
}
