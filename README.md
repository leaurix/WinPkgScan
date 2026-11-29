# WinPkgScan

![CI](https://github.com/leaurix/WinPkgScan/actions/workflows/ci.yml/badge.svg)
![Release](https://img.shields.io/github/v/release/leaurix/WinPkgScan)

Finds leftover app folders in `%LOCALAPPDATA%\Packages` whose app is no longer installed for the current Windows user, and lets you remove the ones you choose, safely.

- **Scanning is read-only.** Each folder is listed with its size and last-modified date, in a text report, a CSV and an HTML report.
- **You choose what goes.** Tick folders in the app or the HTML report, or mark them in the CSV.
- **Every marked folder is checked again,** moved to the Recycle Bin, and logged.
- **Restore puts them back** from the Recycle Bin, using that log.
- **The app** does all of this in one window. It names each app, says which folders are likely safe to remove, can scan on a schedule and tells you when new leftovers appear.

Everything is in one program: `WinPkgScan.exe`, or `WinPkgScan.ps1` for PowerShell.

![HTML report](assets/report.png)

## Download

1. Download `WinPkgScan.exe` from the [latest release](https://github.com/leaurix/WinPkgScan/releases/latest).
2. Double-click it to open the app. To install it with Start menu and desktop shortcuts, see [Installing](#installing).

`WinPkgScan.exe` is not code-signed, so Windows SmartScreen may say it "protected your PC" the first time. Click **More info** > **Run anyway**. If you prefer to see the code you run, use `WinPkgScan.ps1` from the zip or the one-line install below: it is the same program as a PowerShell script.

The release also has `WinPkgScan-vX.Y.Z.zip` with `WinPkgScan.exe`, `WinPkgScan.ps1`, the icon, README and LICENSE. Right-click the zip > **Properties** > tick **Unblock** > **OK** before extracting it. To check the zip is intact, the hash must match the `.sha256` file on the release page:

```powershell
Get-FileHash .\WinPkgScan-v2.0.0.zip -Algorithm SHA256
```

### In one line

Paste this into PowerShell. It downloads the latest release, checks its SHA256 checksum, installs it and starts the app. Run it again to update.

```powershell
irm https://raw.githubusercontent.com/leaurix/WinPkgScan/main/src/web-install.ps1 | iex
```

Nothing is installed if the checksum does not match. You can read [web-install.ps1](src/web-install.ps1) first.

### From the PowerShell Gallery

```powershell
Install-Module WinPkgScan -Scope CurrentUser

WinPkgScan                          # open the app
WinPkgScan scan -Csv -Html -Open    # scan from the prompt
WinPkgScan install                  # add the Start menu and desktop shortcuts
WinPkgScan help scan                # every option of a command
Update-Module WinPkgScan            # update later
```

If PowerShell asks to install the NuGet provider or to trust PSGallery, answer `Y`. `Invoke-WinPkgScan` is the full name of the `WinPkgScan` command.

## Why

When a Microsoft Store (AppX/MSIX) app is removed, its data folder in `AppData\Local\Packages` is sometimes left behind. Over time these folders can take up significant disk space. WinPkgScan finds them and lets you clean them up safely.

## Commands

Run `WinPkgScan` with no command to open the app, or give it a command:

| Command | What it does |
|---|---|
| `WinPkgScan` | Opens the app. |
| `WinPkgScan scan` | Scans for leftover folders (read-only). |
| `WinPkgScan delete` | Removes the folders marked in the CSV (Recycle Bin, checked again first). |
| `WinPkgScan restore` | Puts removed folders back from the Recycle Bin. |
| `WinPkgScan schedule` | Turns the scheduled scan on or off. |
| `WinPkgScan install` | Installs it with Start menu and desktop shortcuts. |
| `WinPkgScan uninstall` | Removes it again. |
| `WinPkgScan help <command>` | Shows every option of a command. |
| `WinPkgScan version` | Shows the version. |

How to run them, in PowerShell, from the folder with the file:

```powershell
.\WinPkgScan.exe scan -Csv -Html -Open
```

Or with the script:

```powershell
powershell -ExecutionPolicy Bypass -File .\WinPkgScan.ps1 scan -Csv -Html -Open
```

`-ExecutionPolicy Bypass` applies to this run only and does not change your system settings. The examples below write just `WinPkgScan`: use whichever of the two you have, or the module command.

Exit codes: `0` on success, `1` on an error, `2` for an unknown command or option.

## The app

Start **WinPkgScan** from the Start menu (after installing), or double-click `WinPkgScan.exe`.

1. **Scan** (or press F5), or **Scan as administrator** for the extra checks. The bar at the bottom shows how many folders have been scanned.
2. The cards show orphaned folders, how many are **likely safe to remove**, folders **new since the last scan**, Windows components, and the space freed with WinPkgScan so far.
3. Each folder shows the **app** it belonged to, its **publisher**, and **advice** (hover over it to see why):
   - **Likely safe:** the app is not installed and nothing in the folder changed for 90 days or more.
   - **Check first:** changed recently, Windows may reinstall the app, or it is not named like an app package.
   - **Keep:** part of Windows.
4. **Show** switches between orphaned folders, new folders, all folders and **likely safe to remove**. **Filter** finds an app, publisher, folder or note. **Group by publisher** groups the list.
5. Tick the orphaned folders to remove, or **Mark all shown**. Windows components and other folders cannot be ticked. Right-click a row to open its folder, copy its path or name, mark it, or **exclude** it from future scans.
6. **Preview** shows what would happen. Nothing is changed.
7. **Move to Recycle Bin** asks first, then removes the marked folders with every safety check, shows what was done and skipped, and scans again.
8. **Restore last delete** puts the folders from the app's last delete back. To restore an earlier one, use the History tab.

When a new version is out, an **Update** button appears at the top. It opens the download page.

The app runs the same commands as the command line, so the results and the safety checks are the same. It keeps its own scan, logs and report in `%LOCALAPPDATA%\WinPkgScan\app` and does not touch the files on your Desktop. **Open HTML report** opens the app's report.

### Settings

| Setting | What it does |
|---|---|
| **Skip folders changed in the last ... days** | A folder with anything changed more recently is never removed. Default `30`. `0` turns it off. |
| **Administrator checks** | `Auto` runs them when the scan runs as administrator, `On` always tries them, `Off` never does. |
| **Theme** | `System` follows the Windows app mode. Or always `Light` or `Dark`. |
| **Scheduled scan** | `Off`, `Daily` or `Weekly`, at the time you choose. See [Scheduled scans](#scheduled-scans). |
| **Check for new versions** | Asks GitHub once a day whether a newer release is out. Nothing is downloaded. |
| **Exclude list** | Folders matching a line are left out of scans and never removed. |

Settings are saved in `%LOCALAPPDATA%\WinPkgScan\settings.json`, and the exclude list in `%LOCALAPPDATA%\WinPkgScan\exclude.txt`. Every command reads that exclude list too, so it applies everywhere.

### History

The **History** tab lists every scan, removal and restore, with the totals and a chart of the space freed over time. It reads the [scan history](#scan-history), so runs from the command line are included.

To undo any earlier delete, select it and click **Restore selected delete**. Folders that are still in the Recycle Bin go back where they were.

## Scheduled scans

WinPkgScan can scan by itself, daily or weekly, while you are signed in. Turn it on in the app's **Settings**, or:

```powershell
WinPkgScan schedule -Frequency Weekly -Day Sunday -Time 19:00
WinPkgScan schedule -Show          # what is scheduled, and the next scan
WinPkgScan schedule -Frequency Off
```

- The scan is read-only. It never removes anything.
- When it finds orphaned folders that were not there at the last scan, you get a Windows notification. Click it to open the HTML report, or open the app to review them.
- If the computer is off at that time, the scan runs as soon as possible afterwards.
- It runs WinPkgScan from the folder you scheduled it from. After moving that folder, schedule it again. Uninstalling removes it.
- No administrator rights are needed. It is a normal task in Task Scheduler, named **WinPkgScan scheduled scan**.

## Installing

`WinPkgScan install` installs WinPkgScan for you only. No administrator rights are needed.

- Copies the files to `%LOCALAPPDATA%\Programs\WinPkgScan`.
- Adds a **WinPkgScan** shortcut to the Start menu and the desktop.
- Adds WinPkgScan to **Settings > Apps**, so you can uninstall it there.

To update, run `install` from a newer download, or the [one-line install](#in-one-line) again. Files from older versions are removed, and a scheduled scan from version 1 is moved to the new version.

```powershell
WinPkgScan install                       # install or update
WinPkgScan install -Launch               # then start the app
WinPkgScan install -NoDesktopShortcut    # Start menu shortcut only
WinPkgScan uninstall                     # remove it (or use Settings > Apps)
WinPkgScan uninstall -RemoveData
```

Uninstalling removes only the WinPkgScan files, the shortcuts, the Settings entry and the scheduled scan. Your history, settings and exclude list in `%LOCALAPPDATA%\WinPkgScan` are kept unless you add `-RemoveData`. `-WhatIf` shows what would happen, and `-InstallPath` installs somewhere else.

## Quick start (command line)

1. **Scan:** `WinPkgScan scan -Csv -Html -Open` saves the report, CSV and HTML to your Desktop and opens the HTML report.
2. **Mark:** in the HTML report, tick the orphaned folders to remove and click **Save marked CSV**. It goes to your Downloads folder.
3. **Preview:** `WinPkgScan delete -WhatIf` shows what would be removed. Nothing is changed.
4. **Delete:** `WinPkgScan delete`. Answer `Y` for each folder, or `A` for all. Folders go to the Recycle Bin.
5. **Undo:** `WinPkgScan restore` puts the folders from the last delete back.

Prefer Excel? Open `Orphaned-Appx-Packages.csv` from the Desktop, type `Yes` in the **Delete** column, save it as CSV and close Excel. `delete` uses whichever marked file is newest.

## How scanning works

1. Reads every package registered for the current user (`Get-AppxPackage`, all package types).
2. Lists every folder in `%LOCALAPPDATA%\Packages`.
3. Skips any folder whose name matches a registered Package Family Name (case-insensitive), e.g. `Microsoft.WindowsStore_8wekyb3d8bbwe`.
4. Leaves out folders matching your exclude patterns.
5. Sorts the remaining folders into three groups:
   - **Orphaned package folders:** named like a package (`Name_` plus a 13-character publisher ID) but not registered. These are the main cleanup candidates.
   - **Windows components (keep):** from the Windows publisher (`_cw5n1h2txyewy`) or `windows_ie_ac_*`. Shown so you can see them. `delete` will not remove them.
   - **Other folders:** not named like a package. Often used by Windows. Listed separately for review.
6. Calculates each folder's size and last-modified date (newest file inside it), and sorts each group largest first.
7. Works out the app name and publisher from the folder name, and gives each folder advice: **Likely safe**, **Check first** or **Keep**.
8. Prints the results and writes a text report, plus a CSV and an HTML report if asked.

### Scan history

Each scan is remembered in `%LOCALAPPDATA%\WinPkgScan\history.json` (the last 50 scans):

- Folders found now that were not there last time are **new**: `New` is `Yes` in the CSV, they get a **New** badge in the HTML report, and the summary says how many.
- Every removal adds to **Freed with WinPkgScan**, and every restore takes away from it.

Use `-NoHistory` on any command to leave the history untouched. Delete the file to start again.

### Administrator checks

Run the scan as administrator for two extra checks:

- **Unfinished registrations:** apps that Windows still has registered to you in an unfinished state, such as staged or pending, are kept out of the results. A normal scan cannot see these.
- **Notes:** each folder gets notes such as **Provisioned (Windows may reinstall it)** or **Installed for 2 other users**. These help you decide. They do not block removal, because a folder in your profile is only used by you.

They run automatically when the scan runs as administrator. Use `-AdminChecks Off` to skip them, or `-AdminChecks On` to try them anyway. If they fail, the scan carries on with a warning.

### Scan options

| Parameter | Description |
|---|---|
| `-NoPause` | Never wait for Enter at the end. Without it, WinPkgScan only waits when it opened its own window, never in an open PowerShell or Command Prompt window. |
| `-ReportPath <path>` | Save the report to a custom location instead of the Desktop. |
| `-Csv` | Also save the results as a CSV next to the report. |
| `-Html` | Also save the HTML report next to the report. |
| `-Open` | Open the HTML report when the scan finishes. |
| `-Exclude <patterns>` | Leave out folders matching these names or wildcards, e.g. `-Exclude 'Contoso.*','*Teams*'`. |
| `-ExcludeFile <path>` | Use only this exclude file, instead of your list in `%LOCALAPPDATA%\WinPkgScan\exclude.txt`. |
| `-AdminChecks <Auto\|On\|Off>` | Administrator checks. `Auto` (default) runs them when elevated. |
| `-NoHistory` | Do not read or update the scan history. |
| `-Notify` | Show a Windows notification when new orphaned folders are found. Used by the scheduled scan. |
| `-ProgressLines` | Print `PROGRESS n/total name` for each folder. Used by the app. |

### Scan output

- **Console:** summary counts and sizes for each group, plus a table per group (folder, app, size, last modified, advice, notes).
- **Report file:** `Orphaned-Appx-Packages.txt` on your Desktop (OneDrive-redirected Desktops are detected), or the path given in `-ReportPath`.
- **CSV file:** same name with a `.csv` extension. Columns: `Delete` (empty, for you to fill in), `Category`, `FolderName`, `SizeMB`, `LastModified`, `FullPath`, `Status`, `Notes`, `New`, `DisplayName`, `Publisher`, `Advice`.
- **HTML report:** same name with a `.html` extension. Summary tiles, one table per group with the app, publisher and advice, click a column header to sort, a filter box, and tick boxes with **Save marked CSV** for orphaned folders. Follows your light or dark mode.

Example report entry:

```
Folder        : Contoso.SampleApp_abc123def4567
App           : Sample App (Contoso)
Advice        : Likely safe - App not installed, nothing changed for 966 days
Size          : 412.57 MB
Last Modified : 2024-03-15
Path          : C:\Users\You\AppData\Local\Packages\Contoso.SampleApp_abc123def4567
Status        : NOT CURRENTLY REGISTERED
Notes         : Provisioned (Windows may reinstall it)
```

## Excluding folders

To keep a folder out of the results for good, right-click it in the app and choose **Exclude this folder**, or add its name to your exclude list in the app's **Settings**. The list is `%LOCALAPPDATA%\WinPkgScan\exclude.txt`:

```text
# Lines starting with # are ignored
Contoso.MyApp_abc123def4567
Contoso.*
*Teams*
```

`*` matches anything and `?` matches one character. Matching ignores upper and lower case. `delete` reads the same list, so excluded folders are never removed, even if marked. For a one-off run, use `-Exclude` instead.

## Removing folders

Mark folders in the HTML report (**Save marked CSV**) or in the CSV (type `Yes` in the **Delete** column; `Y`, `True`, `1` and `X` also work). Then:

```powershell
WinPkgScan delete -WhatIf                          # preview only
WinPkgScan delete                                  # Recycle Bin, asks before each folder
WinPkgScan delete -CsvPath "C:\Temp\marked.csv"    # use this file
```

**Which file is used:** without `-CsvPath`, `delete` takes the newest of `Orphaned-Appx-Packages.csv` and `WinPkgScan-marked*.csv` on your Desktop and in your Downloads folder, and shows which one. CSV files saved by browsers, PowerShell or Excel (any encoding, `,` or `;` separator) are all read correctly.

### Safety checks

Every marked folder is checked again just before it is removed. It is **skipped** if:

- it is not directly inside `%LOCALAPPDATA%\Packages` of the current user, or its `FolderName` and `FullPath` do not match
- it no longer exists, it is a link or junction, or it contains one (links are never followed)
- it is registered to an installed app right now, or (as administrator) still known to Windows for you in an unfinished state
- it matches an exclude pattern
- it is a Windows component, unless you use `-IncludeWindowsComponents` (not recommended)
- it is not package-named (an "Other folder"), unless you use `-IncludeOtherFolders`
- anything inside it changed in the last 30 days (change with `-MinAgeDays`)

If the list of installed packages cannot be read, nothing is removed.

### Delete options

| Parameter | Description |
|---|---|
| `-CsvPath <path>` | The CSV to read. See "Which file is used" above. Can be given first without the name. |
| `-SearchFolder <folders>` | Where to look when `-CsvPath` is not given. Defaults to Desktop and Downloads. |
| `-WhatIf` | Show what would be removed. Nothing is changed. |
| `-Permanent` | Delete permanently instead of moving to the Recycle Bin. Cannot be restored. |
| `-Force` | Do not ask before each folder. Needed for unattended runs. |
| `-MinAgeDays <n>` | Skip folders with anything changed in the last `n` days. Default `30`. `0` turns this off. |
| `-IncludeOtherFolders` | Also allow folders that are not package-named. |
| `-IncludeWindowsComponents` | Also allow Windows component folders. Not recommended. |
| `-Exclude <patterns>` | Never delete folders matching these names or wildcards. |
| `-ExcludeFile <path>` | Use only this exclude file, instead of your exclude list. |
| `-AdminChecks <Auto\|On\|Off>` | Administrator checks. `Auto` (default) runs them when elevated. |
| `-LogPath <path>` | Where to save the log. Defaults to `WinPkgScan-DeleteLog-<date-time>.csv` next to the input CSV. |
| `-NoHistory` | Do not add this run to the scan history. |
| `-NoPause` | Never wait for Enter at the end. |

### Delete output

- **Console:** one line per marked folder (`Recycled`, `Deleted`, `WhatIf`, `Skipped` or `Failed`, with the reason), then a summary with the space freed.
- **Log CSV:** columns `Time`, `Action`, `FolderName`, `SizeMB`, `FullPath`, `Reason`. `restore` reads this file.
- **Exit code:** `0` if nothing failed (skipped folders are not failures), `1` on an error or a failed delete.

## Restoring folders

```powershell
WinPkgScan restore -WhatIf              # what would be restored
WinPkgScan restore                      # restore from the newest delete log
WinPkgScan restore -Name 'Contoso.*'    # only some folders
```

It reads the newest `WinPkgScan-DeleteLog-*.csv` on your Desktop or in your Downloads folder (or `-LogPath`) and puts every `Recycled` folder back where it was. A folder is skipped if something already exists at its path, or if it is no longer in the Recycle Bin. Folders removed with `-Permanent` cannot be restored. You can always restore by hand from the Recycle Bin too.

## Limitations

- Scans the current user only. Other user profiles are not checked.
- A flagged folder is a candidate, not a confirmed orphan. Check each folder before marking it, and use the preview first.
- Files WinPkgScan cannot access are skipped, so reported sizes may be lower than actual.
- If the installed package list cannot be read, the scan stops instead of flagging every folder, and `delete` stops without removing anything.
- Windows deletes a folder permanently, instead of recycling it, if it is too large for the Recycle Bin. The size limit is set per drive in the Recycle Bin's properties.
- Close the CSV in Excel before deleting. Excel locks the file while it is open.

## Safety

Scanning only reads and reports. `delete` removes only what you mark, checks each folder again first, uses the Recycle Bin by default, and logs everything so it can be restored. Removing folders is still your decision: check before you mark a folder, and preview first. An old last-modified date is a good sign a folder is unused, but it is not proof.

## Requirements

- Windows 10 or 11
- `WinPkgScan.exe` uses the built-in Windows PowerShell 5.1. `WinPkgScan.ps1` runs in Windows PowerShell 5.1 or PowerShell 7+.
- No administrator rights needed (they add the extra checks above)

## Repository layout

| Folder | What is in it |
|---|---|
| `src/` | `WinPkgScan.ps1`, the whole program, and `web-install.ps1`, the one-line installer. |
| `module/` | The PowerShell Gallery module (`WinPkgScan.psd1` and `WinPkgScan.psm1`). |
| `build/` | `build.ps1` (lint, tests, `.exe` and release zip) and the PSScriptAnalyzer settings. |
| `tests/` | Pester tests, one file per command plus the app, installer, module and web installer. |
| `assets/` | The icon and the images in this README. |
| `.github/` | CI, release and Dependabot settings. |

Upgrading from version 1? The old scripts and `.bat` files are now commands: `Find-OrphanedAppxFolders.ps1` is `WinPkgScan scan`, `Remove-OrphanedAppxFolders.ps1` is `delete`, `Restore-OrphanedAppxFolders.ps1` is `restore`, `Register-WinPkgScanSchedule.ps1` is `schedule`, `Install.ps1` / `Install.bat` is `install`, and `WinPkgScan-App.bat` is `WinPkgScan` with no command. Installing removes the old files.

## Development

Install the tools once:

```powershell
Install-Module PSScriptAnalyzer, Pester -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module ps2exe -Scope CurrentUser    # only to build WinPkgScan.exe
```

Run lint and tests:

```powershell
./build/build.ps1                                # lint + tests
./build/build.ps1 -Task Lint                     # PSScriptAnalyzer only
./build/build.ps1 -Task Test                     # Pester only
./build/build.ps1 -Task Exe                      # build out/WinPkgScan.exe (Windows PowerShell)
./build/build.ps1 -Task Package -Tag v2.0.0      # build the release zip, the .exe and the module into out/
```

- **Unit tests** mock `Get-AppxPackage` and use a fake Packages folder, so they run on any OS. Deletion is tested for real on the fake folders.
- **Integration tests** (tag `Integration`) run only on Windows. They scan the real user packages, recycle and restore a folder through the real Recycle Bin, run `WinPkgScan.exe` when it was built, and build the app's window (`WinPkgScan.ps1 app -SelfTest`).
- **App tests** load the program with `WinPkgScan.ps1 load`, which defines its functions without running a command, so the app's logic is tested on any system. On Windows, `app -SelfTest` also builds the settings window, both themes, the history chart and the progress bar.
- **Installer tests** install, update and uninstall in a test folder on any system. On Windows they also check real shortcuts and a Settings > Apps entry, in test locations.
- **Module tests** build the PowerShell Gallery module the same way the release does, import it and run its commands.
- **Schedule tests** mock Task Scheduler on any system. On Windows they add, read back and remove a real task under a test name.
- **Web installer tests** feed it a release zip built from the repo, and check that a wrong checksum installs nothing.
- **CI** (`.github/workflows/ci.yml`) runs on every branch push and pull request: lint on Ubuntu, tests on Windows with PowerShell 5.1 (with `WinPkgScan.exe` built) and 7. Test results are uploaded as a build artifact.
- **Dependabot** (`.github/dependabot.yml`) opens a pull request when a GitHub Action used by the workflows has a new version.

### Releasing

1. Update the version in `src/WinPkgScan.ps1` (the `Version:` help line and `$ScriptVersion`) and `ModuleVersion` in `module/WinPkgScan.psd1`.
2. Add a `## [X.Y.Z] - YYYY-MM-DD` section at the top of `CHANGELOG.md`.
3. Merge to `main` through a pull request, with CI green.
4. Tag and push:

   ```powershell
   git checkout main
   git pull
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

The **Release** workflow (`.github/workflows/release.yml`) then runs the full CI. If CI passes, it builds `WinPkgScan.exe`, the zip (`WinPkgScan.exe`, `WinPkgScan.ps1`, the icon, README and LICENSE) and a SHA256 checksum, and publishes a GitHub Release with the zip and the `.exe`. The release notes come from the CHANGELOG. Then it publishes the module to the PowerShell Gallery. The release fails if the tag does not match the script version or the CHANGELOG has no section for it.

#### PowerShell Gallery setup (once)

1. Sign in at [powershellgallery.com](https://www.powershellgallery.com) with a Microsoft account.
2. Your name > **API Keys** > **Create**: name `WinPkgScan GitHub`, scope **Push new packages and package versions**, glob pattern `WinPkgScan`. Copy the key.
3. On GitHub: **Settings > Secrets and variables > Actions > New repository secret**, name `PSGALLERY_API_KEY`, paste the key.

Without the secret, the Gallery step is skipped with a notice and the GitHub Release still works. A version already on the Gallery is skipped, so re-running a release is safe. The key expires (365 days at most): create a new one and update the secret.

Do not create the release by hand on GitHub: the workflow makes it. If one was made by hand anyway, or a release run failed, go to **Actions > Release > Run workflow**, enter the tag (e.g. `v2.0.0`), and run it. It attaches the zip, checksum and `.exe` to the existing release and replaces its title and notes.

## License

MIT. See [LICENSE](LICENSE).
