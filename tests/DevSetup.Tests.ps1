Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'DevSetup.psm1') -Force -DisableNameChecking

InModuleScope DevSetup {
    Describe 'Dev setup parsing and safety' {
        BeforeEach {
            $script:fixture = [IO.Path]::GetFullPath((Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))))
            New-Item -ItemType Directory -Path (Join-Path $script:fixture 'config') -Force | Out-Null
            Set-Content (Join-Path $script:fixture 'apps.txt') "# Apps`nGit.Git`n"
            Set-Content (Join-Path $script:fixture 'skip-patterns.txt') "Microsoft.VCRedist.*`nMicrosoft.DotNet.*Runtime*`nMicrosoft.VCLibs.*`nMicrosoft.UI.Xaml.*`nMicrosoft.WindowsAppRuntime.*`nMicrosoft.EdgeWebView2Runtime"
            Set-Content (Join-Path $script:fixture 'config\links.json') '[]'
            Set-Content (Join-Path $script:fixture 'config\shared-modules.json') '[]'
            $script:ProfileSource = Join-Path $script:fixture 'config\Microsoft.PowerShell_profile.ps1'
        }

        It 'ignores comments and whitespace and deduplicates app IDs' {
            Set-Content (Join-Path $fixture 'apps.txt') " # grouping`n`n Git.Git `nGit.Git`nRustlang.Rustup"
            $actual = @(Get-ListEntries (Join-Path $fixture 'apps.txt'))
            $actual.Count | Should -Be 2
            ($actual -join ',') | Should -Be 'Git.Git,Rustlang.Rustup'
        }

        It 'extracts cargo crate headers without capturing binary names' {
            $actual = @(ConvertFrom-CargoList @('ripgrep v14.1.0:', '    rg', 'cargo-nextest v0.9.1:', '    cargo-nextest', 'not a header', ''))
            ($actual -join ',') | Should -Be 'cargo-nextest,ripgrep'
            @(ConvertFrom-CargoList @()).Count | Should -Be 0
        }

        It 'matches skip patterns case-insensitively with wildcard semantics' {
            (Test-SkipPattern 'microsoft.vcredist.2015.x64' @('Microsoft.VCRedist.*')) | Should -Be $true
            (Test-SkipPattern 'Microsoft.DotNet.DesktopRuntime.8' @('Microsoft.DotNet.*Runtime*')) | Should -Be $true
            (Test-SkipPattern 'Git.Git' @('Microsoft.VCRedist.*')) | Should -Be $false
        }

        It 'expands portable link paths and the host profile token' {
            $profile = Join-Path $fixture 'host\profile.ps1'
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"profile.ps1","Target":"%DEVSETUP_PROFILE%"},{"Source":".gitconfig","Target":"%USERPROFILE%\\.gitconfig"}]'
            $actual = @(Resolve-ConfigLinks -Root $fixture -ProfilePath $profile)
            $actual[0].Source | Should -Be (Join-Path $fixture 'config\profile.ps1')
            $actual[0].Target | Should -Be $profile
            $actual[1].Target | Should -Be (Join-Path $env:USERPROFILE '.gitconfig')
        }

        It 'rejects source traversal and unexpanded target variables' {
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"..\\outside.ps1","Target":"%USERPROFILE%\\example"}]'
            { Resolve-ConfigLinks -Root $fixture } | Should -Throw
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"profile.ps1","Target":"%DEVSETUP_TEST_UNDEFINED_81C1%\\example"}]'
            { Resolve-ConfigLinks -Root $fixture } | Should -Throw
        }

        It 'reports drift and missing IDs without dependency noise or file changes' {
            Mock Get-InstalledApps {
                @(
                    [pscustomobject]@{Name='New app';Id='Example.App';Source='winget'}
                    [pscustomobject]@{Name='Redistributable';Id='Microsoft.VCRedist.2015.x64';Source='winget'}
                    [pscustomobject]@{Name='Runtime';Id='Microsoft.DotNet.DesktopRuntime.8';Source='winget'}
                    [pscustomobject]@{Name='VCLibs';Id='Microsoft.VCLibs.Desktop.14';Source='winget'}
                    [pscustomobject]@{Name='Xaml';Id='Microsoft.UI.Xaml.2.8';Source='winget'}
                    [pscustomobject]@{Name='App Runtime';Id='Microsoft.WindowsAppRuntime.1.7';Source='winget'}
                    [pscustomobject]@{Name='WebView';Id='Microsoft.EdgeWebView2Runtime';Source='winget'}
                    [pscustomobject]@{Name='Unmatched';Id='Unmatched';Source=''}
                )
            }
            $before = Get-Content (Join-Path $fixture 'apps.txt') -Raw
            $actual = @(Test-DevSetup -Root $fixture -Missing)
            $actual.Count | Should -Be 2
            $actual[0].Id | Should -Be 'Example.App'
            $actual[1].Id | Should -Be 'Git.Git'
            (Get-Content (Join-Path $fixture 'apps.txt') -Raw) | Should -Be $before
        }

        It 'handles an empty inventory and still reports curated missing apps' {
            Mock Get-InstalledApps { @() }
            $actual = @(Test-DevSetup -Root $fixture -Missing)
            $actual.Count | Should -Be 1
            $actual[0].Id | Should -Be 'Git.Git'
        }

        It 'exports only unmatched non-runtime apps and writes a valid empty CSV' {
            Mock Get-InstalledApps {
                @(
                    [pscustomobject]@{Name='Manual tool';Id='Manual';Source='';InstalledVersion='1'}
                    [pscustomobject]@{Name='Graphics Driver';Id='Driver';Source='';InstalledVersion='2'}
                    [pscustomobject]@{Name='Git';Id='Git.Git';Source='winget';InstalledVersion='3'}
                )
            }
            Save-ManualInstalls -Root $fixture
            $actual = @(Import-Csv (Join-Path $fixture 'manual-installs.csv'))
            $actual.Count | Should -Be 1
            $actual[0].Name | Should -Be 'Manual tool'
            Save-ManualInstalls -Root $fixture -NoFilter
            @(Import-Csv (Join-Path $fixture 'manual-installs.csv')).Count | Should -Be 2
            Mock Get-InstalledApps { @() }
            Save-ManualInstalls -Root $fixture
            @(Import-Csv (Join-Path $fixture 'manual-installs.csv')).Count | Should -Be 0
        }

        It 'keeps snapshots and performs no WinGet bootstrap in a save preview' {
            Mock Get-InstalledApps { throw 'Should not inventory or install during preview' }
            Save-ManualInstalls -Root $fixture -WhatIf
            Test-Path (Join-Path $fixture 'manual-installs.csv') | Should -Be $false
            Assert-MockCalled Get-InstalledApps -Times 0 -Exactly -Scope It
        }

        It 'writes files once and preserves a backup only when content changes' {
            $path = Join-Path $fixture 'sample.txt'
            Set-DevText $path 'first'
            $stamp = (Get-Item $path).LastWriteTimeUtc
            Set-DevText $path 'first'
            (Get-Item $path).LastWriteTimeUtc | Should -Be $stamp
            @(Get-ChildItem $fixture -Filter '*.bak-*').Count | Should -Be 0
            Set-DevText $path 'second'
            @(Get-ChildItem $fixture -Filter '*.bak-*').Count | Should -Be 1
            (Get-Content (Get-ChildItem $fixture -Filter '*.bak-*').FullName -Raw) | Should -Be 'first'
        }

        It 'removes only the legacy managed block and refuses malformed markers' {
            $text = "before`r`n# >>> LOCAL POWERSHELL BOOTSTRAP >>>`r`nlegacy`r`n# <<< LOCAL POWERSHELL BOOTSTRAP <<<`r`nafter"
            $actual = Remove-LegacyManagedBlock $text '# >>> LOCAL POWERSHELL BOOTSTRAP >>>' '# <<< LOCAL POWERSHELL BOOTSTRAP <<<'
            $actual | Should -Match 'before'
            $actual | Should -Match 'after'
            $actual | Should -Not -Match 'legacy'
            { Remove-LegacyManagedBlock '# >>> LOCAL POWERSHELL BOOTSTRAP >>>' '# >>> LOCAL POWERSHELL BOOTSTRAP >>>' '# <<< LOCAL POWERSHELL BOOTSTRAP <<<' } | Should -Throw
        }

        It 'migrates custom profile code, guards the exact old import and keeps old files' {
            $legacy = Join-Path $fixture 'legacy'
            New-Item -ItemType Directory -Path (Join-Path $legacy 'Profile') -Force | Out-Null
            $hostPath = Join-Path $fixture 'host.ps1'
            Set-Content $hostPath "# >>> LOCAL POWERSHELL BOOTSTRAP >>>`n. legacy.ps1`n# <<< LOCAL POWERSHELL BOOTSTRAP <<<`nImport-Module -Name Microsoft.WinGet.CommandNotFound`n`$sharedCustom = 42"
            Set-Content (Join-Path $legacy 'Profile\profile.ps1') "`$localCustom = 24"
            Set-Content (Join-Path $fixture 'config\Microsoft.PowerShell_profile.ps1') '# canonical'
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"Microsoft.PowerShell_profile.ps1","Target":"%DEVSETUP_PROFILE%"}]'
            Mock Set-ConfigLinks { $script:didLink = $true }
            $script:didLink = $false
            Mock Test-CorrectLink { $script:didLink }
            Migrate-PowerShellSetup -Root $fixture -LegacyRoot $legacy -ProfilePath $hostPath -LocalRoot (Join-Path $fixture 'dev')
            $actual = Get-Content (Join-Path $fixture 'config\profile.custom.ps1') -Raw
            (Get-Content (Join-Path $fixture 'dev\Profile\profile.custom.ps1') -Raw) | Should -Match '\$localCustom = 24'
            $actual | Should -Match '\$sharedCustom = 42'
            $actual | Should -Match 'if \(Get-Module -ListAvailable Microsoft.WinGet.CommandNotFound\)'
            $actual | Should -Not -Match '\. legacy.ps1'
            Test-Path (Join-Path $legacy 'Profile\profile.ps1') | Should -Be $true
            @(Get-ChildItem (Join-Path $legacy 'Profile') -Filter '*.bak-*').Count | Should -Be 1
            Assert-MockCalled Set-ConfigLinks -Times 1 -Exactly
        }

        It 'makes migration preview entirely read-only' {
            $hostPath = Join-Path $fixture 'host.ps1'
            Set-Content $hostPath '$custom = 42'
            Set-Content (Join-Path $fixture 'config\Microsoft.PowerShell_profile.ps1') '# canonical'
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"Microsoft.PowerShell_profile.ps1","Target":"%DEVSETUP_PROFILE%"}]'
            Mock Set-ConfigLinks { throw 'No link writes in preview' }
            Migrate-PowerShellSetup -Root $fixture -ProfilePath $hostPath -LegacyRoot (Join-Path $fixture 'absent') -LocalRoot (Join-Path $fixture 'dev-absent') -WhatIf
            Test-Path (Join-Path $fixture 'config\profile.custom.ps1') | Should -Be $false
            @(Get-ChildItem $fixture -Recurse -Filter '*.bak-*').Count | Should -Be 0
            Assert-MockCalled Set-ConfigLinks -Times 0 -Exactly -Scope It
        }

        It 'refuses to overwrite conflicting migrated customization' {
            $hostPath = Join-Path $fixture 'host.ps1'
            Set-Content $hostPath '$custom = 42'
            Set-Content (Join-Path $fixture 'config\Microsoft.PowerShell_profile.ps1') '# canonical'
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"Microsoft.PowerShell_profile.ps1","Target":"%DEVSETUP_PROFILE%"}]'
            Set-Content (Join-Path $fixture 'config\profile.custom.ps1') '$keepMe = 99'
            { Migrate-PowerShellSetup -Root $fixture -ProfilePath $hostPath -LegacyRoot (Join-Path $fixture 'absent') -LocalRoot (Join-Path $fixture 'dev-absent') } | Should -Throw '*already exists and differs*'
            (Get-Content (Join-Path $fixture 'config\profile.custom.ps1') -Raw) | Should -Match '\$keepMe = 99'
        }

        It 'restores an existing config file if symbolic link creation fails' {
            $target = Join-Path $fixture 'host.ps1'
            Set-Content $target 'original profile'
            Set-Content (Join-Path $fixture 'config\Microsoft.PowerShell_profile.ps1') '# replacement'
            $mapping = @(@{Source='Microsoft.PowerShell_profile.ps1';Target='%DEVSETUP_PROFILE%'}) | ConvertTo-Json
            Set-Content (Join-Path $fixture 'config\links.json') "[$mapping]"
            Mock Test-DevAdmin { $true }
            Mock New-Item { throw 'Link creation denied' } -ParameterFilter { $ItemType -eq 'SymbolicLink' }
            { Set-ConfigLinks -Root $fixture -ProfilePath $target } | Should -Throw '*Link creation denied*'
            (Get-Content $target -Raw) | Should -Match 'original profile'
            @(Get-ChildItem $fixture -Filter '*.bak-*').Count | Should -Be 0
        }

        It 'does not claim migration succeeded if the profile was not linked' {
            $hostPath = Join-Path $fixture 'host.ps1'
            Set-Content $hostPath '$custom = 42'
            Set-Content (Join-Path $fixture 'config\Microsoft.PowerShell_profile.ps1') '# canonical'
            Set-Content (Join-Path $fixture 'config\links.json') '[{"Source":"Microsoft.PowerShell_profile.ps1","Target":"%DEVSETUP_PROFILE%"}]'
            Mock Set-ConfigLinks {}
            Mock Test-CorrectLink { $false }
            { Migrate-PowerShellSetup -Root $fixture -ProfilePath $hostPath -LegacyRoot (Join-Path $fixture 'absent') -LocalRoot (Join-Path $fixture 'dev') } | Should -Throw '*Profile link was not created*'
            (Get-Content $hostPath -Raw) | Should -Match '\$custom = 42'
        }

        It 'uses the selected shared and machine-local module paths' {
            (Get-DevModulePath -Scope Local) | Should -Be 'C:\Dev\PowerShell\Modules'
            $edition = if ($PSVersionTable.PSEdition -eq 'Core') { 'PowerShell' } else { 'WindowsPowerShell' }
            (Get-DevModulePath -Scope Shared) | Should -Be (Join-Path ([Environment]::GetFolderPath('MyDocuments')) "$edition\Modules")
            Mock Save-ModuleToPath {}
            Save-DevModule -Name Terminal-Icons -Scope Shared -WhatIf
            Assert-MockCalled Save-ModuleToPath -Times 1 -ParameterFilter { $AllowOneDrive -eq $true }
            Save-DevModule -Name Terminal-Icons -Scope Local -WhatIf
            Assert-MockCalled Save-ModuleToPath -Times 1 -ParameterFilter { $Destination -eq 'C:\Dev\PowerShell\Modules' -and -not $AllowOneDrive }
        }

        It 'prevents machine-specific module saves inside OneDrive' {
            { Save-ModuleToPath -Name Example -Destination (Join-Path $fixture 'OneDrive\Modules') -WhatIf } | Should -Throw
        }

        It 'reports each planned restore action without native writes or logs' {
            Mock Get-InstalledApps { @() }
            Mock Invoke-DevCommand { throw 'No native tool should run in this preview' }
            Mock Test-VCTools { $false }
            Mock Test-DevAdmin { $false }
            Mock Start-Transcript { throw 'No log in preview' }
            $before = @(Get-ChildItem $fixture -Recurse -File).Count
            $summary = Install-DevSetup -Root $fixture -SkipSettings -SkipLinks -WhatIf
            $summary.Failed | Should -Be 0
            $summary.Preview | Should -Be $true
            $summary.Log | Should -Be $null
            @(Get-ChildItem $fixture -Recurse -File).Count | Should -Be $before
            Assert-MockCalled Invoke-DevCommand -Times 0 -Exactly
            Assert-MockCalled Start-Transcript -Times 0 -Exactly
        }

        It 'skips already installed apps on restore without calling winget install' {
            Mock Get-InstalledApps { @([pscustomobject]@{Name='Git';Id='Git.Git';Source='winget'}) }
            Mock Invoke-DevCommand { throw 'No install is needed' }
            Mock Start-Transcript {}
            Mock Stop-Transcript {}
            $summary = Install-DevSetup -Root $fixture -SkipRust -SkipRuby -SkipSettings -SkipLinks
            $summary.Skipped | Should -Be 1
            $summary.Failed | Should -Be 0
            Assert-MockCalled Invoke-DevCommand -Times 0 -Exactly
        }

        It 'continues after an app fails and exposes the failure in the summary' {
            Set-Content (Join-Path $fixture 'apps.txt') "Example.First`nExample.Second"
            Mock Get-InstalledApps { @() }
            Mock Start-Transcript {}
            Mock Stop-Transcript {}
            Mock Invoke-DevCommand {
                if ($Arguments -contains 'Example.First') { throw 'Installer failure' }
                'Installed'
            }
            $summary = Install-DevSetup -Root $fixture -SkipRust -SkipRuby -SkipSettings -SkipLinks
            $summary.Failed | Should -Be 1
            $summary.Installed | Should -Be 1
            $summary.Results[0].Detail | Should -Match 'Installer failure'
            Assert-MockCalled Invoke-DevCommand -Times 2 -Exactly
        }

        It 'includes shared module results in the restore summary without leaking extra output' {
            Set-Content (Join-Path $fixture 'config\shared-modules.json') '[{"Name":"Example.Module","RequiredVersion":"1.0.0"}]'
            Mock Get-InstalledApps { @([pscustomobject]@{Name='Git';Id='Git.Git';Source='winget'}) }
            Mock Start-Transcript {}
            Mock Stop-Transcript {}
            Mock Save-DevModule { [pscustomobject]@{Item='Example.Module';Status='OK';Detail='Saved'} }
            $summary = @(Install-DevSetup -Root $fixture -SkipRust -SkipRuby -SkipSettings -SkipLinks)
            $summary.Count | Should -Be 1
            $summary[0].Installed | Should -Be 1
            $summary[0].Results[1].Item | Should -Be 'Example.Module'
            Assert-MockCalled Save-DevModule -Times 1 -Exactly
        }

        It 'inventories manifests that omit optional keys without warnings' {
            $disabled = Join-Path $TestDrive 'disabled-modules'
            $moduleDir = Join-Path $disabled 'Example.OldModule\1.0.0'
            New-Item -ItemType Directory -Path $moduleDir -Force | Out-Null
            Set-Content (Join-Path $moduleDir 'Example.OldModule.psd1') "@{`n    ModuleVersion = '1.0.0'`n    Description = 'Legacy module'`n    GUID = 'f0c9a3e9-49c5-4d63-8bae-36f0d4f4a1c9'`n}`n"
            $savedModulePath = $env:PSModulePath
            $savedProfile = $global:PROFILE
            try {
                $env:PSModulePath = Join-Path $TestDrive 'empty-module-path'
                $global:PROFILE = [pscustomobject]@{ CurrentUserCurrentHost = (Join-Path $TestDrive 'profile\Microsoft.PowerShell_profile.ps1') }
                $actual = @(Get-OneDrivePSModules -DisabledModulesPath $disabled -WarningVariable caught)
            } finally {
                $env:PSModulePath = $savedModulePath
                $global:PROFILE = $savedProfile
            }
            @($caught).Count | Should -Be 0
            $actual.Count | Should -Be 1
            $actual[0].Name | Should -Be 'Example.OldModule'
            $actual[0].Version | Should -Be '1.0.0'
            $actual[0].Description | Should -Be 'Legacy module'
            @($actual[0].Editions).Count | Should -Be 0
            @($actual[0].Dependencies).Count | Should -Be 0
        }

        It 'captures Windows and selected WSL configuration without touching other saved distributions' {
            $userPath = Join-Path $fixture 'user'
            New-Item -ItemType Directory -Path $userPath -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $userPath '.wslconfig'), "[wsl2]`nmemory=4GB`n")
            Set-Content (Join-Path $fixture 'config\wsl-settings.json') '{"SchemaVersion":1,"WindowsConfigPresent":false,"WindowsConfig":null,"Distributions":[{"Name":"Other","Present":true,"Content":"old"}]}'
            Mock Get-WslDistributions { @('Ubuntu-24.04','Other') }
            Mock Invoke-WslProcess { [pscustomobject]@{ExitCode=0;Output="[boot]`nsystemd=true`n";Error=''} }
            Save-WslSettings -Root $fixture -UserProfile $userPath -Distribution 'Ubuntu-24.04'
            $snapshot = Get-Content (Join-Path $fixture 'config\wsl-settings.json') -Raw | ConvertFrom-Json
            $snapshot.WindowsConfig | Should -Be "[wsl2]`nmemory=4GB`n"
            $snapshot.Distributions.Count | Should -Be 2
            ($snapshot.Distributions | Where-Object Name -EQ 'Ubuntu-24.04').Content | Should -Be "[boot]`nsystemd=true`n"
            ($snapshot.Distributions | Where-Object Name -EQ 'Other').Content | Should -Be 'old'
        }

        It 'does not start WSL or write anything during a WSL dry run' {
            Mock Get-WslDistributions { throw 'WSL must not start' }
            Mock Invoke-WslProcess { throw 'WSL must not start' }
            Save-WslSettings -Root $fixture -DryRun
            Test-Path (Join-Path $fixture 'config\wsl-settings.json') | Should -BeFalse
            Assert-MockCalled Get-WslDistributions -Times 0 -Exactly -Scope It
            Assert-MockCalled Invoke-WslProcess -Times 0 -Exactly -Scope It
        }

        It 'restores WSL Windows config with a backup and skips absent distributions' {
            $userPath = Join-Path $fixture 'user'
            New-Item -ItemType Directory -Path $userPath -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $userPath '.wslconfig'), 'old')
            Set-Content (Join-Path $fixture 'config\wsl-settings.json') '{"SchemaVersion":1,"WindowsConfigPresent":true,"WindowsConfig":"new","Distributions":[{"Name":"Missing","Present":true,"Content":"abc"}]}'
            Mock Get-WslDistributions { @('Available') }
            Mock Invoke-WslProcess { throw 'Missing distribution must not be started' }
            $results = @(Restore-WslSettings -Root $fixture -UserProfile $userPath)
            [IO.File]::ReadAllText((Join-Path $userPath '.wslconfig')) | Should -Be 'new'
            @(Get-ChildItem $userPath -Force -Filter '*.bak-*').Count | Should -Be 1
            $results[0].Status | Should -Be 'OK'
            $results[1].Status | Should -Be 'ACTION'
            Assert-MockCalled Invoke-WslProcess -Times 0 -Exactly
        }

        It 'previews saved WSL settings without reading distributions or modifying Windows config' {
            $userPath = Join-Path $fixture 'user'
            New-Item -ItemType Directory -Path $userPath -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $userPath '.wslconfig'), 'old')
            Set-Content (Join-Path $fixture 'config\wsl-settings.json') '{"SchemaVersion":1,"WindowsConfigPresent":true,"WindowsConfig":"new","Distributions":[{"Name":"Ubuntu","Present":true,"Content":"abc"}]}'
            Mock Get-WslDistributions { throw 'WSL must not start' }
            Restore-WslSettings -Root $fixture -UserProfile $userPath -DryRun
            [IO.File]::ReadAllText((Join-Path $userPath '.wslconfig')) | Should -Be 'old'
            @(Get-ChildItem $userPath -Force -Filter '*.bak-*').Count | Should -Be 0
            Assert-MockCalled Get-WslDistributions -Times 0 -Exactly
        }

        It 'returns a failure if distro restore fails and forwards content safely encoded' {
            Set-Content (Join-Path $fixture 'config\wsl-settings.json') '{"SchemaVersion":1,"WindowsConfigPresent":false,"WindowsConfig":null,"Distributions":[{"Name":"Ubuntu","Present":true,"Content":"[boot]\nsystemd=true\n"}]}'
            Mock Get-WslDistributions { @('Ubuntu') }
            Mock Invoke-WslProcess { [pscustomobject]@{ExitCode=1;Output='';Error='read-only filesystem'} }
            $result = @(Restore-WslSettings -Root $fixture)
            $result[0].Status | Should -Be 'FAIL'
            $result[0].Detail | Should -Match 'read-only filesystem'
            Assert-MockCalled Invoke-WslProcess -Times 1 -ParameterFilter {
                $Arguments[-1] -eq [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("[boot]`nsystemd=true`n"))
            }
        }

        It 'captures a chosen Oh My Posh theme and validates the snapshot' {
            $theme = Join-Path $fixture 'theme.omp.json'
            [IO.File]::WriteAllText($theme, '{"version":3}')
            Save-OhMyPoshSettings -Root $fixture -ThemePath $theme -DryRun
            Test-Path (Join-Path $fixture 'config\oh-my-posh.json') | Should -BeFalse
            Save-OhMyPoshSettings -Root $fixture -ThemePath $theme
            $snapshot = Get-Content (Join-Path $fixture 'config\oh-my-posh.json') -Raw | ConvertFrom-Json
            $snapshot.ThemeFile | Should -Be 'oh-my-posh-theme.json'
            [IO.File]::ReadAllText((Join-Path $fixture "config\$($snapshot.ThemeFile)")) | Should -Be '{"version":3}'
            $result = @(Restore-OhMyPoshSettings -Root $fixture)
            $result.Count | Should -Be 1
            $result[0].Status | Should -BeIn @('SKIP','ACTION')
        }

        It 'rejects a theme snapshot whose path escapes config' {
            Set-Content (Join-Path $fixture 'config\oh-my-posh.json') '{"SchemaVersion":1,"ThemeFile":"..\\evil.json","NamedTheme":""}'
            { Restore-OhMyPoshSettings -Root $fixture } | Should -Throw '*Invalid Oh My Posh theme filename*'
        }

        It 'refuses a data folder inside the toolkit' {
            { Assert-DevDataRoot (Join-Path $script:ToolkitRoot 'private-data') } | Should -Throw '*outside the toolkit*'
        }

        It 'refuses filesystem roots and directories inside a Git working tree' {
            { Assert-DevDataRoot ([IO.Path]::GetPathRoot($fixture)) } | Should -Throw '*filesystem root*'
            $git = Join-Path $fixture '.git'
            New-Item -ItemType Directory -Path $git | Out-Null
            { Initialize-DevData -Root (Join-Path $fixture 'private') } | Should -Throw '*Git working tree*'
            { Set-ConfigLinks -Root $fixture -DryRun } | Should -Throw '*Git working tree*'
        }

        It 'previews initialization without writing and never overwrites existing data' {
            $root = Join-Path $fixture 'new-data'
            Initialize-DevData -Root $root -DryRun
            Test-Path $root | Should -BeFalse
            Initialize-DevData -Root $root
            $apps = Join-Path $root 'apps.txt'
            Test-Path $apps | Should -BeTrue
            [IO.File]::WriteAllText($apps, 'My.Personal.App')
            Initialize-DevData -Root $root
            [IO.File]::ReadAllText($apps) | Should -Be 'My.Personal.App'
            Test-Path (Join-Path $root 'config\links.json') | Should -BeTrue
        }

        It 'explains the missing data prerequisite before a restore preview' {
            $root = Join-Path $fixture 'not-initialized'
            { Install-DevSetup -Root $root -DryRun } | Should -Throw '*initialize*restore your saved data backup*'
            Test-Path $root | Should -BeFalse
        }

        It 'records model names and versions without reading or copying binaries' {
            $models = Join-Path $fixture 'models'
            New-Item -ItemType Directory -Path (Join-Path $models 'azureml\Example\1') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $models 'azureml\Example\1\weights.gguf'), 'mock model')
            Save-WinMLSettings -Root $fixture -ModelRoot $models -DryRun
            Test-Path (Join-Path $fixture 'config\winml-models.json') | Should -BeFalse
            Save-WinMLSettings -Root $fixture -ModelRoot $models
            $saved = Get-Content (Join-Path $fixture 'config\winml-models.json') -Raw | ConvertFrom-Json
            $saved.Models[0].Name | Should -Be 'Example'
            $saved.Models[0].Version | Should -Be '1'
            @(Get-ChildItem (Join-Path $fixture 'config') -Filter '*.gguf' -Recurse).Count | Should -Be 0
            (Test-WinMLSettings -Root $fixture | Where-Object Item -Match 'Example').Status | Should -Be 'ACTION'
            $notes = Join-Path $fixture 'winml-preferences.txt'
            [IO.File]::WriteAllText($notes, 'Manual preference')
            Save-WinMLSettings -Root $fixture -ModelRoot $models
            [IO.File]::ReadAllText($notes) | Should -Be 'Manual preference'
            { Save-WinMLSettings -Root $fixture -ModelRoot (Join-Path $fixture 'missing') } | Should -Throw '*Existing inventory retained*'
            (Get-Content (Join-Path $fixture 'config\winml-models.json') -Raw | ConvertFrom-Json).Models[0].Name | Should -Be 'Example'
        }
    }
}
