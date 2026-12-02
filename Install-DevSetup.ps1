#Requires -Version 5.1
<#
.SYNOPSIS
Restores the separate dev setup data, without forced elevation.
.EXAMPLE
.\Install-DevSetup.ps1 -WhatIf
.EXAMPLE
.\Install-DevSetup.ps1 -SkipApps -SkipRust -SkipRuby
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Root = $(if ($env:DEVSETUP_DATA_ROOT) { $env:DEVSETUP_DATA_ROOT } else { 'C:\Dev\setup-data' }),
    [switch]$SkipApps, [switch]$SkipRust, [switch]$SkipRuby,
    [switch]$SkipSettings, [switch]$SkipLinks, [switch]$UpdateApps, [switch]$SkipModules,
    [switch]$SkipWsl, [switch]$SkipPosh, [switch]$DryRun,
    [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost
)
$ErrorActionPreference = 'Stop'
if ($DryRun) { $WhatIfPreference = $true }
Import-Module (Join-Path $PSScriptRoot 'DevSetup.psm1') -DisableNameChecking -ErrorAction Stop
$PSBoundParameters['Root'] = $Root
$summary = Install-DevSetup @PSBoundParameters
$summary | Format-List Installed,Skipped,Failed,ActionsNeeded,ManualItems,Preview,Log
if ($summary.Failed) { exit 1 }
if ($summary.ActionsNeeded -and -not $summary.Preview) { exit 2 }
