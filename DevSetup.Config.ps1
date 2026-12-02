#Requires -Version 5.1

function ConvertTo-NativeArgument {
    <#
    .SYNOPSIS
    Quotes one Windows native process argument.
    .EXAMPLE
    ConvertTo-NativeArgument 'Ubuntu 24.04'
    #>
    param([AllowEmptyString()][string]$Argument)
    if ($Argument -and $Argument -notmatch '[\s"]') { return $Argument }
    $escaped = [regex]::Replace($Argument, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    '"' + $escaped + '"'
}

function Invoke-WslProcess {
    <#
    .SYNOPSIS
    Invokes wsl.exe with separately quoted arguments and captures output.
    .EXAMPLE
    Invoke-WslProcess -Arguments @('--list','--quiet') -Unicode
    #>
    param([string[]]$Arguments, [switch]$Unicode)
    $executable = Get-Command wsl.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $process = New-Object Diagnostics.Process
    try {
        $process.StartInfo = New-Object Diagnostics.ProcessStartInfo
        $process.StartInfo.FileName = $executable.Source
        $process.StartInfo.Arguments = (@($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        $process.StartInfo.StandardOutputEncoding = if ($Unicode) { [Text.Encoding]::Unicode } else { [Text.Encoding]::UTF8 }
        $process.StartInfo.StandardErrorEncoding = if ($Unicode) { [Text.Encoding]::Unicode } else { [Text.Encoding]::UTF8 }
        if (-not $process.Start()) { throw 'Could not start wsl.exe.' }
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $outTask.GetAwaiter().GetResult(); Error = $errTask.GetAwaiter().GetResult() }
    } finally { $process.Dispose() }
}

function Get-WslDistributions {
    <#
    .SYNOPSIS
    Lists installed WSL distributions without starting them.
    .EXAMPLE
    Get-WslDistributions
    #>
    $result = Invoke-WslProcess -Arguments @('--list','--quiet') -Unicode
    if ($result.ExitCode -ne 0) { throw "Cannot enumerate WSL distributions: $($result.Error.Trim())" }
    @($result.Output.TrimStart([char]0xfeff) -split "`r?`n" | ForEach-Object { $_.Replace([string][char]0,'').Trim() } | Where-Object { $_ })
}

function Save-WslSettings {
    <#
    .SYNOPSIS
    Saves Windows .wslconfig and /etc/wsl.conf from selected installed distributions.
    .DESCRIPTION
    This may start the selected distributions as root, solely to read their config.
    No distributions or files are deleted. Review snapshots for private information.
    .EXAMPLE
    Save-WslSettings -Distribution Ubuntu-24.04 -DryRun
    .EXAMPLE
    Save-WslSettings -Root C:\Dev\setup-data
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [string[]]$Distribution, [string]$UserProfile = $env:USERPROFILE, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $snapshotPath = Join-Path $Root 'config\wsl-settings.json'
    if (-not $PSCmdlet.ShouldProcess($snapshotPath, 'Read .wslconfig and selected distributions (may start WSL), then save snapshot')) { return }
    $globalPath = Join-Path $UserProfile '.wslconfig'
    $globalContent = if (Test-Path -LiteralPath $globalPath -PathType Leaf) { [IO.File]::ReadAllText($globalPath) } else { $null }
    $hasWsl = [bool](Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue)
    if (-not $hasWsl -and $Distribution) { throw 'wsl.exe is unavailable; selected distribution settings were not saved.' }
    if (-not $hasWsl) { Write-DevStatus ACTION 'wsl.exe is unavailable; preserving previous distribution snapshots.' }
    $installed = @(if ($hasWsl) { Get-WslDistributions })
    $selected = if ($Distribution) { @($Distribution | Select-Object -Unique) } else { $installed }
    foreach ($name in $selected) {
        if ($installed -notcontains $name) { throw "WSL distribution '$name' is not installed; snapshot was not updated." }
    }
    $entries = @()
    foreach ($name in $selected) {
        Write-DevStatus INFO "Reading $name /etc/wsl.conf (starts distribution if stopped)."
        $result = Invoke-WslProcess -Arguments @('--distribution',$name,'--user','root','--exec','sh','-c','if [ -f /etc/wsl.conf ]; then cat /etc/wsl.conf; else exit 20; fi')
        if ($result.ExitCode -notin @(0,20)) { throw "Reading $name /etc/wsl.conf failed: $($result.Error.Trim()); snapshot was not updated." }
        $entries += [pscustomobject]@{ Name=$name; Present=($result.ExitCode -eq 0); Content=$(if ($result.ExitCode -eq 0) { $result.Output } else { $null }) }
    }
    # Keep snapshots for distributions not selected or no longer installed.
    if (Test-Path -LiteralPath $snapshotPath -PathType Leaf) {
        $previous = Get-Content -LiteralPath $snapshotPath -Raw | ConvertFrom-Json
        if ($previous.SchemaVersion -ne 1) { throw 'Unsupported WSL snapshot schema; snapshot was not updated.' }
        foreach ($entry in $previous.Distributions) { if ($selected -notcontains $entry.Name) { $entries += $entry } }
    }
    $snapshot = [ordered]@{ SchemaVersion=1; WindowsConfigPresent=($null -ne $globalContent); WindowsConfig=$globalContent; Distributions=@($entries) }
    Set-DevText -Path $snapshotPath -Text (($snapshot | ConvertTo-Json -Depth 6) + "`r`n")
    Write-DevStatus ACTION 'Review the WSL snapshot for private paths, usernames, commands and secrets; protect your data backup.'
}

function Restore-WslSettings {
    <#
    .SYNOPSIS
    Restores saved WSL configuration without installing, deleting or restarting distributions.
    .EXAMPLE
    Restore-WslSettings -Distribution Ubuntu-24.04 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [string[]]$Distribution, [string]$UserProfile = $env:USERPROFILE, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $path = Join-Path $Root 'config\wsl-settings.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-DevStatus SKIP 'No WSL settings snapshot.'; return }
    $snapshot = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($snapshot.SchemaVersion -ne 1) { throw 'Unsupported WSL settings snapshot schema.' }
    if ($snapshot.WindowsConfigPresent) {
        $globalPath = Join-Path $UserProfile '.wslconfig'
        if ((Test-Path -LiteralPath $globalPath -PathType Leaf) -and [IO.File]::ReadAllText($globalPath) -ceq $snapshot.WindowsConfig) {
            [pscustomobject]@{Item='.wslconfig';Status='SKIP';Detail='Already matches'}
        } elseif ($PSCmdlet.ShouldProcess($globalPath, 'Back up and restore Windows WSL configuration')) {
            Set-DevText -Path $globalPath -Text $snapshot.WindowsConfig
            [pscustomobject]@{Item='.wslconfig';Status='OK';Detail='Restored; WSL restart required'}
        }
    }
    $entries = @($snapshot.Distributions | Where-Object { $_.Present -and (-not $Distribution -or $Distribution -contains $_.Name) })
    if (-not $entries.Count) { return }
    if ($WhatIfPreference) {
        foreach ($entry in $entries) { $null = $PSCmdlet.ShouldProcess("$($entry.Name):/etc/wsl.conf", 'Start distribution as root, back up and restore if changed') }
        return
    }
    if (-not (Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        foreach ($entry in $entries) { [pscustomobject]@{Item=$entry.Name;Status='ACTION';Detail='Install WSL and this distribution, then retry'} }
        return
    }
    $installed = @(Get-WslDistributions)
    $linuxScript = @'
set -eu
target=/etc/wsl.conf
if [ -L "$target" ]; then echo "Refusing to overwrite symbolic link $target" >&2; exit 21; fi
tmp=$(mktemp /etc/.wslconf-devsetup.XXXXXX)
trap 'rm -f "$tmp"' EXIT
printf '%s' "$1" | base64 -d > "$tmp"
if [ -f "$target" ] && cmp -s "$tmp" "$target"; then echo SKIP; exit 0; fi
if [ -e "$target" ] && [ ! -f "$target" ]; then echo "Target is not a regular file" >&2; exit 22; fi
if [ -f "$target" ]; then
    backup=$(mktemp /etc/wsl.conf.bak-XXXXXXXXXX)
    cp -p "$target" "$backup"
    chmod --reference="$target" "$tmp"
else
    chmod 644 "$tmp"
fi
mv -f "$tmp" "$target"
echo OK
'@
    foreach ($entry in $entries) {
        if ($installed -notcontains $entry.Name) {
            [pscustomobject]@{Item=$entry.Name;Status='ACTION';Detail='Distribution not installed; install it and retry'}
            continue
        }
        if ($PSCmdlet.ShouldProcess("$($entry.Name):/etc/wsl.conf", 'Start distribution as root, back up and restore if changed')) {
            try {
                $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$entry.Content))
                if ($payload.Length -gt 16000) { throw 'WSL configuration exceeds the supported command-line size; restore it manually.' }
                $result = Invoke-WslProcess -Arguments @('--distribution',$entry.Name,'--user','root','--exec','sh','-c',$linuxScript,'sh',$payload)
                if ($result.ExitCode -ne 0) { throw "WSL restore failed: $($result.Error.Trim())" }
                $status = $result.Output.Trim()
                if ($status -notin @('OK','SKIP')) { throw "Unexpected WSL restore response: $status" }
                [pscustomobject]@{Item="$($entry.Name):/etc/wsl.conf";Status=$status;Detail='Restart WSL manually after changes'}
            } catch { [pscustomobject]@{Item=$entry.Name;Status='FAIL';Detail=$_.Exception.Message} }
        }
    }
}

function Save-OhMyPoshSettings {
    <#
    .SYNOPSIS
    Captures the selected Oh My Posh theme, or records the old named fallback.
    .EXAMPLE
    Save-OhMyPoshSettings -ThemePath C:\Dev\PowerShell\Themes\custom.omp.json -DryRun
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [string]$ThemePath, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $metadataPath = Join-Path $Root 'config\oh-my-posh.json'
    if (-not $ThemePath) {
        $candidates = @('C:\Dev\PowerShell\Themes\jandedobbeleer.omp.json', (Join-Path $HOME '.powershell\Themes\jandedobbeleer.omp.json'))
        $ThemePath = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }
    if ($ThemePath) {
        if (-not (Test-Path -LiteralPath $ThemePath -PathType Leaf)) { throw "Oh My Posh theme not found: $ThemePath" }
        $extension = [IO.Path]::GetExtension($ThemePath).ToLowerInvariant()
        if ($extension -notin @('.json','.yaml','.yml','.toml')) { throw 'Theme must be JSON, YAML or TOML.' }
        $file = "oh-my-posh-theme$extension"
        $content = [IO.File]::ReadAllText($ThemePath)
        if ($PSCmdlet.ShouldProcess($ThemePath, "Capture theme as config\$file")) {
            Set-DevText -Path (Join-Path $Root "config\$file") -Text $content
            Set-DevText -Path $metadataPath -Text ((@{SchemaVersion=1;ThemeFile=$file;NamedTheme=''} | ConvertTo-Json) + "`r`n")
        }
    } elseif (Test-Path -LiteralPath $metadataPath) {
        Write-DevStatus SKIP 'Existing Oh My Posh snapshot preserved. Supply -ThemePath to replace it.'
    } elseif ($PSCmdlet.ShouldProcess($metadataPath, 'Record the legacy jandedobbeleer named-theme fallback')) {
        Set-DevText -Path $metadataPath -Text ((@{SchemaVersion=1;ThemeFile='';NamedTheme='jandedobbeleer'} | ConvertTo-Json) + "`r`n")
        Write-DevStatus ACTION 'No known local theme file found; legacy named theme recorded. For another theme, rerun with -ThemePath.'
    }
    Write-DevStatus ACTION 'Review the theme for private information and secrets; protect your data backup.'
}

function Restore-OhMyPoshSettings {
    <#
    .SYNOPSIS
    Validates the captured theme for use by the installed profile.
    .EXAMPLE
    Restore-OhMyPoshSettings -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $metadataPath = Join-Path $Root 'config\oh-my-posh.json'
    if (-not (Test-Path -LiteralPath $metadataPath)) { Write-DevStatus SKIP 'No Oh My Posh snapshot.'; return }
    $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
    if ($metadata.SchemaVersion -ne 1) { throw 'Unsupported Oh My Posh snapshot schema.' }
    if ($metadata.ThemeFile) {
        if ($metadata.ThemeFile -notmatch '^oh-my-posh-theme\.(json|yaml|yml|toml)$') { throw 'Invalid Oh My Posh theme filename.' }
        $theme = Join-Path $Root "config\$($metadata.ThemeFile)"
        if (-not (Test-Path -LiteralPath $theme -PathType Leaf)) { throw "Saved Oh My Posh theme missing: $theme" }
    } elseif (-not $metadata.NamedTheme) { throw 'Oh My Posh snapshot has no theme.' }
    if (-not (Get-Command oh-my-posh -ErrorAction SilentlyContinue)) {
        [pscustomobject]@{Item='Oh My Posh';Status='ACTION';Detail='Install Oh My Posh and enable the repository profile'}
    } else {
        [pscustomobject]@{Item='Oh My Posh';Status='SKIP';Detail='Saved theme is ready for the repository profile'}
    }
}

function Save-WinMLSettings {
        <#
        .SYNOPSIS
        Inventories locally cached Copilot model names/versions and WinML package identities.
        .DESCRIPTION
        Does not read Copilot accounts, databases, tokens, model files or private settings.
        Record non-secret preferences separately in winml-preferences.txt.
        .EXAMPLE
        Save-WinMLSettings -DryRun
        #>
        [CmdletBinding(SupportsShouldProcess)]
        param([string]$Root = $script:DefaultRoot, [string]$ModelRoot = (Join-Path $HOME '.copilot\azureml-models'), [switch]$DryRun)
        if ($DryRun) { $WhatIfPreference = $true }
        Assert-DevDataRoot $Root
        $snapshotPath = Join-Path $Root 'config\winml-models.json'
        if (-not $PSCmdlet.ShouldProcess($snapshotPath, 'Inventory local model names, versions and WinML packages; do not copy binaries')) { return }
        $models = @()
        if (Test-Path -LiteralPath $ModelRoot -PathType Container) {
            foreach ($registry in @(Get-ChildItem -LiteralPath $ModelRoot -Directory)) {
                foreach ($model in @(Get-ChildItem -LiteralPath $registry.FullName -Directory)) {
                    foreach ($version in @(Get-ChildItem -LiteralPath $model.FullName -Directory)) {
                        $models += [pscustomobject]@{ Registry=$registry.Name; Name=$model.Name; Version=$version.Name }
                    }
                }
            }
        } elseif (Test-Path -LiteralPath $snapshotPath) {
            throw "Model cache not found: $ModelRoot. Existing inventory retained."
        } else { Write-DevStatus ACTION "No Copilot model cache found at $ModelRoot; inventory will be empty." }
        $packages = @()
        if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
            $packages = @(Get-AppxPackage -ErrorAction Stop | Where-Object Name -Match 'WinML' |
                Select-Object Name,Version,PackageFamilyName)
        } else { Write-DevStatus ACTION 'Get-AppxPackage unavailable; WinML package inventory is empty.' }
        $snapshot = [ordered]@{SchemaVersion=1;Models=$models;WinMLPackages=$packages}
        Set-DevText -Path $snapshotPath -Text (($snapshot | ConvertTo-Json -Depth 6) + "`r`n")
        $notes = Join-Path $Root 'winml-preferences.txt'
        if (-not (Test-Path -LiteralPath $notes)) {
            Set-DevText -Path $notes -Text "# Record only non-secret Copilot app and WinML preferences here.`r`n# Reapply them manually in the app after installing it.`r`n"
        }
        Write-DevStatus ACTION "Record non-secret app/WinML preferences in $notes; automatic Copilot settings extraction is not supported."
    }

function Test-WinMLSettings {
        <#
        .SYNOPSIS
        Reports saved Copilot model inventory and manual restoration instructions.
        .EXAMPLE
        Test-WinMLSettings
        #>
        [CmdletBinding()]
        param([string]$Root = $script:DefaultRoot)
        Assert-DevDataRoot $Root
        $path = Join-Path $Root 'config\winml-models.json'
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-DevStatus SKIP 'No WinML model inventory.'; return }
        $snapshot = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($snapshot.SchemaVersion -ne 1) { throw 'Unsupported WinML model inventory schema.' }
        foreach ($model in $snapshot.Models) {
            [pscustomobject]@{Item="$($model.Registry)/$($model.Name)/$($model.Version)";Status='ACTION';Detail='Reinstall/download using the Copilot app'}
        }
        foreach ($package in $snapshot.WinMLPackages) {
            [pscustomobject]@{Item=$package.Name;Status='ACTION';Detail="Review WinML provider version $($package.Version) in Windows"}
        }
        [pscustomobject]@{Item='Copilot/WinML preferences';Status='ACTION';Detail="Review $Root\winml-preferences.txt and reapply in the app; model binaries and account data are not backed up"}
    }
