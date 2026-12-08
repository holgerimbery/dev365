#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:DefaultRoot = if ($env:DEVSETUP_DATA_ROOT) { $env:DEVSETUP_DATA_ROOT } else { 'C:\Dev\setup-data' }
$script:ToolkitRoot = $PSScriptRoot
$script:ProfileSource = Join-Path $PSScriptRoot 'config\Microsoft.PowerShell_profile.ps1'
$script:ModuleFile = $PSCommandPath
. (Join-Path $PSScriptRoot 'DevSetup.Config.ps1')

function Assert-DevDataRoot {
    <#
    .SYNOPSIS
    Refuses data directories inside the toolkit or any Git working tree.
    .EXAMPLE
    Assert-DevDataRoot C:\Dev\setup-data
    #>
    param([Parameter(Mandatory)][string]$Root)
    $fullPath = [IO.Path]::GetFullPath($Root)
    if ($fullPath.TrimEnd('\') -ieq [IO.Path]::GetPathRoot($fullPath).TrimEnd('\')) { throw "Data folder cannot be a filesystem root: $fullPath" }
    $resolved = $fullPath.TrimEnd('\')
    $toolkit = [IO.Path]::GetFullPath($script:ToolkitRoot).TrimEnd('\')
    if ($resolved -ieq $toolkit -or $resolved.StartsWith("$toolkit\", [StringComparison]::OrdinalIgnoreCase)) { throw "Data folder must be outside the toolkit: $resolved" }
    $config = Get-Item -LiteralPath (Join-Path $resolved 'config') -Force -ErrorAction SilentlyContinue
    if ($config -and ($config.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Data config directory must not be a symbolic link or junction: $($config.FullName)" }
    if ($config -and (Test-Path -LiteralPath (Join-Path $config.FullName '.git'))) { throw "Data config directory must not be a Git repository: $($config.FullName)" }
    $ancestor = $resolved
    while (-not (Test-Path -LiteralPath $ancestor -PathType Container)) {
        $parent = Split-Path -Parent $ancestor
        if (-not $parent -or $parent -eq $ancestor) { throw "Cannot find existing parent for data folder: $resolved" }
        $ancestor = $parent
    }
    while ($ancestor) {
        $item = Get-Item -LiteralPath $ancestor -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Data folder cannot use a symbolic link or junction in its path: $ancestor" }
        if (Test-Path -LiteralPath (Join-Path $ancestor '.git')) { throw "Data folder is inside a Git working tree: $resolved. Choose a separate folder." }
        $parent = Split-Path -Parent $ancestor
        if (-not $parent -or $parent -eq $ancestor) { break }
        $ancestor = $parent
    }
}

function Initialize-DevData {
    <#
    .SYNOPSIS
    Initializes separate, non-Git data files from generic templates without overwriting.
    .EXAMPLE
    Initialize-DevData -Root C:\Dev\setup-data -DryRun
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    foreach ($name in @('apps.txt','skip-patterns.txt','manual-notes.md','config\links.json','config\shared-modules.json')) {
        $source = Join-Path $script:ToolkitRoot $name
        $destination = Join-Path $Root $name
        if (Test-Path -LiteralPath $destination) { Write-DevStatus SKIP "Data file exists: $destination"; continue }
        Set-DevText $destination ([IO.File]::ReadAllText($source))
    }
    Write-DevStatus ACTION "Back up $Root separately; Git does not contain your captured data."
}

function Get-ListEntries {
    <#
    .SYNOPSIS
    Reads a comment-aware, unique list.
    .EXAMPLE
    Get-ListEntries .\apps.txt
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "List not found: $Path" }
    @(Get-Content -LiteralPath $Path | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') } | Sort-Object -Unique)
}

function Test-SkipPattern {
    <#
    .SYNOPSIS
    Matches dependency IDs using case-insensitive wildcards.
    .EXAMPLE
    Test-SkipPattern Microsoft.VCRedist.2015.x64 @('Microsoft.VCRedist.*')
    #>
    param([string]$Id, [string[]]$Patterns = @())
    foreach ($pattern in $Patterns) { if ($Id -like $pattern) { return $true } }
    return $false
}

function ConvertFrom-CargoList {
    <#
    .SYNOPSIS
    Extracts crate names, not executable names, from cargo install --list.
    .EXAMPLE
    ConvertFrom-CargoList @('ripgrep v14.1.0:', '    rg')
    #>
    param([AllowEmptyCollection()][string[]]$Lines)
    @($Lines | Where-Object { $_ -match '^(\S+)\s+v[^:]+:\s*$' } |
        ForEach-Object { ($_ -split '\s+')[0] } | Sort-Object -Unique)
}

function Test-DevAdmin {
    <#
    .SYNOPSIS
    Checks elevation without requesting it.
    .EXAMPLE
    Test-DevAdmin
    #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally { $identity.Dispose() }
}

function Write-DevStatus {
    <#
    .SYNOPSIS
    Prints a colored status without polluting structured output.
    .EXAMPLE
    Write-DevStatus SKIP 'Already installed'
    #>
    param([ValidateSet('OK','SKIP','FAIL','ACTION','INFO')][string]$Status, [string]$Message)
    $color = @{ OK = 'Green'; SKIP = 'DarkGray'; FAIL = 'Red'; ACTION = 'Yellow'; INFO = 'Cyan' }
    Write-Host "[$Status] $Message" -ForegroundColor $color[$Status]
}

function Invoke-DevCommand {
    <#
    .SYNOPSIS
    Runs a native tool and rejects unsuccessful exit codes.
    .EXAMPLE
    Invoke-DevCommand git @('status', '--short')
    #>
    param([Parameter(Mandatory)][string]$File, [string[]]$Arguments = @(), [int[]]$SuccessCodes = @(0))
    $command = Get-Command $File -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $command.Source @Arguments 2>&1)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($SuccessCodes -notcontains $code) {
        throw "$File exited with ${code}: $($output -join [Environment]::NewLine)"
    }
    @($output | ForEach-Object { "$_" })
}

function Backup-DevFile {
    <#
    .SYNOPSIS
    Creates a collision-safe backup of an individual file or link.
    .EXAMPLE
    Backup-DevFile $PROFILE
    #>
    param([Parameter(Mandatory)][string]$Path, [switch]$Move)
    $backup = "$Path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')"
    $counter = 0
    while (Test-Path -LiteralPath $backup) { $counter++; $backup = "$Path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')-$counter" }
    if ($Move) { Move-Item -LiteralPath $Path -Destination $backup }
    else { Copy-Item -LiteralPath $Path -Destination $backup }
    Write-DevStatus INFO "Backup: $backup"
}

function Set-DevText {
    <#
    .SYNOPSIS
    Writes UTF-8 text only when changed, with a backup before replacement.
    .EXAMPLE
    Set-DevText .\apps.txt "Git.Git`r`n" -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyString()][string]$Text)
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to write through a link or directory: $Path"
        }
        if ([IO.File]::ReadAllText($Path) -ceq $Text) { Write-DevStatus SKIP $Path; return }
    }
    if ($PSCmdlet.ShouldProcess($Path, 'Write file (back up existing content)')) {
        $parent = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        if (Test-Path -LiteralPath $Path) { Backup-DevFile $Path }
        $temporary = Join-Path $parent ([IO.Path]::GetRandomFileName())
        try {
            [IO.File]::WriteAllText($temporary, $Text, (New-Object Text.UTF8Encoding($false)))
            Move-Item -LiteralPath $temporary -Destination $Path -Force
        } finally {
            if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
        }
        Write-DevStatus OK "Saved $Path"
    }
}

function Get-InstalledApps {
    <#
    .SYNOPSIS
    Uses the structured WinGet API; optionally bootstraps its module.
    .EXAMPLE
    Get-InstalledApps -Bootstrap
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([switch]$Bootstrap)
    if (-not (Get-Module -ListAvailable Microsoft.WinGet.Client)) {
        if (-not $Bootstrap) { throw 'Microsoft.WinGet.Client is missing. Run Save-ManualInstalls or install it with Install-Module Microsoft.WinGet.Client -Scope CurrentUser, then retry.' }
        if (-not $PSCmdlet.ShouldProcess('Microsoft.WinGet.Client', 'Install-Module -Scope CurrentUser -Repository PSGallery')) { return }
        Write-DevStatus ACTION 'The WinGet API module uses CurrentUser as specified; with redirected Documents this may be in OneDrive. Other modules use Save-LocalPSModule.'
        Install-Module Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force -ErrorAction Stop
    }
    Import-Module Microsoft.WinGet.Client -ErrorAction Stop
    try { return @(Get-WinGetPackage -ErrorAction Stop) }
    catch {
        if ($_.Exception.Message -notmatch 'connecting to the catalog') { throw }
        Write-DevStatus ACTION 'A WinGet source (often msstore) is unavailable; querying the winget source only. Manually installed apps will not be detected.'
        try { @(Get-WinGetPackage -Source winget -ErrorAction Stop) }
        catch { throw "WinGet catalog unavailable even for the winget source. Update App Installer from the Microsoft Store, then rerun. $($_.Exception.Message)" }
    }
}

function Initialize-AppList {
    <#
    .SYNOPSIS
    Seeds apps.txt from WinGet-source packages; review it to curate chosen apps.
    .EXAMPLE
    Initialize-AppList -Root C:\Dev\setup-data
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$Force, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $path = Join-Path $Root 'apps.txt'
    if ((Test-Path -LiteralPath $path) -and -not $Force) { Write-DevStatus SKIP 'apps.txt exists; use -Force only after reviewing its backup.'; return }
    if (-not $PSCmdlet.ShouldProcess($path, 'Seed installed apps and verify required dev tool IDs with winget search')) { return }
    $patterns = Get-ListEntries (Join-Path $Root 'skip-patterns.txt')
    $packages = @(Get-InstalledApps -Bootstrap)
    $ids = @($packages | Where-Object { "$($_.Source)" -ieq 'winget' -and -not (Test-SkipPattern $_.Id $patterns) } |
        Select-Object -ExpandProperty Id)
    foreach ($id in @('Rustlang.Rustup', 'RubyInstallerTeam.RubyWithDevKit.3.3', 'Microsoft.VisualStudio.2022.BuildTools')) {
        $search = @(Invoke-DevCommand winget @('search','--id',$id,'-e','--source','winget','--accept-source-agreements'))
        if (-not ($search -match [regex]::Escape($id))) { throw "Required WinGet package $id was not found. Check the ID before seeding apps.txt." }
        $ids += $id
    }
    Set-DevText $path ("# Review this seed: installed does not necessarily mean deliberately chosen.`r`n" + (($ids | Sort-Object -Unique) -join "`r`n") + "`r`n")
}

function Test-DevSetup {
    <#
    .SYNOPSIS
    Reports app drift, missing tools, config links and PowerShell health without writes.
    .EXAMPLE
    Test-DevSetup -Missing
    #>
    [CmdletBinding()]
    param([string]$Root = $script:DefaultRoot, [switch]$Missing, [switch]$Health)
    Assert-DevDataRoot $Root
    $apps = Get-ListEntries (Join-Path $Root 'apps.txt')
    $patterns = Get-ListEntries (Join-Path $Root 'skip-patterns.txt')
    $packages = @(Get-InstalledApps)
    $installedIds = @($packages | Select-Object -ExpandProperty Id)
    foreach ($package in $packages) {
        if ("$($package.Source)" -ieq 'winget' -and $apps -notcontains $package.Id -and -not (Test-SkipPattern $package.Id $patterns)) {
            [pscustomobject]@{ Status = 'DRIFT'; Name = $package.Name; Id = $package.Id }
        }
    }
    if ($Missing) {
        foreach ($id in $apps) {
            if (-not (Test-SkipPattern $id $patterns) -and $installedIds -notcontains $id) {
                [pscustomobject]@{ Status = 'MISSING'; Name = ''; Id = $id }
            }
        }
    }
    if ($Health) {
        foreach ($tool in @('winget','git','cargo','rustup','ruby','ridk','gem','bundle','jekyll')) {
            $found = [bool](Get-Command $tool -ErrorAction SilentlyContinue)
            [pscustomobject]@{ Status = $(if ($found) { 'OK' } else { 'MISSING' }); Name = 'Tool'; Id = $tool }
        }
        foreach ($link in @(Resolve-ConfigLinks -Root $Root)) {
            [pscustomobject]@{ Status = $(if (Test-CorrectLink $link.Target $link.Source) { 'OK' } else { 'MISSING' }); Name = 'Config link'; Id = $link.Target }
        }
        Get-OneDrivePSModules | ForEach-Object {
            [pscustomobject]@{ Status = 'REVIEW'; Name = "OneDrive module: $($_.Name)"; Id = $_.Folder }
        }
        $policy = Get-ExecutionPolicy
        Write-DevStatus INFO "Execution policy: $policy (not changed by this toolkit)."
    }
}

function Save-ManualInstalls {
    <#
    .SYNOPSIS
    Exports unmatched installed apps, excluding runtime and driver noise by default.
    .EXAMPLE
    Save-ManualInstalls -NoFilter
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$NoFilter, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $path = Join-Path $Root 'manual-installs.csv'
    if (-not $PSCmdlet.ShouldProcess($path, 'Inventory unmatched apps and regenerate CSV')) { return }
    $patterns = Get-ListEntries (Join-Path $Root 'skip-patterns.txt')
    $rows = @(Get-InstalledApps -Bootstrap | Where-Object {
        [string]::IsNullOrWhiteSpace("$($_.Source)") -and ($NoFilter -or (
            $_.Name -notmatch 'Visual C\+\+|Redistributable|\.NET|Runtime|Driver|Update for|WebView2' -and
            -not (Test-SkipPattern $_.Id $patterns)))
    } | Sort-Object Name | Select-Object Name,InstalledVersion)
    $text = if ($rows.Count) { (@($rows | ConvertTo-Csv -NoTypeInformation) -join "`r`n") + "`r`n" } else { '"Name","InstalledVersion"' + "`r`n" }
    Set-DevText $path $text
}

function Save-CargoTools {
    <#
    .SYNOPSIS
    Saves crate names and per-toolchain installed components in a JSON snapshot.
    .EXAMPLE
    Save-CargoTools
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
        Write-DevStatus ACTION 'cargo is missing; existing Rust snapshots are preserved.'
        return
    }
    $crates = @(ConvertFrom-CargoList (Invoke-DevCommand cargo @('install','--list')))
    if (-not (Get-Command rustup -ErrorAction SilentlyContinue)) { throw 'cargo exists but rustup is missing; install rustup before saving toolchains.' }
    $toolchains = @(Invoke-DevCommand rustup @('toolchain','list') | ForEach-Object {
        if ($_ -match '^(\S+)(?:\s+\(.*\))?$') {
            $name = $Matches[1]
            [pscustomobject]@{
                Name = $name
                Components = @(Invoke-DevCommand rustup @('component','list','--installed','--toolchain',$name))
            }
        }
    })
    Set-DevText (Join-Path $Root 'cargo-tools.txt') (($crates -join "`r`n") + $(if ($crates.Count) { "`r`n" } else { '' }))
    $snapshot = [ordered]@{ SchemaVersion = 1; Toolchains = $toolchains }
    Set-DevText (Join-Path $Root 'rust-toolchain.txt') (($snapshot | ConvertTo-Json -Depth 6) + "`r`n")
}

function Resolve-ConfigLinks {
    <#
    .SYNOPSIS
    Resolves portable config mappings and rejects escaping sources and unresolved variables.
    .EXAMPLE
    Resolve-ConfigLinks -Root C:\Dev\setup-data
    #>
    param([string]$Root = $script:DefaultRoot, [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost)
    $directory = [IO.Path]::GetFullPath((Join-Path $Root 'config')).TrimEnd('\')
    $entries = Get-Content -LiteralPath (Join-Path $directory 'links.json') -Raw | ConvertFrom-Json
    $targets = @()
    foreach ($entry in $entries) {
        if (-not $entry.Source -or -not $entry.Target) { throw 'Every links.json entry needs Source and Target.' }
        if ([IO.Path]::IsPathRooted($entry.Source)) { throw "Config Source must be relative: $($entry.Source)" }
        $source = [IO.Path]::GetFullPath((Join-Path $directory $entry.Source))
        if (-not $source.StartsWith("$directory\", [StringComparison]::OrdinalIgnoreCase)) { throw "Config Source escapes config directory: $($entry.Source)" }
        if ($entry.Source -ieq 'Microsoft.PowerShell_profile.ps1') { $source = [IO.Path]::GetFullPath($script:ProfileSource) }
        $target = [Environment]::ExpandEnvironmentVariables($entry.Target.Replace('%DEVSETUP_PROFILE%', $ProfilePath))
        if ($target -match '%[^%]+%' -or -not [IO.Path]::IsPathRooted($target)) { throw "Target must expand to an absolute path: $target" }
        $target = [IO.Path]::GetFullPath($target)
        if ($source -ieq $target -or $target.StartsWith("$directory\", [StringComparison]::OrdinalIgnoreCase)) { throw "Config target cannot be in the config source directory: $target" }
        if ($targets -contains $target) { throw "Duplicate config target: $target" }
        $targets += $target
        [pscustomobject]@{ Source = $source; Target = $target }
    }
}

function Test-CorrectLink {
    <#
    .SYNOPSIS
    Checks the resolved destination of a symbolic link.
    .EXAMPLE
    Test-CorrectLink $PROFILE C:\Dev\setup\config\Microsoft.PowerShell_profile.ps1
    #>
    param([string]$Target, [string]$Source)
    $item = Get-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
    if (-not $item -or $item.LinkType -ne 'SymbolicLink') { return $false }
    $destination = [string]@($item.Target)[0]
    if (-not [IO.Path]::IsPathRooted($destination)) { $destination = Join-Path (Split-Path -Parent $Target) $destination }
    [IO.Path]::GetFullPath($destination) -ieq [IO.Path]::GetFullPath($Source)
}

function Set-ConfigLinks {
    <#
    .SYNOPSIS
    Creates idempotent symbolic links with individual target backups.
    .EXAMPLE
    Set-ConfigLinks -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost, [switch]$OnlyProfile, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $Root = [IO.Path]::GetFullPath($Root)
    $links = @(Resolve-ConfigLinks -Root $Root -ProfilePath $ProfilePath)
    $mode = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Name AllowDevelopmentWithoutDevLicense -ErrorAction SilentlyContinue
    $canLink = (Test-DevAdmin) -or ($mode -and $mode.AllowDevelopmentWithoutDevLicense -eq 1)
    foreach ($link in $links) {
        if ($OnlyProfile -and $link.Source -ine $script:ProfileSource) { continue }
        if (Test-CorrectLink $link.Target $link.Source) {
            Write-DevStatus SKIP "Correct link: $($link.Target)"
            [pscustomobject]@{Item=$link.Target;Status='SKIP';Detail='Correct config link'}
            continue
        }
        if (-not (Test-Path -LiteralPath $link.Source -PathType Leaf)) {
            Write-DevStatus ACTION "Config source not saved yet: $($link.Source). Save it explicitly; no existing target was touched."
            [pscustomobject]@{Item=$link.Source;Status='ACTION';Detail='Config not captured'}
            continue
        }
        $existing = Get-Item -LiteralPath $link.Target -Force -ErrorAction SilentlyContinue
        if ($existing -and $existing.PSIsContainer) { throw "Config target is a directory; refusing replacement: $($link.Target)" }
        if (-not $WhatIfPreference -and -not $canLink) { throw 'Symbolic links require Developer Mode or elevation. Enable Developer Mode in Settings, or rerun Set-ConfigLinks from an elevated shell.' }
        if ($PSCmdlet.ShouldProcess($link.Target, "Back up existing target and link to $($link.Source)")) {
            $parent = Split-Path -Parent $link.Target
            if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            $backup = $null
            if ($existing) {
                $backup = "$($link.Target).bak-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')"
                if (Test-Path -LiteralPath $backup) { throw "Backup already exists: $backup" }
                Move-Item -LiteralPath $link.Target -Destination $backup -ErrorAction Stop
                Write-DevStatus INFO "Backup: $backup"
            }
            try { New-Item -ItemType SymbolicLink -Path $link.Target -Target $link.Source -ErrorAction Stop | Out-Null }
            catch {
                if ($backup -and -not (Get-Item -LiteralPath $link.Target -Force -ErrorAction SilentlyContinue)) {
                    try { Move-Item -LiteralPath $backup -Destination $link.Target -ErrorAction Stop }
                    catch { throw "Link creation failed; restoring backup also failed. Recover $backup manually: $($_.Exception.Message)" }
                }
                throw
            }
            Write-DevStatus OK "Linked $($link.Target)"
            [pscustomobject]@{Item=$link.Target;Status='OK';Detail='Config linked'}
        }
    }
}

function Save-ConfigFiles {
    <#
    .SYNOPSIS
    Explicitly captures mapped configs; review and protect the private data.
    .EXAMPLE
    Save-ConfigFiles -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $Root = [IO.Path]::GetFullPath($Root)
    foreach ($link in @(Resolve-ConfigLinks $Root $ProfilePath)) {
        if (Test-CorrectLink $link.Target $link.Source) { Write-DevStatus SKIP "Config already lives in the data folder: $($link.Source)"; continue }
        if ($link.Source -ieq $script:ProfileSource) {
            Write-DevStatus ACTION 'Use Migrate-PowerShellSetup for an existing profile; the canonical loader is not overwritten by config capture.'
            continue
        }
        if (-not (Test-Path -LiteralPath $link.Target -PathType Leaf)) { Write-DevStatus SKIP "No config to capture: $($link.Target)"; continue }
        Set-DevText $link.Source ([IO.File]::ReadAllText($link.Target))
    }
    Write-DevStatus ACTION 'Review config files for private data, credentials and Git credential-helper commands; protect your data backup.'
}

function Save-ModuleToPath {
    <#
    .SYNOPSIS
    Saves reviewed gallery modules and dependencies locally, never into OneDrive.
    .EXAMPLE
    Save-LocalPSModule Terminal-Icons -RequiredVersion 0.11.0 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory,Position=0)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string[]]$Name,
        [string]$RequiredVersion, [switch]$Prerelease, [switch]$AcceptLicense,
        [string]$Destination = 'C:\Dev\PowerShell\Modules', [switch]$AllowOneDrive
    )
    if ($RequiredVersion -and $Name.Count -ne 1) { throw 'RequiredVersion requires exactly one module name.' }
    if (-not $AllowOneDrive -and $Destination -match '(?i)OneDrive') { throw 'Machine-specific module destination must not be in OneDrive.' }
    foreach ($moduleName in $Name) {
        if ($moduleName -in @('Microsoft.WinGet.CommandNotFound','oh-my-posh')) { throw "$moduleName is vendor-delivered. Use PowerToys or winget, not a blind gallery reinstall." }
        $available = @(Get-Module -ListAvailable $moduleName | Where-Object {
            $_.ModuleBase.StartsWith(([IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase) -and
            (-not $RequiredVersion -or "$($_.Version)" -eq $RequiredVersion)
        })
        if ($available.Count -and -not $Prerelease) {
            Write-DevStatus SKIP "Module already available in ${Destination}: $moduleName"
            [pscustomobject]@{Item=$moduleName;Status='SKIP';Detail="Module in $Destination"}
            continue
        }
        if ($PSCmdlet.ShouldProcess($moduleName, "Save trusted PSGallery module to $Destination")) {
            New-Item -ItemType Directory -Path $Destination -Force | Out-Null
            $parameters = @{ Name = $moduleName; Path = $Destination; Repository = 'PSGallery'; ErrorAction = 'Stop' }
            if (Get-Command Save-PSResource -ErrorAction SilentlyContinue) {
                if ($RequiredVersion) { $parameters.Version = $RequiredVersion }
                if ($Prerelease) { $parameters.Prerelease = $true }
                if ($AcceptLicense) { $parameters.AcceptLicense = $true }
                Save-PSResource @parameters | Out-Host
            } elseif (Get-Command Save-Module -ErrorAction SilentlyContinue) {
                if ($RequiredVersion) { $parameters.RequiredVersion = $RequiredVersion }
                if ($Prerelease) { $parameters.AllowPrerelease = $true }
                if ($AcceptLicense) { $parameters.AcceptLicense = $true }
                Save-Module @parameters | Out-Host
            } else { throw 'No Save-PSResource or Save-Module. Repair PowerShell package tooling and retry.' }
            Write-DevStatus OK "Saved $moduleName locally"
            [pscustomobject]@{Item=$moduleName;Status='OK';Detail="Module saved in $Destination"}
        }
    }
}

function Save-LocalPSModule {
    <#
    .SYNOPSIS
    Saves a machine-specific module outside OneDrive; compatible with the old helper.
    .EXAMPLE
    Save-LocalPSModule Terminal-Icons -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory,Position=0)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string[]]$Name,
        [string]$RequiredVersion, [switch]$Prerelease, [switch]$AcceptLicense,
        [string]$Destination = 'C:\Dev\PowerShell\Modules', [switch]$DryRun
    )
    if ($DryRun) { $WhatIfPreference = $true }
    $null = $PSBoundParameters.Remove('DryRun')
    Save-ModuleToPath @PSBoundParameters
}

function Get-OneDrivePSModules {
    <#
    .SYNOPSIS
    Inventories active and disabled OneDrive modules without importing module code.
    .EXAMPLE
    Get-OneDrivePSModules -DisabledModulesPath C:\Users\me\OneDrive\Documents\PowerShell\Modules.Disabled
    #>
    [CmdletBinding()]
    param([string]$DisabledModulesPath, [switch]$Online)
    $paths = @($env:PSModulePath -split [regex]::Escape([string][IO.Path]::PathSeparator) | Where-Object { $_ -match '(?i)OneDrive' })
    $profileDirectory = Split-Path -Parent $PROFILE.CurrentUserCurrentHost
    if ($profileDirectory -match '(?i)OneDrive') { $paths += Join-Path $profileDirectory 'Modules' }
    if ($DisabledModulesPath) { $paths += $DisabledModulesPath }
    else { $paths += Join-Path $profileDirectory 'Modules.Disabled' }
    foreach ($path in @($paths | Sort-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { Write-Verbose "Module folder absent: $path"; continue }
        foreach ($folder in @(Get-ChildItem -LiteralPath $path -Directory | Sort-Object Name)) {
            $records = @()
            foreach ($manifest in @(Get-ChildItem -LiteralPath $folder.FullName -Recurse -File -Filter "$($folder.Name).psd1")) {
                try {
                    $data = Import-PowerShellDataFile -LiteralPath $manifest.FullName
                    # Indexer access: manifests may omit keys, and strict mode rejects missing property access.
                    $records += [pscustomobject]@{
                        Version = $(if ($data['ModuleVersion']) { [version]$data['ModuleVersion'] } else { $null })
                        Description = $data['Description']
                        RequiredModules = $(if ($data['RequiredModules']) { @($data['RequiredModules']) } else { @() })
                        PowerShellVersion = $data['PowerShellVersion']
                        Editions = $(if ($data['CompatiblePSEditions']) { @($data['CompatiblePSEditions']) } else { @() })
                        Architecture = $data['ProcessorArchitecture']
                    }
                } catch { Write-Warning "Cannot read manifest $($manifest.FullName): $($_.Exception.Message)" }
            }
            $best = $records | Sort-Object Version -Descending | Select-Object -First 1
            $local = @(Get-Module -ListAvailable $folder.Name | Where-Object { $_.ModuleBase -notmatch '(?i)OneDrive' })
            $guidance = if ($folder.Name -eq 'Microsoft.WinGet.CommandNotFound') { 'Enable PowerToys Command Not Found; do not copy the old module.' }
                elseif ($folder.Name -eq 'oh-my-posh') { 'winget install --id JanDeDobbeleer.OhMyPosh -e' }
                elseif ($local.Count) { 'Already available outside OneDrive; test before reinstalling.' }
                else { "Review vendor and compatibility, then Save-LocalPSModule -Name '$($folder.Name)'." }
            $galleryVersion = ''
            if ($Online) {
                try {
                    $match = Find-PSResource -Name $folder.Name -Repository PSGallery -ErrorAction Stop | Where-Object Name -EQ $folder.Name | Select-Object -First 1
                    if ($match) { $galleryVersion = "$($match.Version)" } else { Write-Warning "No exact gallery result for $($folder.Name)" }
                } catch { Write-Warning "Gallery lookup failed for $($folder.Name): $($_.Exception.Message)" }
            }
            [pscustomobject]@{
                Name = $folder.Name; Folder = $folder.FullName; Version = $(if ($best -and $best.Version) { "$($best.Version)" } else { 'Unknown' })
                Description = $(if ($best -and $best.Description) { $best.Description } else { 'No readable manifest; review vendor documentation.' })
                Dependencies = $(if ($best) { $best.RequiredModules } else { @() })
                RequiredPowerShell = $(if ($best) { $best.PowerShellVersion } else { '' })
                Editions = $(if ($best) { $best.Editions } else { @() })
                Architecture = $(if ($best) { $best.Architecture } else { '' })
                LocalAvailable = [bool]$local.Count; GalleryVersion = $galleryVersion; Guidance = $guidance
            }
        }
    }
}

function Show-LocalModuleHelp {
    <#
    .SYNOPSIS
    Explains local module installation and OneDrive inspection.
    .EXAMPLE
    Show-LocalModuleHelp
    #>
    Write-Host @'
Shared modules use the standard CurrentUser Documents module path (possibly OneDrive).
Machine-specific modules use C:\Dev\PowerShell\Modules, outside the setup Git repo.
Do not copy old module folders blindly; review the source and PowerShell compatibility.
  Save-DevModule -Name Terminal-Icons -Scope Shared -WhatIf
  Save-DevModule -Name Terminal-Icons -Scope Shared
  Save-LocalPSModule -Name Terminal-Icons -WhatIf
  Save-LocalPSModule -Name Terminal-Icons
  Save-LocalPSModule -Name Pester -RequiredVersion 5.7.1
  Get-OneDrivePSModules | Format-List
  Get-OneDrivePSModules -Online | Format-List
Maintain config\shared-modules.json for modules to restore on every machine.
Keep Modules.Disabled until required modules work. No module folders are deleted.
PSReadLine normally ships with PowerShell. PowerToys supplies CommandNotFound.
Oh My Posh is an executable. Use winget install --id JanDeDobbeleer.OhMyPosh -e.
The WinGet inventory API also uses CurrentUser.
'@
}

function Get-DevModulePath {
    <#
    .SYNOPSIS
    Resolves the standard CurrentUser shared location or machine-local Dev location.
    .EXAMPLE
    Get-DevModulePath -Scope Shared
    #>
    [CmdletBinding()]
    param([ValidateSet('Shared','Local')][string]$Scope = 'Local', [string]$LocalRoot = 'C:\Dev\PowerShell')
    if ($Scope -eq 'Local') { return Join-Path $LocalRoot 'Modules' }
    $documents = [Environment]::GetFolderPath('MyDocuments')
    if (-not $documents) { throw 'Windows Documents known folder is unavailable; cannot resolve CurrentUser module path.' }
    $edition = if ($PSVersionTable.PSEdition -eq 'Core') { 'PowerShell' } else { 'WindowsPowerShell' }
    Join-Path $documents "$edition\Modules"
}

function Save-DevModule {
    <#
    .SYNOPSIS
    Saves a reviewed module in either the standard CurrentUser shared or Dev-local path.
    .EXAMPLE
    Save-DevModule -Name Terminal-Icons -Scope Shared -RequiredVersion 0.11.0 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory,Position=0)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string[]]$Name,
        [ValidateSet('Shared','Local')][string]$Scope = 'Local',
        [string]$RequiredVersion, [switch]$Prerelease, [switch]$AcceptLicense,
        [string]$LocalRoot = 'C:\Dev\PowerShell', [switch]$DryRun
    )
    if ($DryRun) { $WhatIfPreference = $true }
    $destination = Get-DevModulePath -Scope $Scope -LocalRoot $LocalRoot
    Save-ModuleToPath -Name $Name -RequiredVersion $RequiredVersion -Prerelease:$Prerelease -AcceptLicense:$AcceptLicense -Destination $destination -AllowOneDrive:($Scope -eq 'Shared')
}

function Remove-LegacyManagedBlock {
    <#
    .SYNOPSIS
    Removes exactly one validated legacy block, preserving all other text.
    .EXAMPLE
    Remove-LegacyManagedBlock $text '# >>> LOCAL POWERSHELL BOOTSTRAP >>>' '# <<< LOCAL POWERSHELL BOOTSTRAP <<<'
    #>
    param([AllowEmptyString()][string]$Text, [string]$Start, [string]$End)
    $starts = [regex]::Matches($Text, '(?m)^' + [regex]::Escape($Start) + '[ \t]*\r?$')
    $ends = [regex]::Matches($Text, '(?m)^' + [regex]::Escape($End) + '[ \t]*\r?$')
    if ($starts.Count -eq 0 -and $ends.Count -eq 0) { return $Text }
    if ($starts.Count -ne 1 -or $ends.Count -ne 1 -or $starts[0].Index -ge $ends[0].Index) { throw "Malformed or duplicate managed markers: $Start. Repair manually; nothing was overwritten." }
    $length = $ends[0].Index + $ends[0].Length - $starts[0].Index
    $Text.Remove($starts[0].Index, $length)
}

function Assert-ProfileSyntax {
    <#
    .SYNOPSIS
    Validates PowerShell text without executing it.
    .EXAMPLE
    Assert-ProfileSyntax 'Write-Host hello'
    #>
    param([AllowEmptyString()][string]$Text)
    $tokens = $null; $errors = $null
    [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors) | Out-Null
    if (@($errors).Count) { throw "Profile syntax error: $($errors.Message -join '; ')" }
}

function Migrate-PowerShellSetup {
    <#
    .SYNOPSIS
    Migrates legacy profiles with backups, preserving custom code and old module folders.
    .EXAMPLE
    Migrate-PowerShellSetup -Root C:\Dev\setup-data -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Root = $script:DefaultRoot,
        [string]$LegacyRoot = (Join-Path $HOME '.powershell'),
        [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost,
        [string]$LocalRoot = 'C:\Dev\PowerShell', [switch]$DryRun
    )
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    $Root = [IO.Path]::GetFullPath($Root)
    $canonical = [IO.Path]::GetFullPath($script:ProfileSource)
    if (Test-CorrectLink $ProfilePath $canonical) { Write-DevStatus SKIP 'Profile already migrated.'; return }
    if (-not (Test-Path -LiteralPath $canonical)) { throw "Canonical profile missing: $canonical" }
    $profileMappings = @(Resolve-ConfigLinks -Root $Root -ProfilePath $ProfilePath | Where-Object { $_.Source -ieq $canonical -and $_.Target -ieq [IO.Path]::GetFullPath($ProfilePath) })
    if ($profileMappings.Count -ne 1) { throw 'links.json must map the canonical profile to the requested host profile before migration.' }
    $local = Join-Path $LegacyRoot 'Profile\profile.ps1'
    $sharedText = if (Test-Path -LiteralPath $ProfilePath -PathType Leaf) { [IO.File]::ReadAllText($ProfilePath) } else { '' }
    $localText = if (Test-Path -LiteralPath $local -PathType Leaf) { [IO.File]::ReadAllText($local) } else { '' }
    Assert-ProfileSyntax $sharedText
    Assert-ProfileSyntax $localText
    $sharedCustom = Remove-LegacyManagedBlock $sharedText '# >>> LOCAL POWERSHELL BOOTSTRAP >>>' '# <<< LOCAL POWERSHELL BOOTSTRAP <<<'
    $localCustom = Remove-LegacyManagedBlock $localText '# >>> COPILOT MULTI-DEVICE LOCAL CONFIG >>>' '# <<< COPILOT MULTI-DEVICE LOCAL CONFIG <<<'
    # Only the exact legacy import is guarded; unrelated user code is preserved.
    $sharedCustom = [regex]::Replace($sharedCustom, '(?im)^[ \t]*Import-Module(?:[ \t]+-Name)?[ \t]+Microsoft\.WinGet\.CommandNotFound[ \t]*\r?$',
        "if (Get-Module -ListAvailable Microsoft.WinGet.CommandNotFound) { Import-Module Microsoft.WinGet.CommandNotFound -ErrorAction Stop }")
    Assert-ProfileSyntax $sharedCustom
    Assert-ProfileSyntax $localCustom
    $customPath = Join-Path $Root 'config\profile.custom.ps1'
    $localCustomPath = Join-Path $LocalRoot 'Profile\profile.custom.ps1'
    foreach ($candidate in @(@{Path=$customPath;Text=$sharedCustom}, @{Path=$localCustomPath;Text=$localCustom})) {
        if ((Test-Path -LiteralPath $candidate.Path) -and [IO.File]::ReadAllText($candidate.Path) -cne $candidate.Text) {
            throw "Custom profile already exists and differs: $($candidate.Path). Merge it manually before migration; no content was overwritten."
        }
    }
    Write-DevStatus INFO "Migration keeps $LegacyRoot, Modules.Disabled and powershell.config.json unchanged."
    if ($PSCmdlet.ShouldProcess($ProfilePath, 'Back up old profiles, preserve custom code, link canonical repository profile')) {
        if (Test-Path -LiteralPath $local -PathType Leaf) { Backup-DevFile $local }
        if (-not [string]::IsNullOrWhiteSpace($sharedCustom)) { Set-DevText $customPath $sharedCustom }
        if (-not [string]::IsNullOrWhiteSpace($localCustom)) { Set-DevText $localCustomPath $localCustom }
        $linkResults = @(Set-ConfigLinks -Root $Root -ProfilePath $ProfilePath -OnlyProfile)
        $linkResults
        if (-not (Test-CorrectLink $ProfilePath $canonical)) { throw "Profile link was not created: $ProfilePath. Existing files were retained; retry migration after resolving the reported issue." }
        Write-DevStatus OK 'Migration saved. Reopen PowerShell and verify the profile before retiring old files.'
    }
}

function Restore-JekyllRepos {
    <#
    .SYNOPSIS
    Runs bundle install for Jekyll repositories; opt-in, not part of default restore.
    .EXAMPLE
    Restore-JekyllRepos -DevRoot C:\Dev -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$DevRoot = 'C:\Dev', [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    foreach ($gemfile in @(Get-ChildItem -LiteralPath $DevRoot -Filter Gemfile -File -Recurse -ErrorAction Stop)) {
        if (Test-Path -LiteralPath (Join-Path $gemfile.DirectoryName '_config.yml')) {
            if ($PSCmdlet.ShouldProcess($gemfile.DirectoryName, 'bundle install (executes trusted repository Gemfile)')) {
                Push-Location -LiteralPath $gemfile.DirectoryName
                try { Invoke-DevCommand bundle @('install') | Out-Host }
                finally { Pop-Location }
            }
        }
    }
}

function Save-DevSetup {
    <#
    .SYNOPSIS
    Saves inventories outside Git and reports app drift.
    .EXAMPLE
    Save-DevSetup -Root C:\Dev\setup-data -DryRun
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root = $script:DefaultRoot, [switch]$Commit, [switch]$Push, [switch]$Reviewed, [switch]$DryRun)
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    if ($Push -and -not $Commit) { throw '-Push requires -Commit.' }
    if ($Commit -or $Push) { throw 'Machine data must never be committed or pushed to Git. Back up the data folder separately.' }
    Save-CargoTools -Root $Root
    Save-ManualInstalls -Root $Root
    Save-WslSettings -Root $Root
    Save-OhMyPoshSettings -Root $Root
    Save-WinMLSettings -Root $Root
    Test-DevSetup -Root $Root -Missing | Format-Table Status,Name,Id -AutoSize | Out-Host
    Write-DevStatus ACTION "Back up $Root securely and separately from Git before wiping the machine."
}

function Test-VCTools {
    <#
    .SYNOPSIS
    Detects an installed Visual C++ toolchain workload using vswhere.
    .EXAMPLE
    Test-VCTools
    #>
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere)) { return $false }
    $found = @(Invoke-DevCommand $vswhere @('-products','*','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64','-property','installationPath'))
    [bool]($found | Where-Object { $_.Trim() })
}

function Install-DevSetup {
    <#
    .SYNOPSIS
    Restores missing dev tools, settings and links, or updates explicitly selected apps.
    .EXAMPLE
    Install-DevSetup -Root C:\Dev\setup-data -WhatIf
    .EXAMPLE
    Install-DevSetup -UpdateApps -SkipSettings -SkipLinks
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Root = $script:DefaultRoot,
        [switch]$SkipApps, [switch]$SkipRust, [switch]$SkipRuby,
        [switch]$SkipSettings, [switch]$SkipLinks, [switch]$UpdateApps, [switch]$SkipModules,
        [switch]$SkipWsl, [switch]$SkipPosh, [switch]$DryRun,
        [string]$ProfilePath = $PROFILE.CurrentUserCurrentHost
    )
    if ($DryRun) { $WhatIfPreference = $true }
    Assert-DevDataRoot $Root
    foreach ($name in @('apps.txt', 'skip-patterns.txt')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Root $name) -PathType Leaf)) {
            throw "Setup data is incomplete: $Root\$name is missing. On an existing machine, initialize it with .\Start-DevSetup.ps1 -Action Initialize -Root `"$Root`". On a replacement machine, restore your saved data backup instead, then retry."
        }
    }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget is missing. Install/update App Installer from Microsoft Store (https://aka.ms/getwinget), open a new shell, and retry.'
    }
    $results = New-Object 'System.Collections.Generic.List[object]'
    $log = $null
    if (-not $WhatIfPreference) {
        $log = Join-Path $env:TEMP ("DevSetup-$(Get-Date -Format yyyyMMdd-HHmmss)-$([guid]::NewGuid().ToString('N')).log")
        Start-Transcript -Path $log -ErrorAction Stop | Out-Null
    }
    try {
        $apps = Get-ListEntries (Join-Path $Root 'apps.txt')
        $patterns = Get-ListEntries (Join-Path $Root 'skip-patterns.txt')
        $installed = @()
        if (Get-Module -ListAvailable Microsoft.WinGet.Client) { $installed = @(Get-InstalledApps) }
        elseif (-not $WhatIfPreference -and -not $SkipApps) { $installed = @(Get-InstalledApps -Bootstrap) }
        else { Write-DevStatus INFO 'WinGet API not installed: preview assumes curated apps are missing, without downloading anything.' }
        $installedIds = @($installed | Select-Object -ExpandProperty Id)
        foreach ($id in $apps) {
            if ($SkipApps -or (Test-SkipPattern $id $patterns)) { Write-DevStatus SKIP $id; $results.Add([pscustomobject]@{ Item=$id; Status='SKIP'; Detail='Apps disabled or dependency pattern' }); continue }
            if ($id -eq 'Microsoft.VisualStudio.2022.BuildTools') { continue }
            $present = $installedIds -contains $id
            if ($present -and -not $UpdateApps) { Write-DevStatus SKIP $id; $results.Add([pscustomobject]@{ Item=$id; Status='SKIP'; Detail='Already installed' }); continue }
            $verb = if ($present) { 'upgrade' } else { 'install' }
            $arguments = @($verb,'--id',$id,'-e','--accept-package-agreements','--accept-source-agreements','--disable-interactivity')
            if ($PSCmdlet.ShouldProcess($id, "winget $verb")) {
                try {
                    $codes = if ($verb -eq 'upgrade') { @(0,-1978335189,3010) } else { @(0,3010) }
                    Invoke-DevCommand winget $arguments -SuccessCodes $codes | Out-Host
                    $results.Add([pscustomobject]@{ Item=$id; Status='OK'; Detail=$verb })
                    Write-DevStatus OK "$verb $id"
                } catch { $results.Add([pscustomobject]@{ Item=$id; Status='FAIL'; Detail=$_.Exception.Message }); Write-DevStatus FAIL $_.Exception.Message }
            }
        }
        if (-not $WhatIfPreference) {
            $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
        } else { Write-Host 'What if: Refresh process PATH from Machine and User after app installation.' }
        $needBuildTools = -not $SkipApps -and $apps -contains 'Microsoft.VisualStudio.2022.BuildTools'
        if ($needBuildTools) {
            if (Test-VCTools) {
                if ($UpdateApps -and $installedIds -contains 'Microsoft.VisualStudio.2022.BuildTools') {
                    if (-not (Test-DevAdmin) -and -not $WhatIfPreference) {
                        $results.Add([pscustomobject]@{Item='VCTools';Status='ACTION';Detail='Rerun the update elevated to upgrade Build Tools.'})
                        Write-DevStatus ACTION 'Rerun the update elevated to upgrade Build Tools.'
                    } elseif ($PSCmdlet.ShouldProcess('Visual Studio Build Tools', 'Upgrade curated package while preserving installed workloads')) {
                        try {
                            Invoke-DevCommand winget @('upgrade','--id','Microsoft.VisualStudio.2022.BuildTools','-e','--accept-package-agreements','--accept-source-agreements','--disable-interactivity') -SuccessCodes @(0,-1978335189,3010) | Out-Host
                            $results.Add([pscustomobject]@{Item='VCTools';Status='OK';Detail='Build Tools upgrade checked'})
                        } catch { $results.Add([pscustomobject]@{Item='VCTools';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
                    }
                } else {
                    Write-DevStatus SKIP 'Visual C++ workload already present'
                    $results.Add([pscustomobject]@{Item='VCTools';Status='SKIP';Detail='Already installed'})
                }
            }
            elseif (-not (Test-DevAdmin) -and -not $WhatIfPreference) {
                $detail = 'Run this restore elevated to install or modify Visual Studio Build Tools with the C++ workload.'
                Write-DevStatus ACTION $detail
                $results.Add([pscustomobject]@{Item='VCTools';Status='ACTION';Detail=$detail})
            } elseif ($PSCmdlet.ShouldProcess('Visual Studio Build Tools', 'Install/modify Visual C++ workload')) {
                try {
                    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
                    $buildPath = if (Test-Path -LiteralPath $vswhere) {
                        @(Invoke-DevCommand $vswhere @('-products','Microsoft.VisualStudio.Product.BuildTools','-property','installationPath')) | Select-Object -First 1
                    } else { $null }
                    if ($buildPath) {
                        $installer = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
                        Invoke-DevCommand $installer @('modify','--installPath',$buildPath,'--add','Microsoft.VisualStudio.Workload.VCTools','--includeRecommended','--passive','--norestart','--wait') -SuccessCodes @(0,3010) | Out-Host
                    } else {
                        Invoke-DevCommand winget @('install','--id','Microsoft.VisualStudio.2022.BuildTools','-e','--override','--add Microsoft.VisualStudio.Workload.VCTools --includeRecommended --passive --norestart --wait','--accept-package-agreements','--accept-source-agreements') -SuccessCodes @(0,3010) | Out-Host
                    }
                    if (-not (Test-VCTools)) { throw 'Visual C++ tools are not detected after installation. Complete installer/reboot and retry.' }
                    $results.Add([pscustomobject]@{Item='VCTools';Status='OK';Detail='Workload installed'})
                } catch { $results.Add([pscustomobject]@{Item='VCTools';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
            }
        }
        if (-not $SkipRust) {
            if ($PSCmdlet.ShouldProcess('Rust', 'Ensure stable default, saved toolchains/components and cargo crates')) {
                try {
                    if (-not (Test-VCTools)) { throw 'Visual C++ workload missing. Install it from an elevated shell before compiling MSVC Rust crates.' }
                    $rustChanged = $false
                    $toolchainList = @(Invoke-DevCommand rustup @('toolchain','list'))
                    if (-not ($toolchainList -match '^stable-\S+\s+\([^)]*\bdefault\b')) { Invoke-DevCommand rustup @('default','stable') | Out-Host; $rustChanged = $true }
                    $snapshotPath = Join-Path $Root 'rust-toolchain.txt'
                    if (Test-Path -LiteralPath $snapshotPath) {
                        $snapshot = Get-Content -LiteralPath $snapshotPath -Raw | ConvertFrom-Json
                        if ($snapshot.SchemaVersion -ne 1) { throw 'Unsupported rust-toolchain.txt schema. Save it again with this toolkit.' }
                        $existing = @(Invoke-DevCommand rustup @('toolchain','list') | ForEach-Object { ($_ -split '\s+')[0] })
                        foreach ($chain in $snapshot.Toolchains) {
                            if ($existing -notcontains $chain.Name) { Invoke-DevCommand rustup @('toolchain','install',$chain.Name) | Out-Host; $rustChanged = $true }
                            $components = @(Invoke-DevCommand rustup @('component','list','--installed','--toolchain',$chain.Name))
                            foreach ($component in $chain.Components) {
                                if ($components -notcontains $component) { Invoke-DevCommand rustup @('component','add',$component,'--toolchain',$chain.Name) | Out-Host; $rustChanged = $true }
                            }
                        }
                    }
                    $existingCrates = @(ConvertFrom-CargoList (Invoke-DevCommand cargo @('install','--list')))
                    $cargoPath = Join-Path $Root 'cargo-tools.txt'
                    if (Test-Path -LiteralPath $cargoPath) {
                        foreach ($crate in @(Get-ListEntries $cargoPath)) {
                            if ($existingCrates -contains $crate) { Write-DevStatus SKIP "cargo crate $crate" }
                            else { Invoke-DevCommand cargo @('install',$crate) | Out-Host; Write-DevStatus OK "cargo crate $crate"; $rustChanged = $true }
                        }
                    }
                    $results.Add([pscustomobject]@{Item='Rust';Status=$(if ($rustChanged) {'OK'} else {'SKIP'});Detail='Toolchains/components/crates ensured'})
                } catch { $results.Add([pscustomobject]@{Item='Rust';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
            } else {
                $cargoPath = Join-Path $Root 'cargo-tools.txt'
                if (Test-Path -LiteralPath $cargoPath) { Get-ListEntries $cargoPath | ForEach-Object { Write-Host "What if: Ensure cargo install $_" } }
                $snapshotPath = Join-Path $Root 'rust-toolchain.txt'
                if (Test-Path -LiteralPath $snapshotPath) {
                    $snapshot = Get-Content -LiteralPath $snapshotPath -Raw | ConvertFrom-Json
                    foreach ($chain in $snapshot.Toolchains) {
                        Write-Host "What if: Ensure rustup toolchain $($chain.Name), components: $($chain.Components -join ', ')"
                    }
                }
            }
        }
        if (-not $SkipRuby -and $PSCmdlet.ShouldProcess('Ruby/Jekyll', 'Ensure MSYS2 toolchain, jekyll and bundler')) {
            try {
                Invoke-DevCommand ruby @('--version') | Out-Host
                $rubyChanged = $false
                $hasCompiler = $false
                try { Invoke-DevCommand ridk @('exec','g++','--version') | Out-Null; $hasCompiler = $true }
                catch { Write-DevStatus INFO "Ruby MSYS2 compiler not detected: $($_.Exception.Message)" }
                if (-not $hasCompiler) {
                    Invoke-DevCommand ridk @('install','3') | Out-Host
                    Invoke-DevCommand ridk @('exec','g++','--version') | Out-Null
                    $rubyChanged = $true
                }
                foreach ($gem in @('jekyll','bundler')) {
                    $available = @(Invoke-DevCommand gem @('list','--local','--exact',$gem,'--installed') -SuccessCodes @(0,1))
                    if ($available -contains 'true') { Write-DevStatus SKIP "gem $gem" }
                    else { Invoke-DevCommand ridk @('exec','gem','install',$gem,'--no-document') | Out-Host; $rubyChanged = $true }
                }
                Invoke-DevCommand jekyll @('--version') | Out-Host
                Invoke-DevCommand bundle @('--version') | Out-Host
                $results.Add([pscustomobject]@{Item='Ruby/Jekyll';Status=$(if ($rubyChanged) {'OK'} else {'SKIP'});Detail='MSYS2 and gems ensured'})
            } catch { $results.Add([pscustomobject]@{Item='Ruby/Jekyll';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        }
        if (-not $SkipModules) {
            $sharedPath = Join-Path $Root 'config\shared-modules.json'
            if (Test-Path -LiteralPath $sharedPath) {
                $sharedModules = Get-Content -LiteralPath $sharedPath -Raw | ConvertFrom-Json
                foreach ($module in $sharedModules) {
                    if (-not $module.Name) { throw 'Each shared-modules.json entry requires Name and RequiredVersion (empty means any installed version).' }
                    try {
                        foreach ($result in @(Save-DevModule -Name $module.Name -Scope Shared -RequiredVersion $module.RequiredVersion)) { $results.Add($result) }
                    } catch { $results.Add([pscustomobject]@{Item=$module.Name;Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
                }
            }
        }
        if (-not $SkipSettings) {
            try {
                foreach ($result in @(& (Join-Path $script:ToolkitRoot 'Set-WindowsSettings.ps1') -WhatIf:$WhatIfPreference)) { $results.Add($result) }
            } catch { $results.Add([pscustomobject]@{Item='Windows settings';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        }
        if (-not $SkipWsl) {
            try { foreach ($result in @(Restore-WslSettings -Root $Root)) { $results.Add($result) } }
            catch { $results.Add([pscustomobject]@{Item='WSL settings';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        }
        if (-not $SkipPosh) {
            try { foreach ($result in @(Restore-OhMyPoshSettings -Root $Root)) { $results.Add($result) } }
            catch { $results.Add([pscustomobject]@{Item='Oh My Posh';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        }
        try { foreach ($result in @(Test-WinMLSettings -Root $Root)) { $results.Add($result) } }
        catch { $results.Add([pscustomobject]@{Item='WinML inventory';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        if (-not $SkipLinks) {
            try {
                $canonical = $script:ProfileSource
                $hostText = if (Test-Path -LiteralPath $ProfilePath -PathType Leaf) { [IO.File]::ReadAllText($ProfilePath) } else { '' }
                if (-not (Test-CorrectLink $ProfilePath $canonical) -and -not [string]::IsNullOrWhiteSpace($hostText)) {
                    if (-not $WhatIfPreference) { throw 'An existing profile needs review. Run Migrate-PowerShellSetup (preview first); restore does not discard customization.' }
                    Write-DevStatus ACTION 'Existing profile needs Migrate-PowerShellSetup before applying config links.'
                }
                foreach ($result in @(Set-ConfigLinks -Root $Root -ProfilePath $ProfilePath)) { $results.Add($result) }
            } catch { $results.Add([pscustomobject]@{Item='Config links';Status='FAIL';Detail=$_.Exception.Message}); Write-DevStatus FAIL $_.Exception.Message }
        }
        $manualPath = Join-Path $Root 'manual-installs.csv'
        $manual = @(if (Test-Path -LiteralPath $manualPath) { Import-Csv -LiteralPath $manualPath })
        foreach ($name in @('manual-installs.csv','manual-notes.md')) {
            $path = Join-Path $Root $name
            if ((Test-Path -LiteralPath $path) -and $PSCmdlet.ShouldProcess($path, 'Open manual checklist')) {
                Start-Process -FilePath notepad.exe -ArgumentList ('"' + $path + '"')
            }
        }
        $results | Format-Table Item,Status,Detail -Wrap -AutoSize | Out-Host
        Write-DevStatus INFO "Manual checklist entries: $($manual.Count); portable tools and handwritten notes also need review."
        [pscustomobject]@{
            Results = @($results.ToArray())
            Installed = @($results | Where-Object Status -EQ 'OK').Count
            Skipped = @($results | Where-Object Status -EQ 'SKIP').Count
            Failed = @($results | Where-Object Status -EQ 'FAIL').Count
            ActionsNeeded = @($results | Where-Object Status -EQ 'ACTION').Count
            ManualItems = $manual.Count; Log = $log; Preview = [bool]$WhatIfPreference
        }
    } finally { if ($log) { Stop-Transcript | Out-Null } }
}

Export-ModuleMember -Function Initialize-DevData,Initialize-AppList,Test-DevSetup,Save-ManualInstalls,Save-CargoTools,Save-DevSetup,Save-ConfigFiles,Set-ConfigLinks,Save-LocalPSModule,Save-DevModule,Get-DevModulePath,Get-OneDrivePSModules,Show-LocalModuleHelp,Migrate-PowerShellSetup,Restore-JekyllRepos,Install-DevSetup,Get-WslDistributions,Save-WslSettings,Restore-WslSettings,Save-OhMyPoshSettings,Restore-OhMyPoshSettings,Save-WinMLSettings,Test-WinMLSettings
