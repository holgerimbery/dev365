# Windows dev setup kit

The toolkit saves and restores selected Windows development settings. Windows 11 and PowerShell 7 are preferred; Windows PowerShell 5.1 is supported. It does not install software or change settings until you run a modifying action.

**Code and personal data are separate:** keep these scripts and generic templates in Git. Your machine-specific inventory, settings and custom profiles live in `C:\Dev\setup-data`, outside Git. **Back up that data folder separately** using a private, access-controlled and preferably encrypted backup. A copy on the same disk does not survive a disk wipe. Data can contain usernames, paths, commands or secrets; review and protect it. The toolkit does not encrypt it.

## Get started

```powershell
.\Start-DevSetup.ps1                       # Interactive menu
.\Start-DevSetup.ps1 -Action Initialize -DryRun
.\Start-DevSetup.ps1 -Action Initialize    # Create separate data folder from generic templates
.\Install-DevSetup.ps1 -DryRun
```

Initialize the data folder before previewing a restore; on a replacement machine, restore your saved data backup instead of initializing an empty one. In the menu, `P` toggles preview and modifying actions require `YES`. `-DryRun` and PowerShell's `-WhatIf` preview operations without writing, installing, downloading, changing settings, starting WSL distributions or creating logs. Read-only checks may still query installed programs. Menu `9` shows help.

The `-Root` parameter selects the **data folder**, not the script folder; default `C:\Dev\setup-data`. It must be outside any Git working tree and the toolkit directory, and cannot use a junction or symlink in its path. For a different data folder across all entry points and the installed profile, set `DEVSETUP_DATA_ROOT` to an absolute path **before starting PowerShell** and pass the same `-Root` when needed. The scripts remain wherever you cloned the toolkit.

## Back up the old machine

Do this **before** copying `C:\Dev` or wiping the machine. The example uses this toolkit's current location; change the directory if you installed it elsewhere.

1. Open PowerShell and start the menu:

   ```powershell
   cd C:\Dev\github\dev365
   .\Start-DevSetup.ps1
   ```

2. Choose `P` to preview if desired. Turn preview off before saving, choose `1` to initialize the data folder, and confirm with `YES`. Existing data files are not overwritten.
3. Review `C:\Dev\setup-data\apps.txt` and `config\shared-modules.json`: these are curated restore lists, **not** automatic backups of every installed app or shared module. Add the apps and modules you want on the new machine. Menu `4` shows app drift. Portable apps and other manual steps belong in `manual-notes.md`. After `Import-Module .\DevSetup.psm1 -DisableNameChecking`, `Initialize-AppList -Root C:\Dev\setup-data -Force` can instead seed installed WinGet packages, with a backup of the existing list; review the result. `skip-patterns.txt` uses case-insensitive wildcards.
4. Choose `2` to capture mapped Terminal, Git and SSH **config** files, then `3` to save inventories, WSL configuration, Oh My Posh and WinML model metadata. Confirm each action and review any warnings. Saving WSL config may start installed distributions as root. If you have a custom Oh My Posh theme, capture its actual file explicitly as shown in the Oh My Posh section.
5. If you use the old multi-device PowerShell profile, follow **Migrate the old PowerShell setup** before the backup to preserve its customization. Review captured data for private information and secrets. Never intentionally put SSH keys, tokens or credentials in the data folder.
6. Make a separate protected backup of `C:\Dev\setup-data`, the toolkit code, and any machine-local files you need, such as `C:\Dev\PowerShell\Profile\profile.custom.ps1`. You can copy all of `C:\Dev` to protected external storage if it contains what you need, but inspect it first: other folders may contain large or sensitive files. Copy and verify the backup before retiring the old machine. A copy on the same disk is not a disaster backup. If using a custom data root, back it up separately.

The toolkit does **not** back up full WSL distributions or Linux files, SSH keys, standard Documents-based PowerShell modules, model binaries, or Copilot app preferences. Back up anything you need separately using an appropriate secure method. Review `winml-preferences.txt` for non-secret preferences to reapply manually. Git commit/push switches on `Save-DevSetup` are refused: no personal snapshots belong in Git.

The verified Rust package is `Rustlang.Rustup`; `Rustup.Rustup` from the original spec was not found. Ruby 3.3 and Visual Studio Build Tools 2022 were also verified. `cargo-tools.txt` records crate names; `rust-toolchain.txt` records toolchains and components, not crate versions, targets or rustup configuration. Restore resolves current crate versions.

## WSL configuration

```powershell
.\Start-DevSetup.ps1 -Action CaptureWSL -DryRun
.\Start-DevSetup.ps1 -Action CaptureWSL -Distribution Ubuntu-24.04
```

With no `-Distribution`, capture reads all currently installed distributions. It saves `%USERPROFILE%\.wslconfig` and `/etc/wsl.conf` for each selected distro in `config\wsl-settings.json` in the **data** folder. It starts selected distributions as root to read their configuration. Capturing selected distributions retains snapshots of unselected distributions.

Restore copies `.wslconfig` with a timestamped backup and applies each saved `/etc/wsl.conf` to a matching installed distro as root, backing up an existing file in `/etc`. It refuses symbolic-link targets. Missing WSL or distros are reported; install them first, then retry. Absent saved config files are not used to delete existing ones. After changes, shut down WSL yourself only when safe; `wsl --shutdown` stops all running distributions and may interrupt work. This kit never does so automatically.

**Not included:** distributions, Linux home directories, packages, files, shell profiles, SSH keys, credentials, or models. A full WSL backup is a separate task.

## Oh My Posh

The old profile used `jandedobbeleer` or a local `jandedobbeleer.omp.json`. Menu `B` captures the known local file, if present, or records that legacy named fallback. For a different theme, explicitly select its file:

```powershell
.\Start-DevSetup.ps1 -Action CapturePosh -ThemePath C:\path\my-theme.omp.json -DryRun
.\Start-DevSetup.ps1 -Action CapturePosh -ThemePath C:\path\my-theme.omp.json
```

The installed repository profile reads the saved theme from the **data** folder. The toolkit does not infer a custom theme embedded in arbitrary profile scripts; inspect the old profile and pass its actual theme path. Keep Oh My Posh installed separately and verify its theme loads after migration.

## WinML and Copilot app models

Menu `C` or `.\Start-DevSetup.ps1 -Action CaptureWinML` inventories cached model **names and versions**, plus installed WinML package identities, in `config\winml-models.json` in the data folder. It does not copy model binaries or read account databases, access tokens, conversations or private app settings. On restore the toolkit reports models and providers for manual reinstallation using the Copilot app.

**Copilot app / WinML preferences are not extracted or restored automatically.** Record non-secret preferences in `winml-preferences.txt` within the data folder and reapply them in the app. Models must be downloaded again and may require significant storage. Model names and paths can reveal private information; keep the data backup private. The app's internal databases can contain credentials and are intentionally excluded.

## Migrate the old PowerShell setup

The old setup used a shared profile bootstrap pointing to `$HOME\.powershell\Profile\profile.ps1` and local modules under `$HOME\.powershell\Modules`. The supplied local profile was empty; the shared profile imported CommandNotFound unconditionally. `powershell.config.json`, execution policy and old module folders are left untouched.

1. Initialize the separate data directory, then run `.\Start-DevSetup.ps1 -Action Migrate -DryRun` and review the paths.
2. Run `.\Start-DevSetup.ps1 -Action Migrate`. It copies non-managed shared customization to the data folder, machine-specific customization to `C:\Dev\PowerShell\Profile\profile.custom.ps1`, backs up existing profiles and links the current host profile to the toolkit's profile. An existing different customization or malformed managed markers stops migration. The exact old CommandNotFound import is guarded.
3. Reopen PowerShell and verify. Old module directories remain discoverable and are never removed. The machine-local custom profile under `C:\Dev\PowerShell` is not part of the data snapshot; back it up separately if needed.

The profile link points to a local script; OneDrive might not synchronize links as usable links on other machines. Re-create the link on each machine after obtaining both code and data. A OneDrive link is not a backup.

## Modules

Shared modules use the standard CurrentUser Documents path for the running PowerShell edition, which may be OneDrive-backed. Machine-specific modules use `C:\Dev\PowerShell\Modules` and are searched first. The legacy `$HOME\.powershell\Modules` remains discoverable. `config\shared-modules.json` **in the data folder** lists reviewed modules to restore; it starts empty:

```json
[
  { "Name": "Terminal-Icons", "RequiredVersion": "0.11.0" },
  { "Name": "Pester", "RequiredVersion": "" }
]
```

Use `Save-DevModule -Name Terminal-Icons -Scope Shared` or `-Scope Local`; add `-DryRun` to preview. `Get-OneDrivePSModules -Online | Format-List` helps review disabled modules without moving them. PowerToys provides CommandNotFound; Oh My Posh is an executable. The WinGet client is installed with CurrentUser scope if needed.

## Restore on a new machine

1. Restore the protected backup to the matching paths: at minimum, `C:\Dev\setup-data`, the toolkit code, and any needed machine-local files under `C:\Dev\PowerShell`. Alternatively copy your backed-up `C:\Dev` to `C:\Dev` on the new machine. If copying from another location or merging with existing files, review conflicts rather than blindly overwriting them. The data folder must not be inside a Git working tree. If you used a custom data root, restore it outside Git and set `DEVSETUP_DATA_ROOT` before starting PowerShell.
2. Install App Installer/WinGet. Install WSL and the matching distributions if you want to restore their saved configuration; full distributions or Linux files require a separate backup. Install Git if obtaining the toolkit from Git instead of copying it.
3. Open an **elevated PowerShell** and navigate to the restored toolkit. Developer Mode or elevation is needed for links; elevation is also needed for machine settings and Visual C++ tools. The script does not elevate itself:

   ```powershell
   cd C:\Dev\github\dev365
   .\Install-DevSetup.ps1 -DryRun
   ```

   Substitute your actual toolkit path if different. Review the preview, then run `.\Install-DevSetup.ps1` without `-DryRun`. Do not run initialization in place of restoring your saved data. The installer uses the current PowerShell host's profile path; a nonempty existing profile must be migrated first.
4. Inspect the summary and `%TEMP%\DevSetup-*.log` and resolve failures or manual actions. Reopen PowerShell and check the profile, prompt, modules, apps and config links. Link targets receive timestamped backups; Explorer restarts only after relevant settings change.
5. Restore WSL data from its separate backup if applicable, then verify the saved `.wslconfig` and distro settings. Reapply Copilot/WinML preferences, download the listed models, and complete `manual-notes.md`. When safe, restart WSL yourself after configuration changes; `wsl --shutdown` stops all running distributions. Keep the old machine or its backup until the new setup is verified.

Options: `-SkipApps`, `-SkipRust`, `-SkipRuby`, `-SkipModules`, `-SkipSettings`, `-SkipLinks`, `-SkipWsl`, `-SkipPosh`; `-UpdateApps` upgrades only curated apps. Cargo crates, gems and shared modules are not automatically upgraded. Exit code 1 means failure; 2 means manual actions remain. A dry run returns 0 unless it fails.

Windows Backup complements this kit for theme, wallpaper, language, Wi-Fi and Store apps. It does not replace your separate dev-data backup. A complete fresh-VM restore has not been validated; test on a disposable VM before a disk wipe.

## Tests

With Pester 5 installed, run `.\Test-Toolkit.ps1` in PowerShell 7 and Windows PowerShell 5.1. Tests use temporary fixtures and mocks; they do not install software or change real machine settings.
