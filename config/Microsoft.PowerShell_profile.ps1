# Real profile stored locally in the setup repository; OneDrive holds a link.
# $PSScriptRoot can be the OneDrive link directory, not the repository directory.
$profileFile = $PSCommandPath
$visited = @()
while ($true) {
    if ($visited -contains $profileFile) { throw "Profile symbolic-link cycle: $profileFile" }
    $visited += $profileFile
    $profileItem = Get-Item -LiteralPath $profileFile -Force -ErrorAction Stop
    if ($profileItem.LinkType -ne 'SymbolicLink') { break }
    $destination = [string]@($profileItem.Target)[0]
    if (-not [IO.Path]::IsPathRooted($destination)) { $destination = Join-Path (Split-Path -Parent $profileFile) $destination }
    $profileFile = [IO.Path]::GetFullPath($destination)
}
$toolkitConfig = Split-Path -Parent $profileFile
$DevSetupToolkit = Split-Path -Parent $toolkitConfig
$DevSetupRoot = if ($env:DEVSETUP_DATA_ROOT) { $env:DEVSETUP_DATA_ROOT } else { 'C:\Dev\setup-data' }
$configDirectory = Join-Path $DevSetupRoot 'config'
$LocalModulePath = 'C:\Dev\PowerShell\Modules'
$separator = [IO.Path]::PathSeparator
$remaining = @($env:PSModulePath -split [regex]::Escape([string]$separator) |
    Where-Object { $_ -and $_ -ine $LocalModulePath })
# Keep old machine-local modules discoverable during migration; never delete them.
$legacyModules = Join-Path $HOME '.powershell\Modules'
if ((Test-Path -LiteralPath $legacyModules) -and $remaining -notcontains $legacyModules) { $remaining += $legacyModules }
$env:PSModulePath = (@($LocalModulePath) + $remaining) -join $separator
Import-Module (Join-Path $DevSetupToolkit 'DevSetup.psm1') -DisableNameChecking -ErrorAction Stop
$env:POWERSHELL_LOCAL_HOME = 'C:\Dev\PowerShell'
$env:POWERSHELL_LOCAL_PROFILE = $profileFile
# Set function defaults for this session without persisting machine-specific paths.
foreach ($command in @('Initialize-DevData','Initialize-AppList','Test-DevSetup','Save-ManualInstalls','Save-CargoTools','Save-DevSetup','Save-ConfigFiles','Set-ConfigLinks','Migrate-PowerShellSetup','Install-DevSetup','Save-WslSettings','Restore-WslSettings','Save-OhMyPoshSettings','Restore-OhMyPoshSettings','Save-WinMLSettings','Test-WinMLSettings')) {
    $PSDefaultParameterValues["${command}:Root"] = $DevSetupRoot
}
foreach ($name in @('Terminal-Icons','Microsoft.WinGet.CommandNotFound')) {
    if (Get-Module -ListAvailable $name) {
        try { Import-Module $name -ErrorAction Stop }
        catch { Write-Warning "Optional profile module $name failed: $($_.Exception.Message)" }
    }
}
if (Get-Command Set-PSReadLineOption -ErrorAction SilentlyContinue) {
    try {
        $options = @{ EditMode = 'Windows' }
        $parameters = (Get-Command Set-PSReadLineOption).Parameters
        if ($parameters.ContainsKey('PredictionSource')) { $options.PredictionSource = 'History' }
        if ($parameters.ContainsKey('PredictionViewStyle')) { $options.PredictionViewStyle = 'ListView' }
        Set-PSReadLineOption @options
    } catch { Write-Warning "PSReadLine options failed: $($_.Exception.Message)" }
}
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) {
    $theme = $null
    $metadataPath = Join-Path $configDirectory 'oh-my-posh.json'
    if (Test-Path -LiteralPath $metadataPath -PathType Leaf) {
        try {
            $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
            if ($metadata.SchemaVersion -ne 1) { throw 'Unsupported Oh My Posh settings schema.' }
            if ($metadata.ThemeFile) {
                if ($metadata.ThemeFile -notmatch '^oh-my-posh-theme\.(json|yaml|yml|toml)$') { throw 'Invalid Oh My Posh theme filename.' }
                $theme = Join-Path $configDirectory $metadata.ThemeFile
                if (-not (Test-Path -LiteralPath $theme -PathType Leaf)) { throw "Saved theme not found: $theme" }
            } elseif ($metadata.NamedTheme) { $theme = [string]$metadata.NamedTheme }
            else { throw 'Oh My Posh snapshot does not select a theme.' }
        } catch { Write-Warning "Oh My Posh settings could not be loaded: $($_.Exception.Message)"; $theme = $null }
    } else {
        $theme = 'C:\Dev\PowerShell\Themes\jandedobbeleer.omp.json'
        if (-not (Test-Path -LiteralPath $theme)) { $theme = Join-Path $HOME '.powershell\Themes\jandedobbeleer.omp.json' }
        if (-not (Test-Path -LiteralPath $theme)) { $theme = 'jandedobbeleer' }
    }
    if ($theme) {
        try {
            $shell = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
            $initialization = oh-my-posh init $shell --config $theme
            if ($LASTEXITCODE -ne 0) { throw "oh-my-posh exited with $LASTEXITCODE" }
            $initialization | Invoke-Expression
        } catch { Write-Warning "Oh My Posh initialization failed: $($_.Exception.Message)" }
    }
}
$custom = Join-Path $configDirectory 'profile.custom.ps1'
if (Test-Path -LiteralPath $custom) { . $custom }
$machineCustom = 'C:\Dev\PowerShell\Profile\profile.custom.ps1'
if (Test-Path -LiteralPath $machineCustom) { . $machineCustom }
