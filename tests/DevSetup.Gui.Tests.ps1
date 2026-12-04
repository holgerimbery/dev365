Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'DevSetup.Gui.psm1') -Force -DisableNameChecking

Describe 'GUI command builder' {
    BeforeAll { $script:root = 'C:\Dev\github\dev365' }

    It 'routes read and capture actions through Start-DevSetup.ps1' {
        $cmd = Get-DevSetupGuiCommand -ScriptRoot $root -Action Check -Root 'C:\Dev\setup-data' -DryRun
        $cmd | Should -Be "& 'C:\Dev\github\dev365\Start-DevSetup.ps1' -Action Check -Root 'C:\Dev\setup-data'; exit `$LASTEXITCODE"
    }

    It 'adds -DryRun only for modifying actions' {
        Get-DevSetupGuiCommand -ScriptRoot $root -Action Save -DryRun | Should -Match ' -DryRun;'
        Get-DevSetupGuiCommand -ScriptRoot $root -Action Help -DryRun | Should -Not -Match 'DryRun'
        Get-DevSetupGuiCommand -ScriptRoot $root -Action Save | Should -Not -Match 'DryRun'
    }

    It 'passes restore skip switches and update flag to Install-DevSetup.ps1' {
        $cmd = Get-DevSetupGuiCommand -ScriptRoot $root -Action Update -Skip SkipApps, SkipWsl -DryRun
        $cmd | Should -Match 'Install-DevSetup\.ps1'
        $cmd | Should -Match '-UpdateApps'
        $cmd | Should -Match '-SkipApps -SkipWsl'
        $cmd | Should -Not -Match '-Action'
    }

    It 'ignores skip switches for non-restore actions' {
        Get-DevSetupGuiCommand -ScriptRoot $root -Action Save -Skip SkipApps | Should -Not -Match 'SkipApps'
    }

    It 'quotes values and builds distribution lists' {
        $cmd = Get-DevSetupGuiCommand -ScriptRoot $root -Action CaptureWSL -Distribution 'Ubuntu-24.04', ' Debian ', ''
        $cmd | Should -Match "-Distribution 'Ubuntu-24.04','Debian'"
        $cmd = Get-DevSetupGuiCommand -ScriptRoot $root -Action CapturePosh -ThemePath "C:\o'brien\t.omp.json"
        $cmd | Should -Match "-ThemePath 'C:\\o''brien\\t\.omp\.json'"
    }

    It 'flags read-only actions as non-modifying' {
        Test-DevSetupGuiActionModifies Check | Should -BeFalse
        Test-DevSetupGuiActionModifies Restore | Should -BeTrue
    }
}
