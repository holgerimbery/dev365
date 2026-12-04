function Get-DevSetupGuiCommand {
    <#
    .SYNOPSIS
    Builds the PowerShell command text that the GUI runs in a child process.
    .EXAMPLE
    Get-DevSetupGuiCommand -ScriptRoot C:\Dev\github\dev365 -Action Check -Root C:\Dev\setup-data
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptRoot,
        [Parameter(Mandatory)][ValidateSet('Initialize','Save','Check','Restore','Update','Migrate','Modules','CaptureConfig','CaptureWSL','CapturePosh','CaptureWinML','Help')][string]$Action,
        [string]$Root, [string]$LegacyRoot, [string[]]$Distribution, [string]$ThemePath,
        [switch]$DryRun,
        [ValidateSet('SkipApps','SkipRust','SkipRuby','SkipSettings','SkipLinks','SkipModules','SkipWsl','SkipPosh')][string[]]$Skip = @()
    )
    function Quote([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }
    $restore = $Action -in 'Restore', 'Update'
    $script = Join-Path $ScriptRoot $(if ($restore) { 'Install-DevSetup.ps1' } else { 'Start-DevSetup.ps1' })
    $parts = @('&', (Quote $script))
    if (-not $restore) { $parts += @('-Action', $Action) }
    if ($Root) { $parts += @('-Root', (Quote $Root)) }
    if ($Action -eq 'Update') { $parts += '-UpdateApps' }
    if ($Action -eq 'Migrate' -and $LegacyRoot) { $parts += @('-LegacyRoot', (Quote $LegacyRoot)) }
    $names = @($Distribution | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
    if ($Action -eq 'CaptureWSL' -and $names.Count) { $parts += @('-Distribution', (($names | ForEach-Object { Quote $_ }) -join ',')) }
    if ($Action -eq 'CapturePosh' -and $ThemePath) { $parts += @('-ThemePath', (Quote $ThemePath)) }
    if ($restore) { foreach ($name in $Skip) { $parts += "-$name" } }
    if ($DryRun -and $Action -notin 'Check', 'Modules', 'Help') { $parts += '-DryRun' }
    ($parts -join ' ') + '; exit $LASTEXITCODE'
}

function Test-DevSetupGuiActionModifies {
    <#
    .SYNOPSIS
    Returns true when an action can change the machine or data folder.
    .EXAMPLE
    Test-DevSetupGuiActionModifies Restore
    #>
    param([Parameter(Mandatory)][string]$Action)
    $Action -notin 'Check', 'Modules', 'Help'
}

Export-ModuleMember -Function Get-DevSetupGuiCommand, Test-DevSetupGuiActionModifies
