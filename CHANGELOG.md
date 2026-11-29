# Changelog

All notable changes to this project are listed here.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [Semantic Versioning](https://semver.org/).

## [2.0.0] - 2026-11-23

Everything is now one program: `WinPkgScan.exe`, or `WinPkgScan.ps1` for PowerShell. The old scripts and `.bat` files are gone, so scripts or shortcuts that call them need the new commands below.

### Added
- **WinPkgScan.exe:** the whole tool in one file, built from `WinPkgScan.ps1` with PS2EXE. Double-click it to open the app, or run a command from a terminal. It is not code-signed, so Windows SmartScreen may warn the first time.
- **Commands** in place of the separate scripts:
  - `WinPkgScan` opens the app.
  - `WinPkgScan scan` (was `Find-OrphanedAppxFolders.ps1`).
  - `WinPkgScan delete` (was `Remove-OrphanedAppxFolders.ps1`).
  - `WinPkgScan restore` (was `Restore-OrphanedAppxFolders.ps1`).
  - `WinPkgScan schedule` (was `Register-WinPkgScanSchedule.ps1`).
  - `WinPkgScan install` and `WinPkgScan uninstall` (was `Install.ps1`).
  - `WinPkgScan help`, `WinPkgScan help <command>` and `WinPkgScan version`.
- The release has `WinPkgScan.exe` on its own as well as in the zip.
- Tests for the commands, and for `WinPkgScan.exe` on Windows when it was built.

### Changed
- The repository is sorted into folders: `src` (the program and the web installer), `module`, `build`, `tests` and `assets`.
- The one-line installer moved to `src/web-install.ps1`:
  `irm https://raw.githubusercontent.com/leaurix/WinPkgScan/main/src/web-install.ps1 | iex`
- The PowerShell Gallery module has one command, `Invoke-WinPkgScan`, with the alias `WinPkgScan`, in place of the six it had.
- Shortcuts, the Settings > Apps entry and the scheduled scan run the new commands. Installing over version 1 removes the old scripts and `.bat` files, and moves the shortcuts and scheduled scan to the new commands.
- `.gitattributes` and `.gitignore` were redone: PowerShell files keep CRLF line endings, text files LF, and images and the `.exe` are binary.

### Removed
- `Find-OrphanedAppxFolders.ps1`, `Remove-OrphanedAppxFolders.ps1`, `Restore-OrphanedAppxFolders.ps1`, `Register-WinPkgScanSchedule.ps1`, `WinPkgScan-App.ps1` and `Install.ps1`: they are commands of `WinPkgScan` now.
- `WinPkgScan.bat`, `WinPkgScan-App.bat` and `Install.bat`, with the numbered menu and dragging a CSV onto the `.bat`. Use the app, or `WinPkgScan delete -CsvPath <file>`.
- The `docs` folder: its images are in `assets`.
- Unused code: history helpers the app and the restore script never called, and two unused control names in the app.

## [1.9.0] - 2026-11-06

### Added
- **Scheduled scans:** daily or weekly, set in the app's Settings or with `Register-WinPkgScanSchedule.ps1` (also `WinPkgScan.bat schedule` and the module command `Register-WinPkgScanSchedule`). It runs for you only, while you are signed in, with no administrator rights. The scan is read-only and shows a Windows notification when new orphaned folders are found; clicking it opens the report.
  - `-Notify` on the scanner shows that notification.
- **Smarter results:** every folder gets the app name and publisher worked out from its name (with friendly names for common Microsoft apps), and advice: **Likely safe**, **Check first** or **Keep**, with the reason.
  - New `DisplayName`, `Publisher` and `Advice` columns at the end of the CSV, and in the text and HTML reports.
  - A **Likely safe to remove** total in the summary, the report and an app card.
  - In the app: a **Likely safe to remove** view, **Group by publisher**, and filtering by app or publisher.
- **Restore any past delete:** select it in the History tab and click **Restore selected delete**. The remover now records each delete log in the history; older entries are matched to the app's logs by time.
- **Right-click menu** in the app's results: open folder, copy path, copy name, mark, unmark, and **exclude this folder**.
- **One-line install and update:** `irm https://raw.githubusercontent.com/leaurix/WinPkgScan/main/web-install.ps1 | iex` downloads the latest release, checks its SHA256 checksum and installs it. Nothing is installed if the checksum does not match.
- **Update check:** the app asks GitHub once a day whether a newer version is out and shows an **Update** button. It can be turned off in Settings.
- Drag a marked CSV onto `WinPkgScan.bat` to remove its folders.
- The app's self-test reports each part on its own, so a failure says where it happened.
- Tests for the schedule (with a real task on Windows), the web installer, the advice and names, notifications, restoring any delete and the update check.

### Changed
- **One exclude list:** `%LOCALAPPDATA%\WinPkgScan\exclude.txt`, used by the app, the menu (option 7) and the scripts. Installing moves the patterns from an old `WinPkgScan.exclude.txt` into it.
- Uninstalling also removes the scheduled scan.
- The restore history records which delete was restored, and the History tab shows it.

### Removed
- `Run-Scan.bat`, `Run-Scan-Unattended.bat` and `Run-Delete.bat`: `WinPkgScan.bat` does the same (`scan`, `delete`, or drag a CSV onto it). Installing removes them from an older install.
- `WinPkgScan.exclude.txt` is no longer shipped. An existing one next to the scripts is still read.
- The **Other folders** card in the app. Other folders are still listed in **All folders**.

### Fixed
- Wording that still called the app a preview, and README examples that used 1.7.0.

## [1.8.0] - 2026-11-03

### Added
- **Install.bat:** installs WinPkgScan for you in `%LOCALAPPDATA%\Programs\WinPkgScan`, with a **WinPkgScan** shortcut in the Start menu and on the desktop, and an entry in **Settings > Apps** to uninstall it. No administrator rights needed. Run it again from a newer download to update; your exclude list is kept.
  - `Install.bat -Uninstall` (or Settings > Apps) removes only the WinPkgScan files and keeps your history and settings. `-RemoveData` removes those too.
  - Options: `-NoDesktopShortcut`, `-NoShortcuts`, `-InstallPath`, `-WhatIf`.
- **PowerShell Gallery module:** `Install-Module WinPkgScan -Scope CurrentUser`, then `Find-OrphanedAppxFolders`, `Remove-OrphanedAppxFolders`, `Restore-OrphanedAppxFolders`, `Install-WinPkgScan` and `Start-WinPkgScanApp` work from any PowerShell prompt, with the same options and help as the scripts. Each tagged release publishes it automatically once the `PSGALLERY_API_KEY` secret is set.
- **App: Settings:**
  - your exclude list, edited in the app and saved in `%LOCALAPPDATA%\WinPkgScan\exclude.txt`;
  - the "skip folders changed in the last 30 days" rule;
  - administrator checks (Auto, On or Off);
  - theme: System, Light or Dark.
- **App: dark mode.** Follows the Windows app mode by default, title bar included.
- **App: History tab** with every scan, removal and restore, the totals, and a chart of the space freed over time.
- **App: live progress.** The progress bar and status show how many folders have been scanned.
- App icon (`WinPkgScan.ico`) for the window, the shortcuts and Settings > Apps.
- `-ProgressLines` on the scanner, used by the app for its progress bar.
- Tests for the installer (on any system, plus real shortcuts and the Settings entry on Windows), the module, the app settings, themes, progress and history, and the new script behaviour.

### Changed
- **The app is no longer a preview.**
- **No more "Press Enter to exit" from a PowerShell prompt.** The scripts only wait at the end when they opened their own window (a batch file or "Run with PowerShell"). `-NoPause` still turns it off completely.
- The scanner and remover also read your own exclude list in `%LOCALAPPDATA%\WinPkgScan\exclude.txt`, as well as `WinPkgScan.exclude.txt` next to the scripts. `-ExcludeFile` still uses only the file given.
- The release zip includes `Install.bat`, `Install.ps1` and `WinPkgScan.ico`.
- CI jobs have time limits, so a stuck run fails instead of running for hours.

## [1.7.0] - 2026-10-14

### Added
- **WinPkgScan app (preview):** `WinPkgScan-App.bat` opens a window to scan (or scan as administrator), see the results with summary cards, tick orphaned folders, preview, move them to the Recycle Bin and restore the last delete. It runs the same scripts, so every safety check still applies, and keeps its own files in `%LOCALAPPDATA%\WinPkgScan\app`. Double-click a row to open its folder.
- **Scan history** in `%LOCALAPPDATA%\WinPkgScan\history.json`:
  - Folders that are **new since the last scan** are flagged: a `New` column in the CSV, a badge in the HTML report, a line in the text report, and a view in the app.
  - **Space freed with WinPkgScan** is totalled from every removal, minus restores, and shown in the scanner summary, the HTML report and the app.
  - Keeps the last 50 scans. An unreadable history file is kept as `history.json.bad` and started again.
  - `-NoHistory` on the scanner, remover and restore to leave it untouched.
- Menu option 9 in `WinPkgScan.bat` opens the app.
- Tests for the app's logic (on any system), a Windows self-test that builds the real window, and tests for the history.

### Changed
- The release zip includes `WinPkgScan-App.ps1` and `WinPkgScan-App.bat`.

## [1.6.0] - 2026-10-08

### Added
- **Mark folders in the HTML report:** tick orphaned folders and click **Save marked CSV**. No Excel needed. Includes "mark all shown", which respects the filter, and a running count and size.
- **`WinPkgScan.bat` menu:** scan, scan as administrator, open the report, preview, delete, restore, edit exclusions and help, in one place. Also runs `scan`, `preview`, `delete` and `restore` directly for scripts.
- **`Restore-OrphanedAppxFolders.ps1`:** puts recycled folders back from the Recycle Bin using the delete log. Supports `-WhatIf` and `-Name`. Skips a folder if something already exists at its path.
- **Administrator checks** (`-AdminChecks Auto|On|Off`, on both scanner and remover): when elevated, apps still registered to you in an unfinished state (staged or pending) are kept out of the results and never deleted. Folders get notes such as "Provisioned" or "Installed for 2 other users".
- New `Notes` column in the CSV, text report and HTML report.
- The remover finds the CSV itself: the newest of `Orphaned-Appx-Packages.csv` and `WinPkgScan-marked*.csv` on the Desktop and in Downloads (`-SearchFolder` to change).
- Screenshot of the HTML report in the README.
- Dependabot keeps the GitHub Actions versions up to date.

### Changed
- Package lookup now includes every package type (optional, resource, bundle), so fewer folders are wrongly flagged. Falls back if the filter is not supported.
- CSV files are read with their real encoding (UTF-8 with or without BOM, UTF-16, or Excel's ANSI code page), so folder paths with letters like n-tilde work.
- The release zip includes `WinPkgScan.bat` and `Restore-OrphanedAppxFolders.ps1`.

## [1.5.0] - 2026-10-07

### Added
- **HTML report** (`-Html`): a sortable, searchable report with summary tiles, in light and dark mode. `-Open` opens it in your browser.
- **Exclusions:** `-Exclude` (wildcards) and a `WinPkgScan.exclude.txt` file next to the scripts. Excluded folders are left out of the scan and are never deleted by the remover.
- **Windows component protection:** folders from the Windows publisher (`_cw5n1h2txyewy`) and `windows_ie_ac_*` are shown in their own "Windows components (keep)" group. The remover skips them unless `-IncludeWindowsComponents` is used.
- `-ExcludeFile` on both scripts to use a different exclude file.
- Tests for exclusions, Windows components and the HTML report.

### Changed
- `Run-Scan.bat` also saves the HTML report, and opens it when double-clicked.
- The scanner summary, report and CSV include the new Windows components group and the excluded count.
- The release zip includes `WinPkgScan.exclude.txt`.

## [1.4.0] - 2026-10-06

### Added
- `Remove-OrphanedAppxFolders.ps1`: deletes only the folders marked `Yes` in the Delete column of the scanner's CSV.
  - Moves folders to the Recycle Bin by default. `-Permanent` deletes them instead.
  - Asks before each folder. `-WhatIf` previews without changing anything. `-Force` skips the prompts for unattended runs.
  - Re-checks every folder before deleting: it must be directly inside the current user's Packages folder, match its CSV row, still exist, not be or contain a link or junction, not be registered to an installed app, be package-named (unless `-IncludeOtherFolders`), and not be modified in the last 30 days (`-MinAgeDays`).
  - Stops without deleting anything if the installed package list cannot be read.
  - Writes a log CSV of every action and reports the space freed.
  - Reads CSVs saved by Excel with `;` as the separator.
- `Run-Delete.bat`: double-click, or drag a CSV onto it.
- Pester tests for every delete safety check, plus Windows tests for the Recycle Bin and the batch files.

### Changed
- The scanner CSV has a new empty `Delete` column as its first column.
- `Run-Scan.bat` now always saves the CSV, so scan, review and delete work by double-click.
- The release zip includes `Remove-OrphanedAppxFolders.ps1` and `Run-Delete.bat`.

## [1.3.0] - 2026-10-06

### Added
- Pester test suite (`tests/`): unit tests with mocked AppX data, plus Windows-only integration tests that run the real `Get-AppxPackage` and `Run-Scan-Unattended.bat`.
- PSScriptAnalyzer lint with `PSScriptAnalyzerSettings.psd1`.
- `build.ps1` to run lint and tests locally or in CI.
- GitHub Actions workflow: lint on Ubuntu, tests on Windows with PowerShell 5.1 and 7.
- Release workflow: pushing a version tag runs CI, then publishes a GitHub Release with a ready-to-use zip and its SHA256 checksum.
- `build.ps1 -Task Package`: builds the release zip and checks the tag matches the script version, the CHANGELOG has a section for it, and the scripts have CRLF line endings.
- `.gitignore`.

### Fixed
- Lint findings: inaccessible folders are now logged with `-Verbose` instead of being silently ignored.

## [1.2.0] - 2026-10-05

### Added
- Unmatched folders are split into **Orphaned package folders** and **Other folders** (not package-named, e.g. `windows_ie_ac_001`), each with its own count and size.
- Last-modified date per folder (newest file inside it), shown in the console, report and CSV.
- `-Csv` switch: saves results as a CSV next to the text report.
- Comment-based help (`Get-Help .\Find-OrphanedAppxFolders.ps1`).
- Version number shown in the console and report.
- `.gitattributes` to keep CRLF line endings for `.bat` and `.ps1` files.
- `LICENSE` (MIT) and this changelog.

## [1.1.0] - 2026-10-05

### Added
- `Run-Scan.bat` (double-click) and `Run-Scan-Unattended.bat` (Task Scheduler) launchers.
- `-NoPause` switch for unattended runs.
- `-ReportPath` parameter for a custom report location.
- PowerShell 7+ support.
- Total leftover size, user, computer and timestamp in the report.
- Exit codes: `0` on success, `1` on error.

### Fixed
- Scan now aborts if `Get-AppxPackage` fails or returns no packages, instead of flagging every folder.
- Report is saved to the real Desktop, including OneDrive-redirected Desktops.
- Console results table no longer disappears when output is redirected.
- Registered package count no longer includes entries with a blank name.
- Script saved with a `.ps1` extension.

## [1.0.0]

### Added
- Initial release: read-only scan of `%LOCALAPPDATA%\Packages` with a text report.
