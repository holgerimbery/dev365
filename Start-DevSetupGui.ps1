#Requires -Version 5.1
<#
.SYNOPSIS
Graphical front end for the dev setup toolkit (WPF, no extra dependencies).
.DESCRIPTION
Runs the existing scripts in a child PowerShell process and shows their output.
Preview mode is on by default; modifying actions ask for confirmation otherwise.
.EXAMPLE
.\Start-DevSetupGui.ps1
.EXAMPLE
.\Start-DevSetupGui.ps1 -Root D:\setup-data
#>
[CmdletBinding()]
param(
    [string]$Root = $(if ($env:DEVSETUP_DATA_ROOT) { $env:DEVSETUP_DATA_ROOT } else { 'C:\Dev\setup-data' })
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DevSetup.Gui.psm1') -Force -DisableNameChecking
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try { $isAdmin = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
finally { $identity.Dispose() }
$shell = if (Get-Command pwsh -ErrorAction SilentlyContinue) { (Get-Command pwsh).Source } else { (Get-Command powershell).Source }

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Dev Setup" Width="900" Height="720" MinWidth="700" MinHeight="520" WindowStartupLocation="CenterScreen">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <Grid Grid.Row="0" Margin="0,0,0,8">
      <Grid.ColumnDefinitions><ColumnDefinition Width="120"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
      <TextBlock Text="Data folder" VerticalAlignment="Center"/>
      <TextBox x:Name="RootBox" Grid.Column="1" Margin="0,2"/>
      <Button x:Name="BrowseRoot" Grid.Column="2" Content="Browse..." Margin="6,2,0,2" Padding="10,0"/>
      <TextBlock Grid.Row="1" Text="Legacy PS root" VerticalAlignment="Center"/>
      <TextBox x:Name="LegacyBox" Grid.Row="1" Grid.Column="1" Margin="0,2" ToolTip="Used by Migrate"/>
      <Button x:Name="BrowseLegacy" Grid.Row="1" Grid.Column="2" Content="Browse..." Margin="6,2,0,2" Padding="10,0"/>
      <TextBlock Grid.Row="2" Text="WSL distros" VerticalAlignment="Center"/>
      <TextBox x:Name="DistroBox" Grid.Row="2" Grid.Column="1" Margin="0,2" ToolTip="Comma-separated; empty = all installed (used by Capture WSL)"/>
      <TextBlock Grid.Row="3" Text="Posh theme" VerticalAlignment="Center"/>
      <TextBox x:Name="ThemeBox" Grid.Row="3" Grid.Column="1" Margin="0,2" ToolTip="Optional .omp.json file (used by Capture Oh My Posh)"/>
      <Button x:Name="BrowseTheme" Grid.Row="3" Grid.Column="2" Content="Browse..." Margin="6,2,0,2" Padding="10,0"/>
    </Grid>
    <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,8">
      <CheckBox x:Name="PreviewBox" Content="Preview only (-DryRun)" IsChecked="True" FontWeight="SemiBold" VerticalAlignment="Center"/>
      <TextBlock x:Name="AdminText" Margin="24,0,0,0" VerticalAlignment="Center"/>
    </StackPanel>
    <Expander Grid.Row="2" Header="Restore / Update options (skip parts)" Margin="0,0,0,8">
      <WrapPanel Margin="4,6">
        <CheckBox x:Name="SkipApps" Content="Skip apps" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipRust" Content="Skip Rust" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipRuby" Content="Skip Ruby" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipSettings" Content="Skip settings" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipLinks" Content="Skip links" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipModules" Content="Skip modules" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipWsl" Content="Skip WSL" Margin="0,0,14,0"/>
        <CheckBox x:Name="SkipPosh" Content="Skip Oh My Posh"/>
      </WrapPanel>
    </Expander>
    <WrapPanel x:Name="Buttons" Grid.Row="3" Margin="0,0,0,8"/>
    <TextBox x:Name="LogBox" Grid.Row="4" IsReadOnly="True" FontFamily="Consolas" FontSize="12"
             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap"/>
    <DockPanel Grid.Row="5" Margin="0,8,0,0">
      <Button x:Name="CancelBtn" DockPanel.Dock="Right" Content="Cancel running" Padding="10,2" IsEnabled="False" Margin="6,0,0,0"/>
      <Button x:Name="ClearBtn" DockPanel.Dock="Right" Content="Clear log" Padding="10,2"/>
      <TextBlock x:Name="StatusText" VerticalAlignment="Center" Text="Ready"/>
    </DockPanel>
  </Grid>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($name in 'RootBox','LegacyBox','DistroBox','ThemeBox','BrowseRoot','BrowseLegacy','BrowseTheme','PreviewBox','AdminText','Buttons','LogBox','CancelBtn','ClearBtn','StatusText') {
    $ui[$name] = $window.FindName($name)
}
$skipBoxes = @{}
foreach ($name in 'SkipApps','SkipRust','SkipRuby','SkipSettings','SkipLinks','SkipModules','SkipWsl','SkipPosh') { $skipBoxes[$name] = $window.FindName($name) }

$ui.RootBox.Text = $Root
$ui.LegacyBox.Text = Join-Path $HOME '.powershell'
$ui.AdminText.Text = if ($isAdmin) { 'Elevated: machine settings and links can be applied' } else { 'Not elevated: machine settings, C++ tools and symlinks may need an elevated PowerShell' }

$state = @{ Process = $null; OutTask = $null; ErrTask = $null; Timer = $null; Action = $null }

function Add-Log([string]$Text) {
    $ui.LogBox.AppendText($Text + [Environment]::NewLine)
    $ui.LogBox.ScrollToEnd()
}
function Set-Busy([bool]$Busy) {
    foreach ($button in $ui.Buttons.Children) { $button.IsEnabled = -not $Busy }
    $ui.CancelBtn.IsEnabled = $Busy
}
function Select-Folder([string]$Current) {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    try {
        if ($Current -and (Test-Path -LiteralPath $Current)) { $dialog.SelectedPath = $Current }
        if ($dialog.ShowDialog() -eq 'OK') { return $dialog.SelectedPath }
    } finally { $dialog.Dispose() }
}
function Read-Streams {
    foreach ($pair in @(@('OutTask', 'StandardOutput'), @('ErrTask', 'StandardError'))) {
        $key = $pair[0]
        while ($state[$key] -and $state[$key].IsCompleted) {
            $line = $state[$key].Result
            if ($null -eq $line) { $state[$key] = $null; break }
            Add-Log $line
            $state[$key] = $state.Process.($pair[1]).ReadLineAsync()
        }
    }
}
function Complete-Run {
    $state.Timer.Stop()
    $code = $state.Process.ExitCode
    $state.Process.Dispose(); $state.Process = $null
    $meaning = switch ($code) { 0 { 'success' } 1 { 'failure' } 2 { 'manual or elevated action still required' } default { 'finished' } }
    Add-Log "--- $($state.Action) finished: exit code $code ($meaning)"
    $ui.StatusText.Text = "$($state.Action): exit code $code ($meaning)"
    Set-Busy $false
}
function Start-Action([string]$Action) {
    if ($state.Process) { return }
    $dry = [bool]$ui.PreviewBox.IsChecked
    if ((Test-DevSetupGuiActionModifies $Action) -and -not $dry) {
        $answer = [Windows.MessageBox]::Show("Run '$Action' with real changes?`nUse 'Preview only' to see what would happen first.", 'Confirm changes', 'YesNo', 'Warning')
        if ($answer -ne 'Yes') { return }
    }
    $skip = @($skipBoxes.Keys | Where-Object { $skipBoxes[$_].IsChecked })
    $command = Get-DevSetupGuiCommand -ScriptRoot $PSScriptRoot -Action $Action -Root $ui.RootBox.Text.Trim() `
        -LegacyRoot $ui.LegacyBox.Text.Trim() -Distribution @($ui.DistroBox.Text -split ',') -ThemePath $ui.ThemeBox.Text.Trim() `
        -DryRun:$dry -Skip $skip
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $shell
    $info.Arguments = "-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded"
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.WorkingDirectory = $PSScriptRoot
    Add-Log "=== $Action$(if ($dry) { ' (preview)' })"
    Add-Log "> $command"
    try { $state.Process = [Diagnostics.Process]::Start($info) }
    catch { Add-Log "[FAIL] $($_.Exception.Message)"; return }
    $state.Action = $Action
    $state.OutTask = $state.Process.StandardOutput.ReadLineAsync()
    $state.ErrTask = $state.Process.StandardError.ReadLineAsync()
    $ui.StatusText.Text = "Running $Action..."
    Set-Busy $true
    $state.Timer.Start()
}

$state.Timer = New-Object Windows.Threading.DispatcherTimer
$state.Timer.Interval = [TimeSpan]::FromMilliseconds(150)
$state.Timer.Add_Tick({
    Read-Streams
    if ($state.Process -and $state.Process.HasExited -and -not $state.OutTask -and -not $state.ErrTask) { Complete-Run }
})

$buttons = [ordered]@{
    'Initialize data folder' = 'Initialize'; 'Capture configs' = 'CaptureConfig'; 'Capture WSL' = 'CaptureWSL'
    'Capture Oh My Posh' = 'CapturePosh'; 'Capture WinML' = 'CaptureWinML'; 'Save + drift' = 'Save'
    'Check (read-only)' = 'Check'; 'Restore' = 'Restore'; 'Update apps' = 'Update'
    'Migrate profile' = 'Migrate'; 'Modules' = 'Modules'; 'Help' = 'Help'
}
foreach ($entry in $buttons.GetEnumerator()) {
    $button = New-Object Windows.Controls.Button
    $button.Content = $entry.Key
    $button.Tag = $entry.Value
    $button.Margin = '0,0,6,6'
    $button.Padding = '10,4'
    $button.Add_Click({ param($sender, $e) Start-Action $sender.Tag })
    [void]$ui.Buttons.Children.Add($button)
}

$ui.BrowseRoot.Add_Click({ $path = Select-Folder $ui.RootBox.Text; if ($path) { $ui.RootBox.Text = $path } })
$ui.BrowseLegacy.Add_Click({ $path = Select-Folder $ui.LegacyBox.Text; if ($path) { $ui.LegacyBox.Text = $path } })
$ui.BrowseTheme.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Filter = 'Oh My Posh theme (*.omp.json;*.json)|*.omp.json;*.json|All files (*.*)|*.*'
        if ($dialog.ShowDialog() -eq 'OK') { $ui.ThemeBox.Text = $dialog.FileName }
    } finally { $dialog.Dispose() }
})
$ui.ClearBtn.Add_Click({ $ui.LogBox.Clear() })
$ui.CancelBtn.Add_Click({
    if ($state.Process -and -not $state.Process.HasExited) {
        Add-Log '--- cancelling'
        $state.Process.Kill()
    }
})
$window.Add_Closing({
    param($sender, $e)
    if ($state.Process -and -not $state.Process.HasExited) {
        if ([Windows.MessageBox]::Show('An action is still running. Stop it and close?', 'Dev Setup', 'YesNo', 'Warning') -ne 'Yes') { $e.Cancel = $true; return }
        $state.Process.Kill()
    }
})

[void]$window.ShowDialog()
