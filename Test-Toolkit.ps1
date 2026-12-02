#Requires -Version 5.1
<#
.SYNOPSIS
Runs offline Pester tests without installing tools or changing machine settings.
.EXAMPLE
.\Test-Toolkit.ps1
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$pester = Get-Module -ListAvailable Pester | Where-Object Version -GE ([version]'5.0') | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) { throw 'Pester 5 is missing. Save-LocalPSModule -Name Pester -RequiredVersion 5.7.1, add its path to PSModulePath, and retry. Pester 3 is incompatible with current PowerShell.' }
Import-Module $pester.Path -ErrorAction Stop
$configuration = New-PesterConfiguration
$configuration.Run.Path = Join-Path $PSScriptRoot 'tests'
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
$result = Invoke-Pester -Configuration $configuration
if ($result.FailedCount -gt 0) { exit 1 }
