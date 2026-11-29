<#
.SYNOPSIS
    WinPkgScan: finds leftover app folders of removed Microsoft Store apps
    in %LOCALAPPDATA%\Packages, and safely removes the ones you choose.

.DESCRIPTION
    One file with every feature. Run it as WinPkgScan.exe, or as
    WinPkgScan.ps1 with PowerShell:

      WinPkgScan                   open the app
      WinPkgScan scan [options]    scan for leftover folders (read-only)
      WinPkgScan delete [options]  remove the folders marked in the CSV
      WinPkgScan restore [options] put removed folders back from the Recycle Bin
      WinPkgScan schedule [options] turn the scheduled scan on or off
      WinPkgScan install [options] install with Start menu and desktop shortcuts
      WinPkgScan uninstall         remove it again
      WinPkgScan help [command]    show every option of a command
      WinPkgScan version           show the version

    Removing is always your choice: every marked folder is checked again,
    moved to the Recycle Bin, and can be restored.

.EXAMPLE
    WinPkgScan scan -Csv -Html -Open

.EXAMPLE
    WinPkgScan delete -WhatIf

.NOTES
    Version: 2.0.0
    https://github.com/leaurix/WinPkgScan
#>

param([string]$Command)

$ScriptVersion = "2.0.0"
$AppVersion    = $ScriptVersion

# ------------------------------------------------------------
# Where WinPkgScan runs from
# ------------------------------------------------------------

# As WinPkgScan.exe there is no script path: use the program's own path.
$WpsSelfPath = $PSCommandPath
if (-not $WpsSelfPath) {
    try { $WpsSelfPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
    catch { $WpsSelfPath = '' }
}
$WpsIsExe     = $WpsSelfPath -match '\.exe$' -and $WpsSelfPath -notmatch '(?i)\\(powershell|pwsh)\.exe$'
$WpsAppFolder = if ($WpsSelfPath) { Split-Path -Parent $WpsSelfPath } else { (Get-Location).ProviderPath }

# ------------------------------------------------------------
# Shared by all commands
# ------------------------------------------------------------

function Test-PauseAtEnd {
    # Pause at the end only when WinPkgScan opened its own console window
    # (double-clicked, or a shortcut), so you can read the result before it
    # closes. Never from an open PowerShell or Command Prompt window, the
    # module, the app, or with redirected input.
    param([bool]$NoPause)
    if ($NoPause) { return $false }
    try {
        if ([Console]::IsInputRedirected) { return $false }
        if (-not $WpsIsExe) {
            return ([Environment]::CommandLine.IndexOf([System.IO.Path]::GetFileName($WpsSelfPath), [StringComparison]::OrdinalIgnoreCase) -ge 0)
        }
        # WinPkgScan.exe: its own window when it is the only program in it.
        if (-not ('WinPkgScanApp.ConsoleInfo' -as [type])) {
            Add-Type -Namespace WinPkgScanApp -Name ConsoleInfo -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern uint GetConsoleProcessList(uint[] list, uint count);
'@
        }
        $list = New-Object 'uint32[]' 4
        return ([WinPkgScanApp.ConsoleInfo]::GetConsoleProcessList($list, 4) -eq 1)
    }
    catch {
        return $false
    }
}

function Exit-Script {
    # Ends the command with an exit code. Each command sets WpsPauseAtEnd.
    param([int]$Code = 0)
    if ($script:WpsPauseAtEnd) {
        Write-Host ""
        Read-Host "Press Enter to exit" | Out-Null
    }
    exit $Code
}

function Get-WindowsPowerShellPath {
    if ($env:SystemRoot) {
        $path = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (Test-Path -LiteralPath $path) { return $path }
    }
    return 'powershell.exe'
}

function Get-PowerShellPath {
    # The PowerShell running now, or Windows PowerShell when this is the .exe.
    if ($WpsIsExe) { return Get-WindowsPowerShellPath }
    try { return (Get-Process -Id $PID).Path } catch { return 'powershell.exe' }
}

function Find-WinPkgScanFile {
    # A file that ships next to WinPkgScan. In a copy of the repository the
    # script is in src\ and the icon in assets\, so look there too.
    param([string]$Name, [string]$Folder = $WpsAppFolder)
    $parent = Split-Path -Parent $Folder
    foreach ($dir in @($Folder, $parent, $(if ($parent) { Join-Path $parent 'assets' }))) {
        if (-not $dir) { continue }
        $path = Join-Path $dir $Name
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
    return Join-Path $Folder $Name
}

function Get-WinPkgScanCommand {
    # How to run a WinPkgScan command from a folder: with WinPkgScan.exe, or
    # with WinPkgScan.ps1 in PowerShell. Background runs prefer the script,
    # which can run without a window; shortcuts prefer the .exe.
    param(
        [string]$Folder = $WpsAppFolder,
        [string]$Command,
        [string[]]$Arguments = @(),
        [ValidateSet('Script', 'Exe')][string]$Prefer = 'Script',
        [switch]$Hidden,
        [switch]$Sta,
        [switch]$WindowsPowerShell
    )
    $exe = Join-Path $Folder 'WinPkgScan.exe'
    $ps1 = Join-Path $Folder 'WinPkgScan.ps1'
    $hasExe = Test-Path -LiteralPath $exe -PathType Leaf
    $hasPs1 = Test-Path -LiteralPath $ps1 -PathType Leaf
    if ($hasExe -and ($Prefer -eq 'Exe' -or -not $hasPs1)) {
        return [PSCustomObject]@{ FilePath = $exe; Arguments = (ConvertTo-ArgumentText (@($Command) + $Arguments)); IsExe = $true }
    }
    $front = @('-NoProfile', '-ExecutionPolicy', 'Bypass')
    if ($Sta) { $front += '-STA' }
    if ($Hidden) { $front += @('-WindowStyle', 'Hidden') }
    $shell = if ($WindowsPowerShell) { Get-WindowsPowerShellPath } else { Get-PowerShellPath }
    return [PSCustomObject]@{
        FilePath  = $shell
        Arguments = (ConvertTo-ArgumentText ($front + @('-File', $ps1, $Command) + $Arguments))
        IsExe     = $false
    }
}

function ConvertTo-CommandArgument {
    # Matches the options given after the command name to the command's
    # parameters. Passing them on as they are would lose switch values such
    # as -Csv:$false, so names and values are paired up here.
    # A switch can be followed by its value as a separate item: PowerShell
    # does that for -Csv:$false, and WinPkgScan.exe (PS2EXE) passes every
    # switch as "-Csv", $true.
    param([string]$Command, [string]$Name, [object[]]$Arguments)
    $meta = (Get-Command $Name).Parameters
    $named = @{}
    $positional = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $Arguments.Count) {
        $item = $Arguments[$i]
        $i++
        $text = if ($item -is [string]) { $item } else { $null }
        if ($text -and $text -match '^-([A-Za-z]\w*)(:(.*))?$') {
            $key = $Matches[1]
            $hasInline = [bool]$Matches[2]
            $inline = if ($hasInline) { $Matches[3] } else { '' }
            $found = @($meta.Values | Where-Object { $_.Name -eq $key -or $_.Aliases -contains $key })
            if ($found.Count -eq 0) { $found = @($meta.Values | Where-Object { $_.Name -like "$key*" }) }
            if ($found.Count -gt 1) { throw "Option -$key could mean $(($found | ForEach-Object { '-' + $_.Name }) -join ', ')." }
            if ($found.Count -eq 0) { throw "'$Command' has no option -$key. Run: WinPkgScan help $Command" }
            $p = $found[0]
            if ($p.SwitchParameter) {
                if ($inline -ne '') { $named[$p.Name] = [bool]::Parse(($inline -replace '^\$', '')) }
                elseif ($i -lt $Arguments.Count -and
                        ($Arguments[$i] -is [bool] -or $Arguments[$i] -is [System.Management.Automation.SwitchParameter])) {
                    $named[$p.Name] = [bool]$Arguments[$i]
                    $i++
                }
                else { $named[$p.Name] = $true }
            }
            elseif ($inline -ne '') { $named[$p.Name] = $inline }
            elseif ($i -lt $Arguments.Count) { $named[$p.Name] = $Arguments[$i]; $i++ }
            else { throw "Option -$($p.Name) needs a value." }
            continue
        }
        $positional.Add($item)
    }
    [PSCustomObject]@{ Named = $named; Positional = $positional.ToArray() }
}

# ------------------------------------------------------------
# Command: scan
# ------------------------------------------------------------

function Invoke-ScanCommand {
    <#
    .SYNOPSIS
        Finds leftover folders in %LOCALAPPDATA%\Packages whose app is no
        longer installed for the current Windows user.

    .DESCRIPTION
        Compares every folder in %LOCALAPPDATA%\Packages against the Package
        Family Names registered for the current user (Get-AppxPackage).

        Unmatched folders are split into three groups:
          - Orphaned package folders: named like a package
            (Name_publisherid) but not currently registered.
          - Windows components: from the Windows publisher (_cw5n1h2txyewy)
            or windows_ie_ac_*. Listed so you can see them, but keep them.
          - Other folders: not named like a package at all.
            Listed separately for review.

        Folders matching an exclude pattern are left out of the results.

        When run as administrator, it also asks Windows about every user's
        packages: folders of apps registered to you in an unfinished state
        (staged or pending) are kept out of the results, and each folder gets
        notes such as "Provisioned" or "Installed for 1 other user".

        SAFETY: read-only. Nothing is deleted, uninstalled or modified.

    .PARAMETER NoPause
        Never pause at the end. The script only pauses when it opened its own
        window (a batch file or "Run with PowerShell"), not when run from an
        open PowerShell prompt.

    .PARAMETER ReportPath
        Custom location for the text report. Defaults to the user's Desktop
        (OneDrive-redirected Desktops are detected).

    .PARAMETER Csv
        Also save the results as a CSV file next to the text report.
        The CSV has an empty Delete column: type Yes on the rows to remove,
        then run WinPkgScan delete.

    .PARAMETER Html
        Also save a sortable HTML report next to the text report.

    .PARAMETER Open
        Open the HTML report in your browser when the scan finishes.

    .PARAMETER Exclude
        Folder names to leave out of the results. Wildcards allowed,
        e.g. -Exclude 'Contoso.*','*Teams*'

    .PARAMETER ExcludeFile
        A text file with one exclude pattern per line (# starts a comment).
        If not given, your own list is read: %LOCALAPPDATA%\WinPkgScan\exclude.txt
        (the app's Settings edit it), plus WinPkgScan.exclude.txt next to this
        script if you still have one from an older version.

    .PARAMETER AdminChecks
        Auto (default): run the extra checks when running as administrator.
        On: always try them (a warning is shown if they fail). Off: never.

    .PARAMETER ProgressLines
        Print a "PROGRESS n/total folder" line for each folder. Used by the app
        to show a progress bar.

    .PARAMETER Notify
        Show a Windows notification when orphaned folders are found that were
        not there at the last scan. Clicking it opens the HTML report (with
        -Html). Used by the scheduled scan.

    .PARAMETER NoHistory
        Do not read or update the scan history. The history is kept in
        %LOCALAPPDATA%\WinPkgScan\history.json and is used to show which
        folders are new since the last scan and how much space was freed.

    .EXAMPLE
        WinPkgScan scan

    .EXAMPLE
        WinPkgScan scan -NoPause -Csv -ReportPath "C:\Temp\report.txt"

    .EXAMPLE
        WinPkgScan scan -Csv -Html -Open -Exclude '*Teams*'

    #>
    [CmdletBinding()]
    param(
        [switch]$NoPause,
        [string]$ReportPath,
        [switch]$Csv,
        [switch]$Html,
        [switch]$Open,
        [string[]]$Exclude,
        [string]$ExcludeFile,
        [ValidateSet('Auto', 'On', 'Off')]
        [string]$AdminChecks = 'Auto',
        [switch]$NoHistory,
        [switch]$ProgressLines,
        [switch]$Notify
    )
    $script:WpsPauseAtEnd = Test-PauseAtEnd -NoPause $NoPause.IsPresent

    function Write-ResultTable {
        param([object[]]$Items)
        # Out-String with a fixed width keeps the table visible
        # even when output is redirected to a file or log.
        $Items |
            Format-Table FolderName,
                @{Name = "App"; Expression = { $_.DisplayName }},
                @{Name = "Size (MB)"; Expression = { $_.SizeMB }},
                @{Name = "Last Modified"; Expression = { $_.LastModified }},
                Advice, New, Notes -AutoSize |
            Out-String -Width 250 |
            Write-Host
    }

    function Add-ReportSection {
        param(
            [System.Collections.Generic.List[string]]$Report,
            [string]$Title,
            [object[]]$Items,
            [string]$EmptyText
        )
        $Report.Add("============================================================")
        $Report.Add(" $Title")
        $Report.Add("============================================================")
        $Report.Add("")
        if ($Items.Count -eq 0) {
            $Report.Add($EmptyText)
            $Report.Add("")
            return
        }
        foreach ($Item in $Items) {
            $Report.Add("Folder        : $($Item.FolderName)")
            $Report.Add("App           : $($Item.DisplayName)$(if ($Item.Publisher) { " ($($Item.Publisher))" })")
            $Report.Add("Advice        : $($Item.Advice) - $($Item.AdviceReason)")
            $Report.Add("Size          : $($Item.SizeMB) MB")
            $Report.Add("Last Modified : $($Item.LastModified)")
            $Report.Add("Path          : $($Item.FullPath)")
            $Report.Add("Status        : $($Item.Status)")
            if ($Item.Notes) {
                $Report.Add("Notes         : $($Item.Notes)")
            }
            if ($Item.New -eq 'Yes') {
                $Report.Add("New           : yes, not found in the last scan")
            }
            $Report.Add("")
        }
    }

    function Get-ExcludePattern {
        # Patterns from -Exclude plus the exclude files (one per line, # = comment).
        param([string[]]$FromParameter, [string[]]$Files, [bool]$FileWasGiven)
        $patterns = New-Object System.Collections.Generic.List[string]
        foreach ($p in @($FromParameter)) {
            if (-not [string]::IsNullOrWhiteSpace($p)) { $patterns.Add($p.Trim()) }
        }
        foreach ($file in @($Files)) {
            if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) {
                foreach ($line in (Get-Content -LiteralPath $file)) {
                    $t = $line.Trim()
                    if ($t -and -not $t.StartsWith('#')) { $patterns.Add($t) }
                }
            }
            elseif ($FileWasGiven) {
                Write-Host "WARNING: Exclude file not found: $file" -ForegroundColor Yellow
            }
        }
        return , $patterns.ToArray()
    }

    function Get-MatchingPattern {
        param([string]$Name, [string[]]$Patterns)
        foreach ($p in $Patterns) {
            if ($Name -like $p) { return $p }
        }
        return $null
    }

    # Friendly names for common apps whose package name says little.
    $KnownAppNames = @{
        'Microsoft.549981C3F5F10'                = 'Cortana'
        'Microsoft.ZuneMusic'                    = 'Media Player'
        'Microsoft.ZuneVideo'                    = 'Films & TV'
        'Microsoft.SkypeApp'                     = 'Skype'
        'Microsoft.YourPhone'                    = 'Phone Link'
        'Microsoft.BingWeather'                  = 'Weather'
        'Microsoft.BingNews'                     = 'News'
        'Microsoft.GetHelp'                      = 'Get Help'
        'Microsoft.Getstarted'                   = 'Tips'
        'Microsoft.MicrosoftSolitaireCollection' = 'Solitaire Collection'
        'Microsoft.MicrosoftStickyNotes'         = 'Sticky Notes'
        'Microsoft.MicrosoftOfficeHub'           = 'Microsoft 365 (Office)'
        'Microsoft.Office.OneNote'               = 'OneNote for Windows 10'
        'Microsoft.OutlookForWindows'            = 'Outlook (new)'
        'microsoft.windowscommunicationsapps'    = 'Mail and Calendar'
        'Microsoft.WindowsAlarms'                = 'Clock'
        'Microsoft.WindowsCamera'                = 'Camera'
        'Microsoft.WindowsCalculator'            = 'Calculator'
        'Microsoft.WindowsMaps'                  = 'Maps'
        'Microsoft.WindowsSoundRecorder'         = 'Sound Recorder'
        'Microsoft.WindowsFeedbackHub'           = 'Feedback Hub'
        'Microsoft.WindowsNotepad'               = 'Notepad'
        'Microsoft.WindowsTerminal'              = 'Terminal'
        'Microsoft.Windows.Photos'               = 'Photos'
        'Microsoft.ScreenSketch'                 = 'Snipping Tool'
        'Microsoft.Todos'                        = 'Microsoft To Do'
        'Microsoft.People'                       = 'People'
        'Microsoft.XboxApp'                      = 'Xbox Console Companion'
        'Microsoft.GamingApp'                    = 'Xbox'
        'Microsoft.Microsoft3DViewer'            = '3D Viewer'
        'Microsoft.MixedReality.Portal'          = 'Mixed Reality Portal'
        'Microsoft.PowerAutomateDesktop'         = 'Power Automate'
        'MicrosoftTeams'                         = 'Microsoft Teams (classic)'
        'MSTeams'                                = 'Microsoft Teams'
    }

    # Publishers by the 13-character publisher ID at the end of the folder name.
    $KnownPublishers = @{
        '8wekyb3d8bbwe' = 'Microsoft'
        'cw5n1h2txyewy' = 'Microsoft Windows'
        'kzf8qxf38zg5c' = 'Microsoft (Skype)'
        'yxz26nhyzhsrt' = 'Clipchamp'
        'zpdnekdrzrea0' = 'Spotify'
        'cv1g1gvanyjgm' = 'WhatsApp'
    }

    function ConvertTo-SpacedName {
        # "WhatsAppDesktop" -> "WhatsApp Desktop", "Windows.Photos" -> "Windows Photos"
        param([string]$Text)
        $t = $Text -replace '[._-]+', ' '
        $t = [regex]::Replace($t, '(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])', ' ')
        # Names that are written as one word.
        foreach ($word in 'WhatsApp', 'YouTube', 'OneNote', 'OneDrive', 'PowerPoint', 'LinkedIn', 'TikTok', 'PlayStation', 'GitHub', 'iTunes', 'iCloud') {
            $split = [regex]::Replace($word, '(?<=[a-z0-9])(?=[A-Z])', ' ')
            $t = $t -replace [regex]::Escape($split), $word
        }
        return ($t -replace '\s+', ' ').Trim()
    }

    function Get-AppIdentity {
        # A friendly app name and publisher, worked out from the folder name.
        param([string]$FolderName)
        $name = $FolderName
        $id   = ''
        $m = [regex]::Match($FolderName, '^(.+)_([0-9a-hjkmnp-tv-z]{13})$', 'IgnoreCase')
        if ($m.Success) { $name = $m.Groups[1].Value; $id = $m.Groups[2].Value.ToLowerInvariant() }
        elseif ($FolderName -like 'windows_ie_ac_*') {
            return [PSCustomObject]@{ DisplayName = 'Internet Explorer app container'; Publisher = 'Microsoft Windows' }
        }
        else {
            return [PSCustomObject]@{ DisplayName = $FolderName; Publisher = '' }
        }

        $parts  = @($name -split '\.')
        $vendor = if ($parts.Count -gt 1) { $parts[0] } else { '' }
        $display = $null
        foreach ($key in $KnownAppNames.Keys) {
            if ([string]::Equals($key, $name, [StringComparison]::OrdinalIgnoreCase)) { $display = $KnownAppNames[$key]; break }
        }
        if (-not $display) {
            $rest = if ($parts.Count -gt 1) { ($parts[1..($parts.Count - 1)] -join '.') } else { $name }
            $display = ConvertTo-SpacedName $rest
            if (-not $display) { $display = $name }
        }

        $publisher = ''
        if ($KnownPublishers.ContainsKey($id)) { $publisher = $KnownPublishers[$id] }
        elseif ($vendor -and $vendor -notmatch '^[0-9A-F]{6,}$' -and $vendor -match '[A-Za-z]{3}') { $publisher = ConvertTo-SpacedName $vendor }
        else { $publisher = "Unknown ($id)" }
        return [PSCustomObject]@{ DisplayName = $display; Publisher = $publisher }
    }

    function Get-RemovalAdvice {
        # Likely safe, Check first or Keep, with the reason.
        param([string]$Category, [int]$AgeDays, [string]$Notes)
        if ($Category -eq 'Windows component') {
            return [PSCustomObject]@{ Advice = 'Keep'; Reason = 'Part of Windows' }
        }
        if ($Category -ne 'Orphaned package') {
            return [PSCustomObject]@{ Advice = 'Check first'; Reason = 'Not named like an app package. Often used by Windows' }
        }
        if ($AgeDays -lt 30) {
            return [PSCustomObject]@{ Advice = 'Check first'; Reason = "Changed $AgeDays day$(if ($AgeDays -ne 1) { 's' }) ago. The remover skips folders changed in the last 30 days" }
        }
        if ($Notes -match 'Provisioned') {
            return [PSCustomObject]@{ Advice = 'Check first'; Reason = 'Windows may reinstall this app' }
        }
        if ($AgeDays -lt 90) {
            return [PSCustomObject]@{ Advice = 'Check first'; Reason = "Changed $AgeDays days ago" }
        }
        return [PSCustomObject]@{ Advice = 'Likely safe'; Reason = "App not installed, nothing changed for $AgeDays days" }
    }

    function Show-ScanNotification {
        # A Windows notification. Clicking it opens $OpenPath, if given.
        param([string]$Title, [string]$Text, [string]$OpenPath)
        # WINPKGSCAN_NO_NOTIFY turns notifications off, for the tests.
        if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or $env:WINPKGSCAN_NO_NOTIFY) { return }
        $shown = $false
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            try {
                [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
                [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
                $launch = ''
                if ($OpenPath -and (Test-Path -LiteralPath $OpenPath)) {
                    $launch = ' activationType="protocol" launch="' + [System.Security.SecurityElement]::Escape(([System.Uri]$OpenPath).AbsoluteUri) + '"'
                }
                $xmlText = '<toast' + $launch + '><visual><binding template="ToastGeneric"><text>' +
                    [System.Security.SecurityElement]::Escape($Title) + '</text><text>' +
                    [System.Security.SecurityElement]::Escape($Text) + '</text></binding></visual></toast>'
                $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
                $doc.LoadXml($xmlText)
                $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
                $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
                [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
                $shown = $true
            }
            catch {
                Write-Verbose "Toast notification failed: $($_.Exception.Message)"
            }
        }
        if (-not $shown) {
            try {
                Add-Type -AssemblyName System.Windows.Forms, System.Drawing
                $tray = New-Object System.Windows.Forms.NotifyIcon
                # Looked up at run time: System.Drawing only loads on Windows.
                $icons = 'System.Drawing.SystemIcons' -as [type]
                $tray.Icon = $icons::Information
                $tray.BalloonTipTitle = $Title
                $tray.BalloonTipText  = $Text
                $tray.Visible = $true
                $tray.ShowBalloonTip(10000)
                Start-Sleep -Seconds 6
                $tray.Dispose()
            }
            catch {
                Write-Verbose "Notification failed: $($_.Exception.Message)"
            }
        }
    }

    function Test-WindowsComponent {
        # Windows inbox components: publisher ID cw5n1h2txyewy, or the
        # Internet Explorer app containers (windows_ie_ac_*).
        param([string]$Name)
        $n = $Name.ToLowerInvariant()
        return $n.EndsWith('_cw5n1h2txyewy') -or $n -like 'windows_ie_ac_*'
    }

    function ConvertTo-HtmlText {
        param([string]$Text)
        return [System.Net.WebUtility]::HtmlEncode($Text)
    }

    function Write-HtmlReport {
        param(
            [string]$Path,
            [object[]]$Sections,
            [object[]]$Tiles,
            [string]$Subtitle
        )
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append(@'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>WinPkgScan report</title>
<style>
:root { --bg:#f7f7f5; --card:#ffffff; --text:#1d1d1f; --muted:#6b6b70; --line:#e2e2e0;
        --accent:#2f6fde; --warn:#b26a00; --keep:#2e7d32; --head:#f0f0ee; --mark:#eaf1fd; }
@media (prefers-color-scheme: dark) {
  :root { --bg:#161618; --card:#1f1f22; --text:#ececee; --muted:#9a9aa2; --line:#33333a;
          --accent:#6ea0ff; --warn:#f0a843; --keep:#7bc47f; --head:#26262a; --mark:#1d2a42; }
}
* { box-sizing:border-box; }
body { margin:0; padding:24px 16px 96px; background:var(--bg); color:var(--text);
       font:14px/1.5 "Segoe UI", system-ui, sans-serif; }
main { max-width:1100px; margin:0 auto; }
h1 { font-size:22px; margin:0 0 4px; }
.sub { color:var(--muted); margin:0 0 20px; }
.tiles { display:grid; grid-template-columns:repeat(auto-fit,minmax(160px,1fr)); gap:12px; margin-bottom:20px; }
.tile { background:var(--card); border:1px solid var(--line); border-radius:10px; padding:12px 14px; }
.tile b { display:block; font-size:22px; }
.tile span { color:var(--muted); font-size:12px; }
.new { display:inline-block; margin-left:6px; padding:0 6px; border-radius:6px; font-size:11px;
       background:var(--accent); color:#fff; vertical-align:1px; }
.note { background:var(--card); border:1px solid var(--line); border-left:4px solid var(--warn);
        border-radius:8px; padding:10px 14px; margin-bottom:20px; }
.note ol { margin:6px 0 0; padding-left:20px; }
input#filter { width:100%; max-width:360px; padding:8px 10px; border:1px solid var(--line);
               border-radius:8px; background:var(--card); color:var(--text); margin-bottom:16px; }
section { margin-bottom:28px; }
h2 { font-size:16px; margin:0 0 4px; }
h2 small { color:var(--muted); font-weight:normal; }
section p { color:var(--muted); margin:0 0 8px; }
.wrap { overflow-x:auto; background:var(--card); border:1px solid var(--line); border-radius:10px; }
table { border-collapse:collapse; width:100%; }
th, td { text-align:left; padding:8px 12px; border-bottom:1px solid var(--line); white-space:nowrap; }
th { background:var(--head); cursor:pointer; user-select:none; font-weight:600; }
th.sel, td.sel { width:36px; padding-right:0; cursor:default; }
th[data-dir="asc"]::after { content:" \25B2"; font-size:10px; }
th[data-dir="desc"]::after { content:" \25BC"; font-size:10px; }
td.num, th.num { text-align:right; }
td.path { color:var(--muted); font-size:12px; }
td.notes { color:var(--warn); font-size:12px; }
td.pub { color:var(--muted); }
.adv { display:inline-block; padding:0 8px; border-radius:6px; font-size:12px; border:1px solid currentColor; }
.adv-safe { color:var(--keep); } .adv-check { color:var(--warn); } .adv-keep { color:var(--muted); }
tr.marked td { background:var(--mark); }
tr:last-child td { border-bottom:none; }
input[type=checkbox] { width:16px; height:16px; cursor:pointer; }
.empty { padding:12px; color:var(--muted); }
.k-orphan h2 { color:var(--accent); } .k-windows h2 { color:var(--keep); } .k-other h2 { color:var(--warn); }
.bar { position:fixed; left:0; right:0; bottom:0; background:var(--card); border-top:1px solid var(--line);
       padding:10px 16px; box-shadow:0 -2px 8px rgba(0,0,0,.08); }
.bar .in { max-width:1100px; margin:0 auto; display:flex; gap:12px; align-items:center; flex-wrap:wrap; }
.bar b { white-space:nowrap; }
.bar span { color:var(--muted); font-size:12px; flex:1 1 260px; }
button { font:inherit; padding:8px 14px; border-radius:8px; border:1px solid var(--accent);
         background:var(--accent); color:#fff; cursor:pointer; }
button:disabled { opacity:.45; cursor:default; }
footer { color:var(--muted); font-size:12px; margin-top:32px; }
@media (max-width: 600px) { .bar span { display:none; } .bar .in { justify-content:space-between; } }
</style>
</head>
<body>
<main>
<h1>WinPkgScan report</h1>
'@)
        [void]$sb.Append("<p class=`"sub`">$(ConvertTo-HtmlText $Subtitle)</p>`n<div class=`"tiles`">`n")
        foreach ($t in $Tiles) {
            [void]$sb.Append("<div class=`"tile`"><b>$(ConvertTo-HtmlText $t.Value)</b><span>$(ConvertTo-HtmlText $t.Label)</span></div>`n")
        }
        [void]$sb.Append(@'
</div>
<div class="note">Nothing was deleted or modified. To remove folders:
<ol><li>Tick the orphaned folders to remove, then click <b>Save marked CSV</b>. It goes to your Downloads folder.</li>
<li>Run <b>WinPkgScan delete</b>, or use the app. It uses the newest marked file, re-checks every folder and moves it to the Recycle Bin.</li></ol>
<b>Likely safe</b> means the app is not installed and nothing in the folder changed for 90 days or more. Hover over the advice to see why.</div>
<input id="filter" type="search" placeholder="Filter by name or path" aria-label="Filter">
'@)

        foreach ($sec in $Sections) {
            $count    = @($sec.Items).Count
            $markable = $sec.Kind -eq 'orphan'
            [void]$sb.Append("<section class=`"k-$($sec.Kind)`">`n<h2>$(ConvertTo-HtmlText $sec.Title) <small>($count, $($sec.TotalMB) MB)</small></h2>`n<p>$(ConvertTo-HtmlText $sec.Note)</p>`n<div class=`"wrap`">`n")
            if ($count -eq 0) {
                [void]$sb.Append("<div class=`"empty`">None found.</div>`n")
            }
            else {
                [void]$sb.Append("<table class=`"sortable`"><thead><tr>")
                if ($markable) {
                    [void]$sb.Append("<th class=`"sel`"><input type=`"checkbox`" class=`"all`" aria-label=`"Mark all shown`"></th>")
                }
                [void]$sb.Append("<th>Folder</th><th>App</th><th>Publisher</th><th>Advice</th><th class=`"num`" data-type=`"num`">Size (MB)</th><th>Last modified</th><th>Notes</th><th>Path</th></tr></thead><tbody>`n")
                foreach ($i in $sec.Items) {
                    $size = ([double]$i.SizeMB).ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
                    $attr = ''
                    if ($markable) {
                        $attr = " data-cat=`"$(ConvertTo-HtmlText $i.Category)`" data-name=`"$(ConvertTo-HtmlText $i.FolderName)`"" +
                                " data-size=`"$size`" data-date=`"$(ConvertTo-HtmlText $i.LastModified)`"" +
                                " data-path=`"$(ConvertTo-HtmlText $i.FullPath)`" data-status=`"$(ConvertTo-HtmlText $i.Status)`"" +
                                " data-notes=`"$(ConvertTo-HtmlText $i.Notes)`""
                    }
                    [void]$sb.Append("<tr$attr>")
                    if ($markable) {
                        [void]$sb.Append("<td class=`"sel`"><input type=`"checkbox`" class=`"mark`" aria-label=`"Mark $(ConvertTo-HtmlText $i.FolderName)`"></td>")
                    }
                    $badge = if ($i.New -eq 'Yes') { ' <span class="new">New</span>' } else { '' }
                    $advClass = switch ($i.Advice) { 'Likely safe' { 'adv-safe' } 'Keep' { 'adv-keep' } default { 'adv-check' } }
                    [void]$sb.Append("<td>$(ConvertTo-HtmlText $i.FolderName)$badge</td><td>$(ConvertTo-HtmlText $i.DisplayName)</td><td class=`"pub`">$(ConvertTo-HtmlText $i.Publisher)</td>")
                    [void]$sb.Append("<td><span class=`"adv $advClass`" title=`"$(ConvertTo-HtmlText $i.AdviceReason)`">$(ConvertTo-HtmlText $i.Advice)</span></td><td class=`"num`" data-v=`"$size`">$size</td><td>$(ConvertTo-HtmlText $i.LastModified)</td><td class=`"notes`">$(ConvertTo-HtmlText $i.Notes)</td><td class=`"path`">$(ConvertTo-HtmlText $i.FullPath)</td></tr>`n")
                }
                [void]$sb.Append("</tbody></table>`n")
            }
            [void]$sb.Append("</div>`n</section>`n")
        }

        [void]$sb.Append("<footer>WinPkgScan v$ScriptVersion</footer>`n</main>`n")
        [void]$sb.Append(@'
<div class="bar"><div class="in">
<b id="count">0 marked (0.00 MB)</b>
<span>Marked folders are checked again before anything is removed, and go to the Recycle Bin.</span>
<button id="save" type="button" disabled>Save marked CSV</button>
</div></div>
<script>
function sortable() {
  document.querySelectorAll('table.sortable th').forEach(function (th) {
    if (th.classList.contains('sel')) { return; }
    th.addEventListener('click', function () {
      var table = th.closest('table'), body = table.tBodies[0];
      var col = Array.prototype.indexOf.call(th.parentNode.children, th);
      var asc = th.getAttribute('data-dir') !== 'asc';
      table.querySelectorAll('th').forEach(function (h) { h.removeAttribute('data-dir'); });
      th.setAttribute('data-dir', asc ? 'asc' : 'desc');
      var num = th.getAttribute('data-type') === 'num';
      Array.prototype.slice.call(body.rows).sort(function (a, b) {
        var x = a.cells[col].getAttribute('data-v') || a.cells[col].textContent;
        var y = b.cells[col].getAttribute('data-v') || b.cells[col].textContent;
        var r = num ? parseFloat(x) - parseFloat(y) : x.localeCompare(y);
        return asc ? r : -r;
      }).forEach(function (row) { body.appendChild(row); });
    });
  });
}
function markedRows() {
  return Array.prototype.slice.call(document.querySelectorAll('input.mark:checked')).map(function (c) { return c.closest('tr'); });
}
function update() {
  var rows = markedRows(), mb = 0;
  rows.forEach(function (r) { mb += parseFloat(r.getAttribute('data-size')) || 0; });
  document.querySelectorAll('input.mark').forEach(function (c) { c.closest('tr').classList.toggle('marked', c.checked); });
  document.getElementById('count').textContent = rows.length + ' marked (' + mb.toFixed(2) + ' MB)';
  document.getElementById('save').disabled = rows.length === 0;
}
function csvField(v) { return '"' + String(v === null || v === undefined ? '' : v).replace(/"/g, '""') + '"'; }
function saveCsv() {
  var head = ['Delete', 'Category', 'FolderName', 'SizeMB', 'LastModified', 'FullPath', 'Status', 'Notes'];
  var lines = [head.map(csvField).join(',')];
  markedRows().forEach(function (r) {
    lines.push(['Yes', r.getAttribute('data-cat'), r.getAttribute('data-name'), r.getAttribute('data-size'),
      r.getAttribute('data-date'), r.getAttribute('data-path'), r.getAttribute('data-status'),
      r.getAttribute('data-notes')].map(csvField).join(','));
  });
  var blob = new Blob(['\ufeff' + lines.join('\r\n') + '\r\n'], { type: 'text/csv;charset=utf-8' });
  var a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'WinPkgScan-marked.csv';
  document.body.appendChild(a);
  a.click();
  setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
}
sortable();
document.querySelectorAll('input.mark').forEach(function (c) { c.addEventListener('change', update); });
document.querySelectorAll('input.all').forEach(function (all) {
  all.addEventListener('change', function () {
    all.closest('table').querySelectorAll('tbody tr').forEach(function (r) {
      if (!r.hidden) { r.querySelector('input.mark').checked = all.checked; }
    });
    update();
  });
});
document.getElementById('save').addEventListener('click', saveCsv);
document.getElementById('filter').addEventListener('input', function (e) {
  var q = e.target.value.toLowerCase();
  document.querySelectorAll('tbody tr').forEach(function (row) {
    row.hidden = q !== '' && row.textContent.toLowerCase().indexOf(q) === -1;
  });
});
update();
</script>
</body>
</html>
'@)
        [System.IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
    }

    function Test-IsAdministrator {
        try {
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        }
        catch {
            return $false
        }
    }

    function Get-CurrentUserSid {
        $sid = $null
        try { $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { $sid = $null }
        # Only used by the test suite on non-Windows systems, where there is no SID.
        if (-not $sid) { $sid = $env:WINPKGSCAN_TEST_SID }
        return $sid
    }

    function Get-RegisteredPackage {
        # All package types (main, framework, optional, resource, bundle), so no
        # registered package family is missed. Falls back if the filter is unsupported.
        try {
            return @(Get-AppxPackage -PackageTypeFilter All -ErrorAction Stop)
        }
        catch {
            return @(Get-AppxPackage -ErrorAction Stop)
        }
    }

    function Get-AdminPackageInfo {
        # Needs administrator rights. Returns:
        #   ForMe:       families Windows knows for this user in any state
        #                (installed, staged, pending), even if not listed above
        #   OtherUsers:  family -> number of other user accounts that have it
        #   Provisioned: families provisioned for new users
        param([string]$Sid)

        $forMe = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $other = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::OrdinalIgnoreCase)
        $prov  = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

        try {
            $all = @(Get-AppxPackage -AllUsers -PackageTypeFilter All -ErrorAction Stop)
        }
        catch {
            $all = @(Get-AppxPackage -AllUsers -ErrorAction Stop)
        }

        foreach ($p in $all) {
            $family = "$($p.PackageFamilyName)"
            if (-not $family) { continue }
            $seen = New-Object 'System.Collections.Generic.HashSet[string]'
            foreach ($u in @($p.PackageUserInformation)) {
                if ($null -eq $u) { continue }
                # Works with live objects and with text from PowerShell 7's
                # Windows PowerShell compatibility layer.
                $text = if ($u.UserSecurityId) {
                    if ($u.UserSecurityId.Sid) { "$($u.UserSecurityId.Sid)" } else { "$($u.UserSecurityId)" }
                }
                else { "$u" }
                $m = [regex]::Match($text, 'S-1-[0-9-]+')
                if (-not $m.Success) { continue }
                $userSid = $m.Value
                if ($Sid -and $userSid -eq $Sid) {
                    [void]$forMe.Add($family)
                }
                elseif ($userSid.StartsWith('S-1-5-21-') -and $seen.Add($userSid)) {
                    if ($other.ContainsKey($family)) { $other[$family] = $other[$family] + 1 } else { $other[$family] = 1 }
                }
            }
        }

        try {
            foreach ($p in @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)) {
                if ($p.DisplayName -and $p.PublisherId) {
                    [void]$prov.Add("$($p.DisplayName)_$($p.PublisherId)")
                }
            }
        }
        catch {
            Write-Verbose "Could not read provisioned packages: $($_.Exception.Message)"
        }

        [PSCustomObject]@{
            ForMe       = $forMe
            OtherUsers  = $other
            Provisioned = $prov
        }
    }

    function Get-HistoryPath {
        return Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'history.json'
    }

    function Read-History {
        # Scan history: past scans (with folder names), removals and restores.
        param([string]$Path)
        $history = [PSCustomObject]@{ Scans = @(); Removals = @(); Restores = @() }
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $history }
        try {
            $text = [System.IO.File]::ReadAllText($Path)
            if ($text.Trim()) {
                $data = $text | ConvertFrom-Json -ErrorAction Stop
                if ($data.Scans)    { $history.Scans    = @($data.Scans) }
                if ($data.Removals) { $history.Removals = @($data.Removals) }
                if ($data.Restores) { $history.Restores = @($data.Restores) }
            }
        }
        catch {
            Write-Host "WARNING: The scan history could not be read, so it starts again: $($_.Exception.Message)" -ForegroundColor Yellow
            try {
                Copy-Item -LiteralPath $Path -Destination "$Path.bad" -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
            }
            catch {
                Write-Verbose "Could not keep a copy of the unreadable history: $($_.Exception.Message)"
            }
        }
        return $history
    }

    function Save-History {
        param($History, [string]$Path)
        $dir = Split-Path -Path $Path -Parent
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force -WhatIf:$false -Confirm:$false | Out-Null
        }
        $data = [ordered]@{
            Version  = 1
            Scans    = @(@($History.Scans)    | Select-Object -Last 50)
            Removals = @(@($History.Removals) | Select-Object -Last 1000)
            Restores = @(@($History.Restores) | Select-Object -Last 1000)
        }
        $json = ConvertTo-Json -InputObject $data -Depth 6
        [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($true)))
    }

    function Get-FreedMB {
        # Space freed with WinPkgScan: removals minus restores.
        param($History)
        $freed = 0.0
        foreach ($r in @($History.Removals)) { if ($r) { $freed += [double]$r.FreedMB } }
        foreach ($r in @($History.Restores)) { if ($r) { $freed -= [double]$r.SizeMB } }
        if ($freed -lt 0) { $freed = 0 }
        return [math]::Round($freed, 2)
    }

    $PackagesPath = Join-Path $env:LOCALAPPDATA "Packages"

    # Package folders end in "_" + a 13-character publisher ID
    # (lowercase base32: digits and letters except i, l, o, u).
    $PackageNamePattern = '^.+_[0-9a-hjkmnp-tv-z]{13}$'

    # Resolve the actual Desktop, including OneDrive-redirected Desktops.
    if ([string]::IsNullOrWhiteSpace($ReportPath)) {
        $DesktopPath = [Environment]::GetFolderPath("Desktop")
        if ([string]::IsNullOrWhiteSpace($DesktopPath)) {
            $DesktopPath = Join-Path $env:USERPROFILE "Desktop"
        }
        $ReportPath = Join-Path $DesktopPath "Orphaned-Appx-Packages.txt"
    }
    $CsvPath  = [System.IO.Path]::ChangeExtension($ReportPath, ".csv")
    $HtmlPath = [System.IO.Path]::ChangeExtension($ReportPath, ".html")

    # Exclude lists: the one next to the scripts, and your own one (the app's
    # Settings edit it). -ExcludeFile uses only the file given.
    if ([string]::IsNullOrWhiteSpace($ExcludeFile)) {
        $ExcludeFiles = @(
            (Join-Path $WpsAppFolder "WinPkgScan.exclude.txt")
            (Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'exclude.txt')
        )
        $ExcludeFileGiven = $false
    }
    else {
        $ExcludeFiles = @($ExcludeFile)
        $ExcludeFileGiven = $true
    }
    $ExcludePatterns = Get-ExcludePattern -FromParameter $Exclude -Files $ExcludeFiles -FileWasGiven $ExcludeFileGiven

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host " AppData\Local\Packages Orphan Scanner v$ScriptVersion" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""

    # ------------------------------------------------------------
    # Check Packages directory
    # ------------------------------------------------------------

    if (-not (Test-Path -LiteralPath $PackagesPath)) {
        Write-Host "ERROR: Packages directory was not found." -ForegroundColor Red
        Write-Host $PackagesPath
        Exit-Script 1
    }

    Write-Host "Packages directory:" -ForegroundColor Gray
    Write-Host "  $PackagesPath"
    Write-Host ""

    # ------------------------------------------------------------
    # Get currently registered AppX packages
    # ------------------------------------------------------------

    Write-Host "Reading installed AppX packages..." -ForegroundColor Yellow

    try {
        # PowerShell 7+ needs the Appx module loaded via Windows PowerShell.
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            Import-Module Appx -UseWindowsPowerShell -ErrorAction Stop -WarningAction SilentlyContinue
        }
        $InstalledPackages = Get-RegisteredPackage
    }
    catch {
        Write-Host "ERROR: Could not read installed AppX packages." -ForegroundColor Red
        Write-Host $_.Exception.Message
        Write-Host "Scan aborted to avoid flagging every folder as orphaned." -ForegroundColor Red
        Exit-Script 1
    }

    # Case-insensitive lookup of Package Family Names.
    $InstalledFamilyNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($Package in $InstalledPackages) {
        if (-not [string]::IsNullOrWhiteSpace($Package.PackageFamilyName)) {
            [void]$InstalledFamilyNames.Add($Package.PackageFamilyName)
        }
    }

    # A normal Windows install always has registered packages.
    # Zero results means the query failed silently.
    if ($InstalledFamilyNames.Count -eq 0) {
        Write-Host "ERROR: No registered AppX packages were returned." -ForegroundColor Red
        Write-Host "Scan aborted to avoid flagging every folder as orphaned." -ForegroundColor Red
        Exit-Script 1
    }

    Write-Host "Registered packages found: $($InstalledFamilyNames.Count)"

    # Extra checks that need administrator rights.
    $AdminInfo   = $null
    $AdminStatus = "off (run as administrator for extra checks)"
    $UseAdmin    = ($AdminChecks -eq 'On') -or ($AdminChecks -eq 'Auto' -and (Test-IsAdministrator))
    if ($AdminChecks -eq 'Off') { $AdminStatus = "off" }
    if ($UseAdmin) {
        Write-Host "Running administrator checks..." -ForegroundColor Yellow
        try {
            $AdminInfo   = Get-AdminPackageInfo -Sid (Get-CurrentUserSid)
            $AdminStatus = "on"
        }
        catch {
            $AdminStatus = "failed: $($_.Exception.Message)"
            Write-Host "WARNING: Administrator checks failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    Write-Host "Administrator checks:     $AdminStatus"
    Write-Host ""

    # ------------------------------------------------------------
    # Scan ONLY the Packages directory
    # ------------------------------------------------------------

    Write-Host "Scanning package folders..." -ForegroundColor Yellow
    Write-Host ""

    $Folders = @(
        Get-ChildItem -LiteralPath $PackagesPath -Directory -Force -ErrorAction SilentlyContinue
    )

    # Scan history: which folders were found last time.
    $History   = $null
    $PrevScan  = $null
    $PrevNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if (-not $NoHistory) {
        $History  = Read-History -Path (Get-HistoryPath)
        $PrevScan = @($History.Scans) | Select-Object -Last 1
        if ($PrevScan) {
            foreach ($n in @($PrevScan.Folders)) { if ($n) { [void]$PrevNames.Add("$n") } }
        }
    }

    $Results  = New-Object System.Collections.Generic.List[object]
    $Excluded = New-Object System.Collections.Generic.List[string]
    $KeptByAdminCheck = 0

    $FolderNumber = 0
    foreach ($Folder in $Folders) {

        $FolderNumber++
        if ($ProgressLines) {
            Write-Host ("PROGRESS {0}/{1} {2}" -f $FolderNumber, $Folders.Count, $Folder.Name)
        }

        if ($InstalledFamilyNames.Contains($Folder.Name)) {
            continue
        }

        # Registered to this user in an unfinished state (staged, pending).
        if ($AdminInfo -and $AdminInfo.ForMe.Contains($Folder.Name)) {
            $KeptByAdminCheck++
            continue
        }

        if (Get-MatchingPattern -Name $Folder.Name -Patterns $ExcludePatterns) {
            $Excluded.Add($Folder.Name)
            continue
        }

        # One pass: total size and newest write time.
        # Inaccessible files are skipped, so size may be understated.
        $SizeBytes = [long]0
        $Newest = $Folder.LastWriteTime
        try {
            foreach ($File in (Get-ChildItem -LiteralPath $Folder.FullName -File -Recurse -Force -ErrorAction SilentlyContinue)) {
                $SizeBytes += $File.Length
                if ($File.LastWriteTime -gt $Newest) { $Newest = $File.LastWriteTime }
            }
        }
        catch {
            Write-Verbose "Could not fully read $($Folder.FullName): $($_.Exception.Message)"
        }

        $IsPackageNamed = $Folder.Name -cmatch $PackageNamePattern -or
                          $Folder.Name.ToLowerInvariant() -cmatch $PackageNamePattern

        if (Test-WindowsComponent $Folder.Name) {
            $Category = "Windows component"; $Status = "WINDOWS COMPONENT (KEEP)"
        }
        elseif ($IsPackageNamed) {
            $Category = "Orphaned package";  $Status = "NOT CURRENTLY REGISTERED"
        }
        else {
            $Category = "Other folder";      $Status = "NOT A PACKAGE-NAMED FOLDER"
        }

        $NoteParts = @()
        if ($AdminInfo) {
            if ($AdminInfo.Provisioned.Contains($Folder.Name)) {
                $NoteParts += "Provisioned (Windows may reinstall it)"
            }
            if ($AdminInfo.OtherUsers.ContainsKey($Folder.Name)) {
                $n = $AdminInfo.OtherUsers[$Folder.Name]
                $NoteParts += "Installed for $n other user$(if ($n -ne 1) { 's' })"
            }
        }

        $Notes    = ($NoteParts -join '; ')
        $AgeDays  = [int][math]::Max(0, [math]::Floor(((Get-Date) - $Newest).TotalDays))
        $Identity = Get-AppIdentity -FolderName $Folder.Name
        $Advice   = Get-RemovalAdvice -Category $Category -AgeDays $AgeDays -Notes $Notes

        $Results.Add(
            [PSCustomObject]@{
                Category     = $Category
                FolderName   = $Folder.Name
                SizeMB       = [math]::Round(($SizeBytes / 1MB), 2)
                LastModified = $Newest.ToString("yyyy-MM-dd")
                FullPath     = $Folder.FullName
                Status       = $Status
                Notes        = $Notes
                New          = if ($PrevScan -and -not $PrevNames.Contains($Folder.Name)) { 'Yes' } else { '' }
                DisplayName  = $Identity.DisplayName
                Publisher    = $Identity.Publisher
                Advice       = $Advice.Advice
                AdviceReason = $Advice.Reason
            }
        )
    }

    $Orphans  = @($Results | Where-Object { $_.Category -eq "Orphaned package" }  | Sort-Object SizeMB -Descending)
    $WinParts = @($Results | Where-Object { $_.Category -eq "Windows component" } | Sort-Object SizeMB -Descending)
    $Others   = @($Results | Where-Object { $_.Category -eq "Other folder" }      | Sort-Object SizeMB -Descending)

    function Get-TotalMB {
        param([object[]]$Items)
        if ($Items.Count -eq 0) { return 0 }
        return [math]::Round((($Items | Measure-Object -Property SizeMB -Sum).Sum), 2)
    }
    $OrphanMB = Get-TotalMB $Orphans
    $WinMB    = Get-TotalMB $WinParts
    $OtherMB  = Get-TotalMB $Others

    $NewCount = @(@($Orphans) + @($Others) | Where-Object { $_.New -eq 'Yes' }).Count
    $SafeItems = @($Orphans | Where-Object { $_.Advice -eq 'Likely safe' })
    $SafeMB    = Get-TotalMB $SafeItems
    if ($History) {
        $NewText   = if ($PrevScan) { "$NewCount (last scan $($PrevScan.Time))" } else { "first scan" }
        $FreedText = "$(Get-FreedMB $History) MB"
    }

    # ------------------------------------------------------------
    # Console output
    # ------------------------------------------------------------

    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host " Scan Results" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Folders scanned:          $($Folders.Count)"
    Write-Host "Registered packages:      $($InstalledFamilyNames.Count)"
    Write-Host "Orphaned package folders: $($Orphans.Count) ($OrphanMB MB)"
    Write-Host "  Likely safe to remove:  $($SafeItems.Count) ($SafeMB MB)"
    Write-Host "Windows components:       $($WinParts.Count) ($WinMB MB)"
    Write-Host "Other folders:            $($Others.Count) ($OtherMB MB)"
    Write-Host "Excluded:                 $($Excluded.Count)"
    if ($AdminInfo) {
        Write-Host "Kept by admin checks:     $KeptByAdminCheck"
    }
    if ($History) {
        Write-Host "New since last scan:      $NewText"
        Write-Host "Freed with WinPkgScan:    $FreedText"
    }
    Write-Host ""

    if ($Orphans.Count -eq 0) {
        Write-Host "No orphaned package folders were found." -ForegroundColor Green
    }
    else {
        Write-Host "Orphaned package folders:" -ForegroundColor Yellow
        Write-ResultTable $Orphans
    }

    if ($WinParts.Count -gt 0) {
        Write-Host "Windows components (keep these):" -ForegroundColor Green
        Write-ResultTable $WinParts
    }

    if ($Others.Count -gt 0) {
        Write-Host "Other folders (not package-named, review manually):" -ForegroundColor Gray
        Write-ResultTable $Others
    }

    # ------------------------------------------------------------
    # Generate report
    # ------------------------------------------------------------

    $Report = New-Object System.Collections.Generic.List[string]

    $Report.Add("============================================================")
    $Report.Add(" AppData\Local\Packages - Orphaned Package Report")
    $Report.Add("============================================================")
    $Report.Add("")
    $Report.Add("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
    $Report.Add("Version:   $ScriptVersion")
    $Report.Add("User:      $env:USERNAME")
    $Report.Add("Computer:  $env:COMPUTERNAME")
    $Report.Add("")
    $Report.Add("Packages directory:")
    $Report.Add($PackagesPath)
    $Report.Add("")
    $Report.Add("Folders scanned:          $($Folders.Count)")
    $Report.Add("Registered packages:      $($InstalledFamilyNames.Count)")
    $Report.Add("Orphaned package folders: $($Orphans.Count) ($OrphanMB MB)")
    $Report.Add("  Likely safe to remove:  $($SafeItems.Count) ($SafeMB MB)")
    $Report.Add("Windows components:       $($WinParts.Count) ($WinMB MB)")
    $Report.Add("Other folders:            $($Others.Count) ($OtherMB MB)")
    $Report.Add("Excluded:                 $($Excluded.Count)")
    $Report.Add("Administrator checks:     $AdminStatus")
    if ($AdminInfo) {
        $Report.Add("Kept by admin checks:     $KeptByAdminCheck")
    }
    if ($ExcludePatterns.Count -gt 0) {
        $Report.Add("Exclude patterns:         $($ExcludePatterns -join ', ')")
    }
    if ($History) {
        $Report.Add("New since last scan:      $NewText")
        $Report.Add("Freed with WinPkgScan:    $FreedText")
    }
    $Report.Add("")
    $Report.Add("IMPORTANT:")
    $Report.Add("This is an identification report only.")
    $Report.Add("Nothing was deleted or modified.")
    $Report.Add("")
    $Report.Add("Orphaned package folders are named like an app package but")
    $Report.Add("are not registered for this Windows user. Windows components")
    $Report.Add("belong to Windows itself: keep them. Other folders are not")
    $Report.Add("named like a package and are often used by Windows.")
    $Report.Add("Verify each folder before deleting it.")
    $Report.Add("")

    Add-ReportSection -Report $Report -Title "Orphaned Package Folders" -Items $Orphans `
        -EmptyText "No orphaned package folders were detected."
    Add-ReportSection -Report $Report -Title "Windows Components (keep)" -Items $WinParts `
        -EmptyText "No Windows component folders were detected."
    Add-ReportSection -Report $Report -Title "Other Folders (not package-named)" -Items $Others `
        -EmptyText "No other folders were detected."

    $Report.Add("============================================================")
    $Report.Add(" End of Report")
    $Report.Add("============================================================")

    try {
        $ReportDir = Split-Path -Path $ReportPath -Parent
        if ($ReportDir -and -not (Test-Path -LiteralPath $ReportDir)) {
            New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null
        }
        $Report | Out-File -LiteralPath $ReportPath -Encoding UTF8 -Force -ErrorAction Stop

        Write-Host ""
        Write-Host "Report created:" -ForegroundColor Green
        Write-Host $ReportPath -ForegroundColor White

        if ($Csv) {
            $CsvRows = @(@($Orphans) + @($WinParts) + @($Others) |
                Select-Object @{ Name = 'Delete'; Expression = { '' } }, Category, FolderName, SizeMB, LastModified, FullPath, Status, Notes, New,
                    DisplayName, Publisher, Advice)
            if ($CsvRows.Count -gt 0) {
                $CsvRows | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8 -Force -ErrorAction Stop
            }
            else {
                # Nothing found: still write the header row, so the file is a valid CSV.
                '"Delete","Category","FolderName","SizeMB","LastModified","FullPath","Status","Notes","New","DisplayName","Publisher","Advice"' |
                    Out-File -LiteralPath $CsvPath -Encoding UTF8 -Force -ErrorAction Stop
            }
            Write-Host "CSV created:" -ForegroundColor Green
            Write-Host $CsvPath -ForegroundColor White
        }

        if ($Html) {
            $tiles = @(
                [PSCustomObject]@{ Label = "Orphaned package folders"; Value = "$($Orphans.Count) ($OrphanMB MB)" }
                [PSCustomObject]@{ Label = "Likely safe to remove"; Value = "$($SafeItems.Count) ($SafeMB MB)" }
                [PSCustomObject]@{ Label = "Windows components (keep)"; Value = "$($WinParts.Count)" }
                [PSCustomObject]@{ Label = "Other folders"; Value = "$($Others.Count)" }
                [PSCustomObject]@{ Label = "Excluded"; Value = "$($Excluded.Count)" }
                [PSCustomObject]@{ Label = "Registered packages"; Value = "$($InstalledFamilyNames.Count)" }
            )
            if ($History) {
                $tiles += [PSCustomObject]@{ Label = "New since last scan"; Value = $(if ($PrevScan) { "$NewCount" } else { "First scan" }) }
                $tiles += [PSCustomObject]@{ Label = "Freed with WinPkgScan"; Value = $FreedText }
            }
            $sections = @(
                [PSCustomObject]@{ Kind = 'orphan'; Title = 'Orphaned package folders'; Items = $Orphans; TotalMB = $OrphanMB
                                   Note = 'Named like an app package but not registered for this user. Main cleanup candidates: check each one first.' }
                [PSCustomObject]@{ Kind = 'windows'; Title = 'Windows components'; Items = $WinParts; TotalMB = $WinMB
                                   Note = 'Belong to Windows itself. Keep these. The remover will not delete them.' }
                [PSCustomObject]@{ Kind = 'other'; Title = 'Other folders'; Items = $Others; TotalMB = $OtherMB
                                   Note = 'Not named like a package. Often used by Windows. Review manually.' }
            )
            $who = @($env:USERNAME, $env:COMPUTERNAME) | Where-Object { $_ }
            $subtitle = (@(($who -join ' on '), (Get-Date -Format 'yyyy-MM-dd HH:mm'), $PackagesPath) | Where-Object { $_ }) -join ', '
            Write-HtmlReport -Path $HtmlPath -Sections $sections -Tiles $tiles -Subtitle $subtitle
            Write-Host "HTML report created:" -ForegroundColor Green
            Write-Host $HtmlPath -ForegroundColor White

            if ($Open) {
                try {
                    Invoke-Item -LiteralPath $HtmlPath -ErrorAction Stop
                }
                catch {
                    Write-Host "Could not open the HTML report: $($_.Exception.Message)" -ForegroundColor Yellow
                }
            }
        }
    }
    catch {
        Write-Host ""
        Write-Host "ERROR: Could not write output file." -ForegroundColor Red
        Write-Host $_.Exception.Message
        Write-Host ""
        Write-Host "Nothing was deleted or modified." -ForegroundColor Green
        Exit-Script 1
    }

    # Remember this scan, for "new since last scan" next time.
    if ($History) {
        try {
            $History.Scans = @(@($History.Scans) + [PSCustomObject]@{
                Time     = (Get-Date).ToString('yyyy-MM-dd HH:mm')
                Version  = $ScriptVersion
                Orphans  = $Orphans.Count
                OrphanMB = $OrphanMB
                Windows  = $WinParts.Count
                Other    = $Others.Count
                Excluded = $Excluded.Count
                Folders  = @(@($Orphans) + @($WinParts) + @($Others) | ForEach-Object { $_.FolderName })
            })
            Save-History -History $History -Path (Get-HistoryPath)
        }
        catch {
            Write-Host "WARNING: Could not save the scan history: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # Scheduled scans: tell the user about new orphaned folders.
    if ($Notify) {
        # Wrapped in @() so one folder still counts as 1 in Windows PowerShell 5.1.
        $NotifyItems = @(if ($PrevScan) { $Orphans | Where-Object { $_.New -eq 'Yes' } } else { $Orphans })
        if ($NotifyItems.Count -gt 0) {
            $NotifyMB    = Get-TotalMB $NotifyItems
            $NotifyTitle = "WinPkgScan found $($NotifyItems.Count) $(if ($PrevScan) { 'new ' })leftover app folder$(if ($NotifyItems.Count -ne 1) { 's' })"
            $NotifyText  = "$NotifyMB MB could be freed. Open WinPkgScan to review them."
            Write-Host ""
            Write-Host "NOTIFY: $NotifyTitle | $NotifyText"
            Show-ScanNotification -Title $NotifyTitle -Text $NotifyText -OpenPath $(if ($Html) { $HtmlPath } else { '' })
        }
        else {
            Write-Host ""
            Write-Host "NOTIFY: none (no new orphaned folders)"
        }
    }

    Write-Host ""
    Write-Host "Nothing was deleted or modified." -ForegroundColor Green

    Exit-Script 0
}

# ------------------------------------------------------------

# Command: delete

# ------------------------------------------------------------


function Invoke-DeleteCommand {
    <#
    .SYNOPSIS
        Deletes the orphaned AppX folders you marked in the scanner's CSV.

    .DESCRIPTION
        Reads the CSV made by WinPkgScan scan (-Csv) and deletes
        only the rows where the Delete column is Yes (also accepts Y, True, 1, X).

        Each marked folder is checked again before anything is deleted. A folder
        is skipped if any check fails:
          - It must be directly inside %LOCALAPPDATA%\Packages of the current user.
          - The FolderName and FullPath columns must match.
          - It must still exist and must not be a link or junction.
          - It must not be registered to an installed app right now.
          - It must not match an exclude pattern.
          - It must not be a Windows component (_cw5n1h2txyewy or
            windows_ie_ac_*), unless -IncludeWindowsComponents.
          - It must be package-named (Name_publisherid), unless -IncludeOtherFolders.
          - It must not contain any links or junctions.
          - Nothing in it may have changed in the last -MinAgeDays days.

        Folders go to the Recycle Bin by default, so they can be restored.
        You are asked to confirm each folder unless you use -Force.
        Every action is written to a log CSV.

    .PARAMETER CsvPath
        The CSV with your Delete marks. If not given, the newest of these is
        used: Orphaned-Appx-Packages.csv (made by the scanner, marked in Excel)
        and WinPkgScan-marked*.csv (saved from the HTML report), looked for on
        your Desktop and in your Downloads folder.

    .PARAMETER SearchFolder
        Folders to look in when -CsvPath is not given. Defaults to your Desktop
        and Downloads folders.

    .PARAMETER AdminChecks
        Auto (default): when running as administrator, also skip folders whose
        app Windows still knows for you in an unfinished state (staged or
        pending). On: always try. Off: never.

    .PARAMETER Permanent
        Delete permanently instead of moving to the Recycle Bin.

    .PARAMETER MinAgeDays
        Skip folders with anything modified in the last N days. Default 30.
        Use 0 to turn this check off.

    .PARAMETER IncludeOtherFolders
        Also allow folders that are not package-named (the scanner's
        "Other folders"). These are often used by Windows itself.

    .PARAMETER IncludeWindowsComponents
        Also allow Windows component folders (publisher _cw5n1h2txyewy, or
        windows_ie_ac_*). Not recommended: these belong to Windows.

    .PARAMETER Exclude
        Folder names never to delete. Wildcards allowed.

    .PARAMETER ExcludeFile
        A text file with one exclude pattern per line (# starts a comment).
        If not given, your own list is read: %LOCALAPPDATA%\WinPkgScan\exclude.txt
        (the app's Settings edit it), plus WinPkgScan.exclude.txt next to this
        script if you still have one from an older version.

    .PARAMETER LogPath
        Where to save the log CSV. Defaults to a timestamped file next to the
        input CSV.

    .PARAMETER Force
        Do not ask before each folder (same as -Confirm:$false). Use with care.

    .PARAMETER NoHistory
        Do not record this run in the scan history
        (%LOCALAPPDATA%\WinPkgScan\history.json), which keeps the total
        space freed with WinPkgScan.

    .PARAMETER NoPause
        Never pause at the end. The script only pauses when it opened its own
        window (a batch file or "Run with PowerShell"), not when run from an
        open PowerShell prompt.

    .EXAMPLE
        WinPkgScan delete -WhatIf
        Shows what would be deleted. Nothing is changed.

    .EXAMPLE
        WinPkgScan delete
        Moves the marked folders to the Recycle Bin, asking before each one.

    .EXAMPLE
        WinPkgScan delete -CsvPath C:\Temp\report.csv -Force -NoPause
        Unattended run: no prompts.

    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        [Parameter(Position = 0)]
        [string]$CsvPath,

        [string[]]$SearchFolder,

        [ValidateSet('Auto', 'On', 'Off')]
        [string]$AdminChecks = 'Auto',

        [switch]$Permanent,

        [ValidateRange(0, 36500)]
        [int]$MinAgeDays = 30,

        [switch]$IncludeOtherFolders,

        [switch]$IncludeWindowsComponents,

        [string[]]$Exclude,

        [string]$ExcludeFile,

        [string]$LogPath,

        [switch]$Force,

        [switch]$NoHistory,

        [switch]$NoPause
    )
    $script:WpsPauseAtEnd = Test-PauseAtEnd -NoPause $NoPause.IsPresent

    # -Force skips the per-folder prompt, unless -Confirm was given explicitly.
    if ($Force.IsPresent -and -not $PSBoundParameters.ContainsKey('Confirm')) {
        $ConfirmPreference = 'None'
    }

    function Get-FolderInfo {
        # Total size, newest write time and whether any link or junction is
        # inside, in one pass.
        param([System.IO.DirectoryInfo]$Folder)
        $size     = [long]0
        $newest   = $Folder.LastWriteTime
        $hasLinks = $false
        foreach ($entry in (Get-ChildItem -LiteralPath $Folder.FullName -Recurse -Force -ErrorAction SilentlyContinue)) {
            if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { $hasLinks = $true }
            if (-not $entry.PSIsContainer) { $size += $entry.Length }
            if ($entry.LastWriteTime -gt $newest) { $newest = $entry.LastWriteTime }
        }
        [PSCustomObject]@{
            SizeMB   = [math]::Round(($size / 1MB), 2)
            Newest   = $newest
            HasLinks = $hasLinks
        }
    }

    function Test-MarkedForDelete {
        param([string]$Value)
        if ($null -eq $Value) { return $false }
        return $Value.Trim() -match '^(yes|y|true|1|x)$'
    }

    function Get-ExcludePattern {
        # Patterns from -Exclude plus the exclude files (one per line, # = comment).
        param([string[]]$FromParameter, [string[]]$Files, [bool]$FileWasGiven)
        $patterns = New-Object System.Collections.Generic.List[string]
        foreach ($p in @($FromParameter)) {
            if (-not [string]::IsNullOrWhiteSpace($p)) { $patterns.Add($p.Trim()) }
        }
        foreach ($file in @($Files)) {
            if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) {
                foreach ($line in (Get-Content -LiteralPath $file)) {
                    $t = $line.Trim()
                    if ($t -and -not $t.StartsWith('#')) { $patterns.Add($t) }
                }
            }
            elseif ($FileWasGiven) {
                Write-Host "WARNING: Exclude file not found: $file" -ForegroundColor Yellow
            }
        }
        return , $patterns.ToArray()
    }

    function Get-MatchingPattern {
        param([string]$Name, [string[]]$Patterns)
        foreach ($p in $Patterns) {
            if ($Name -like $p) { return $p }
        }
        return $null
    }

    function Test-WindowsComponent {
        param([string]$Name)
        $n = $Name.ToLowerInvariant()
        return $n.EndsWith('_cw5n1h2txyewy') -or $n -like 'windows_ie_ac_*'
    }

    function Test-IsAdministrator {
        try {
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        }
        catch {
            return $false
        }
    }

    function Get-CurrentUserSid {
        $sid = $null
        try { $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { $sid = $null }
        # Only used by the test suite on non-Windows systems, where there is no SID.
        if (-not $sid) { $sid = $env:WINPKGSCAN_TEST_SID }
        return $sid
    }

    function Get-RegisteredPackage {
        # All package types (main, framework, optional, resource, bundle), so no
        # registered package family is missed. Falls back if the filter is unsupported.
        try {
            return @(Get-AppxPackage -PackageTypeFilter All -ErrorAction Stop)
        }
        catch {
            return @(Get-AppxPackage -ErrorAction Stop)
        }
    }

    function Get-AdminPackageInfo {
        # Needs administrator rights. Returns:
        #   ForMe:       families Windows knows for this user in any state
        #                (installed, staged, pending), even if not listed above
        #   OtherUsers:  family -> number of other user accounts that have it
        #   Provisioned: families provisioned for new users
        param([string]$Sid)

        $forMe = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $other = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::OrdinalIgnoreCase)
        $prov  = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

        try {
            $all = @(Get-AppxPackage -AllUsers -PackageTypeFilter All -ErrorAction Stop)
        }
        catch {
            $all = @(Get-AppxPackage -AllUsers -ErrorAction Stop)
        }

        foreach ($p in $all) {
            $family = "$($p.PackageFamilyName)"
            if (-not $family) { continue }
            $seen = New-Object 'System.Collections.Generic.HashSet[string]'
            foreach ($u in @($p.PackageUserInformation)) {
                if ($null -eq $u) { continue }
                # Works with live objects and with text from PowerShell 7's
                # Windows PowerShell compatibility layer.
                $text = if ($u.UserSecurityId) {
                    if ($u.UserSecurityId.Sid) { "$($u.UserSecurityId.Sid)" } else { "$($u.UserSecurityId)" }
                }
                else { "$u" }
                $m = [regex]::Match($text, 'S-1-[0-9-]+')
                if (-not $m.Success) { continue }
                $userSid = $m.Value
                if ($Sid -and $userSid -eq $Sid) {
                    [void]$forMe.Add($family)
                }
                elseif ($userSid.StartsWith('S-1-5-21-') -and $seen.Add($userSid)) {
                    if ($other.ContainsKey($family)) { $other[$family] = $other[$family] + 1 } else { $other[$family] = 1 }
                }
            }
        }

        try {
            foreach ($p in @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)) {
                if ($p.DisplayName -and $p.PublisherId) {
                    [void]$prov.Add("$($p.DisplayName)_$($p.PublisherId)")
                }
            }
        }
        catch {
            Write-Verbose "Could not read provisioned packages: $($_.Exception.Message)"
        }

        [PSCustomObject]@{
            ForMe       = $forMe
            OtherUsers  = $other
            Provisioned = $prov
        }
    }

    function Get-DesktopFolder {
        $path = [Environment]::GetFolderPath("Desktop")
        if ([string]::IsNullOrWhiteSpace($path)) { $path = Join-Path $env:USERPROFILE "Desktop" }
        return $path
    }

    function Get-DownloadsFolder {
        # The Downloads folder can be moved, so ask Windows where it is.
        $key  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'
        $name = '{374DE290-123F-4565-9164-39C4925E467B}'
        try {
            $value = (Get-ItemProperty -Path $key -Name $name -ErrorAction Stop).$name
            if ($value) { return $value }
        }
        catch {
            Write-Verbose "Downloads folder not found in the registry: $($_.Exception.Message)"
        }
        $base = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
        return Join-Path $base "Downloads"
    }

    function Find-NewestFile {
        param([string[]]$Folders, [string[]]$Patterns)
        $found = foreach ($folder in $Folders) {
            if ($folder -and (Test-Path -LiteralPath $folder -PathType Container)) {
                foreach ($pattern in $Patterns) {
                    Get-ChildItem -LiteralPath $folder -Filter $pattern -File -ErrorAction SilentlyContinue
                }
            }
        }
        return $found | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }

    function Read-CsvFile {
        # Reads a CSV saved by WinPkgScan, a browser or Excel. Detects the text
        # encoding (UTF-8 with or without BOM, UTF-16, or Excel's ANSI code page)
        # and the separator ("," or ";").
        param([string]$Path)
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
        }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
            $text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
        }
        else {
            try {
                $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
            }
            catch {
                $codePage = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage
                $text = [System.Text.Encoding]::GetEncoding($codePage).GetString($bytes)
            }
        }
        $rows = @($text | ConvertFrom-Csv)
        if ($rows.Count -gt 0 -and -not ($rows[0].PSObject.Properties.Name -contains 'FullPath')) {
            $rows = @($text | ConvertFrom-Csv -Delimiter ';')
        }
        return , $rows
    }

    function Get-HistoryPath {
        return Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'history.json'
    }

    function Read-History {
        # Scan history: past scans (with folder names), removals and restores.
        param([string]$Path)
        $history = [PSCustomObject]@{ Scans = @(); Removals = @(); Restores = @() }
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $history }
        try {
            $text = [System.IO.File]::ReadAllText($Path)
            if ($text.Trim()) {
                $data = $text | ConvertFrom-Json -ErrorAction Stop
                if ($data.Scans)    { $history.Scans    = @($data.Scans) }
                if ($data.Removals) { $history.Removals = @($data.Removals) }
                if ($data.Restores) { $history.Restores = @($data.Restores) }
            }
        }
        catch {
            Write-Host "WARNING: The scan history could not be read, so it starts again: $($_.Exception.Message)" -ForegroundColor Yellow
            try {
                Copy-Item -LiteralPath $Path -Destination "$Path.bad" -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
            }
            catch {
                Write-Verbose "Could not keep a copy of the unreadable history: $($_.Exception.Message)"
            }
        }
        return $history
    }

    function Save-History {
        param($History, [string]$Path)
        $dir = Split-Path -Path $Path -Parent
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force -WhatIf:$false -Confirm:$false | Out-Null
        }
        $data = [ordered]@{
            Version  = 1
            Scans    = @(@($History.Scans)    | Select-Object -Last 50)
            Removals = @(@($History.Removals) | Select-Object -Last 1000)
            Restores = @(@($History.Restores) | Select-Object -Last 1000)
        }
        $json = ConvertTo-Json -InputObject $data -Depth 6
        [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($true)))
    }

    function Get-FreedMB {
        # Space freed with WinPkgScan: removals minus restores.
        param($History)
        $freed = 0.0
        foreach ($r in @($History.Removals)) { if ($r) { $freed += [double]$r.FreedMB } }
        foreach ($r in @($History.Restores)) { if ($r) { $freed -= [double]$r.SizeMB } }
        if ($freed -lt 0) { $freed = 0 }
        return [math]::Round($freed, 2)
    }

    $PackagesPath = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA "Packages"))

    # Exclude lists: the one next to the scripts, and your own one (the app's
    # Settings edit it). -ExcludeFile uses only the file given.
    if ([string]::IsNullOrWhiteSpace($ExcludeFile)) {
        $ExcludeFiles = @(
            (Join-Path $WpsAppFolder "WinPkgScan.exclude.txt")
            (Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'exclude.txt')
        )
        $ExcludeFileGiven = $false
    }
    else {
        $ExcludeFiles = @($ExcludeFile)
        $ExcludeFileGiven = $true
    }
    $ExcludePatterns = Get-ExcludePattern -FromParameter $Exclude -Files $ExcludeFiles -FileWasGiven $ExcludeFileGiven

    # Package folders end in "_" + a 13-character publisher ID.
    $PackageNamePattern = '^.+_[0-9a-hjkmnp-tv-z]{13}$'

    $CsvPicked = $false
    if ([string]::IsNullOrWhiteSpace($CsvPath)) {
        if (-not $SearchFolder) {
            $SearchFolder = @((Get-DesktopFolder), (Get-DownloadsFolder)) | Select-Object -Unique
        }
        $newest = Find-NewestFile -Folders $SearchFolder -Patterns 'Orphaned-Appx-Packages.csv', 'WinPkgScan-marked*.csv'
        if ($newest) {
            $CsvPath   = $newest.FullName
            $CsvPicked = $true
        }
        else {
            $CsvPath = Join-Path $SearchFolder[0] "Orphaned-Appx-Packages.csv"
        }
    }

    $Mode = if ($Permanent) { "PERMANENT DELETE" } else { "Move to Recycle Bin" }

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host " AppData\Local\Packages Orphan Remover v$ScriptVersion" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "CSV:            $CsvPath"
    if ($CsvPicked) {
        Write-Host "                (newest marked file found; use -CsvPath to choose another)" -ForegroundColor Gray
    }
    Write-Host "Mode:           $Mode" -ForegroundColor $(if ($Permanent) { 'Red' } else { 'White' })
    Write-Host "Skip if newer:  $(if ($MinAgeDays -gt 0) { "$MinAgeDays days" } else { 'off' })"
    Write-Host "Other folders:  $(if ($IncludeOtherFolders) { 'allowed' } else { 'skipped' })"
    Write-Host "Windows parts:  $(if ($IncludeWindowsComponents) { 'ALLOWED' } else { 'skipped' })" -ForegroundColor $(if ($IncludeWindowsComponents) { 'Red' } else { 'White' })
    Write-Host "Exclusions:     $(if ($ExcludePatterns.Count -gt 0) { $ExcludePatterns -join ', ' } else { 'none' })"
    if ($WhatIfPreference) {
        Write-Host "WhatIf:         on (nothing will be deleted)" -ForegroundColor Yellow
    }
    Write-Host ""

    # ------------------------------------------------------------
    # Read the CSV
    # ------------------------------------------------------------

    if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) {
        Write-Host "ERROR: CSV file was not found." -ForegroundColor Red
        Write-Host "Scan first (WinPkgScan scan -Html), then mark folders in the HTML report and"
        Write-Host "click Save marked CSV, or type Yes in the Delete column in Excel."
        Exit-Script 1
    }

    try {
        $Rows = Read-CsvFile -Path $CsvPath
    }
    catch {
        Write-Host "ERROR: Could not read the CSV file." -ForegroundColor Red
        Write-Host $_.Exception.Message
        Write-Host "If it is open in Excel, close it and try again."
        Exit-Script 1
    }

    # A scan that found nothing gives a CSV with no rows (or an empty file).
    if ($Rows.Count -eq 0) {
        Write-Host "The CSV has no folders in it. Nothing to do." -ForegroundColor Green
        Exit-Script 0
    }

    $Columns = @($Rows[0].PSObject.Properties.Name)
    foreach ($required in 'FolderName', 'FullPath', 'Delete') {
        if ($Columns -notcontains $required) {
            Write-Host "ERROR: The CSV has no '$required' column." -ForegroundColor Red
            if ($required -eq 'Delete') {
                Write-Host "Add a column named Delete and type Yes on each row to remove."
            }
            else {
                Write-Host "Use the CSV made by WinPkgScan scan -Csv."
            }
            Exit-Script 1
        }
    }

    $Marked = @($Rows | Where-Object { Test-MarkedForDelete $_.Delete })
    Write-Host "Rows in CSV:        $($Rows.Count)"
    Write-Host "Rows marked Delete: $($Marked.Count)"
    Write-Host ""

    if ($Marked.Count -eq 0) {
        Write-Host "Nothing to do. Type Yes in the Delete column for each folder to remove." -ForegroundColor Green
        Exit-Script 0
    }

    # ------------------------------------------------------------
    # Get currently registered AppX packages
    # ------------------------------------------------------------

    Write-Host "Reading installed AppX packages..." -ForegroundColor Yellow
    try {
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            Import-Module Appx -UseWindowsPowerShell -ErrorAction Stop -WarningAction SilentlyContinue
        }
        $InstalledPackages = Get-RegisteredPackage
    }
    catch {
        Write-Host "ERROR: Could not read installed AppX packages." -ForegroundColor Red
        Write-Host $_.Exception.Message
        Write-Host "Nothing was deleted." -ForegroundColor Green
        Exit-Script 1
    }

    $InstalledFamilyNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($Package in $InstalledPackages) {
        if (-not [string]::IsNullOrWhiteSpace($Package.PackageFamilyName)) {
            [void]$InstalledFamilyNames.Add($Package.PackageFamilyName)
        }
    }

    if ($InstalledFamilyNames.Count -eq 0) {
        Write-Host "ERROR: No registered AppX packages were returned." -ForegroundColor Red
        Write-Host "Nothing was deleted, to avoid removing folders of installed apps." -ForegroundColor Red
        Exit-Script 1
    }
    Write-Host "Registered packages found: $($InstalledFamilyNames.Count)"

    $AdminInfo = $null
    $UseAdmin  = ($AdminChecks -eq 'On') -or ($AdminChecks -eq 'Auto' -and (Test-IsAdministrator))
    if ($UseAdmin) {
        try {
            $AdminInfo = Get-AdminPackageInfo -Sid (Get-CurrentUserSid)
            Write-Host "Administrator checks:      on"
        }
        catch {
            Write-Host "WARNING: Administrator checks failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    Write-Host ""

    if (-not $Permanent) {
        Add-Type -AssemblyName Microsoft.VisualBasic
    }

    # ------------------------------------------------------------
    # Check and delete each marked folder
    # ------------------------------------------------------------

    $Cutoff = (Get-Date).AddDays(-$MinAgeDays)
    $Log    = New-Object System.Collections.Generic.List[object]

    foreach ($Row in $Marked) {

        $name   = "$($Row.FolderName)".Trim()
        $raw    = "$($Row.FullPath)".Trim()
        $action = $null
        $reason = ""
        $sizeMB = ""
        $full   = $raw

        # 1. Path must be directly inside this user's Packages folder.
        try {
            $full = [System.IO.Path]::GetFullPath($raw).TrimEnd('\', '/')
        }
        catch {
            $action = "Skipped"; $reason = "Invalid path"
        }

        if (-not $action) {
            $parent = [System.IO.Path]::GetDirectoryName($full)
            $leaf   = [System.IO.Path]::GetFileName($full)
            if ([string]::IsNullOrWhiteSpace($raw) -or
                -not [string]::Equals($parent, $PackagesPath, [StringComparison]::OrdinalIgnoreCase)) {
                $action = "Skipped"; $reason = "Not directly inside $PackagesPath"
            }
            elseif (-not [string]::Equals($leaf, $name, [StringComparison]::OrdinalIgnoreCase)) {
                $action = "Skipped"; $reason = "FolderName and FullPath do not match"
            }
        }

        # 2. Must still exist, and must not be a link or junction.
        $item = $null
        if (-not $action) {
            $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue
            if ($null -eq $item) {
                $action = "Skipped"; $reason = "Folder not found (already removed?)"
            }
            elseif (-not $item.PSIsContainer) {
                $action = "Skipped"; $reason = "Not a folder"
            }
            elseif ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $action = "Skipped"; $reason = "Link or junction (not followed)"
            }
        }

        # 3. Must not belong to an installed app, be excluded, be a Windows
        #    component, or (by default) be a non-package folder.
        if (-not $action) {
            $excludedBy = Get-MatchingPattern -Name $item.Name -Patterns $ExcludePatterns
            if ($InstalledFamilyNames.Contains($item.Name)) {
                $action = "Skipped"; $reason = "Registered to an installed app"
            }
            elseif ($AdminInfo -and $AdminInfo.ForMe.Contains($item.Name)) {
                $action = "Skipped"; $reason = "App still known to Windows for you (staged or pending)"
            }
            elseif ($excludedBy) {
                $action = "Skipped"; $reason = "Excluded by pattern '$excludedBy'"
            }
            elseif (-not $IncludeWindowsComponents -and (Test-WindowsComponent $item.Name)) {
                $action = "Skipped"; $reason = "Windows component (keep)"
            }
            elseif (-not $IncludeOtherFolders -and $item.Name.ToLowerInvariant() -notmatch $PackageNamePattern) {
                $action = "Skipped"; $reason = "Not a package-named folder (use -IncludeOtherFolders)"
            }
        }

        # 4. Must not have been modified recently.
        if (-not $action) {
            $info   = Get-FolderInfo -Folder $item
            $sizeMB = $info.SizeMB
            # Windows PowerShell 5.1 can follow a junction inside a folder and
            # delete the target's contents, so never delete such folders.
            if ($info.HasLinks) {
                $action = "Skipped"; $reason = "Contains links or junctions (delete manually)"
            }
            elseif ($MinAgeDays -gt 0 -and $info.Newest -gt $Cutoff) {
                $action = "Skipped"
                $reason = "Modified $($info.Newest.ToString('yyyy-MM-dd')), within $MinAgeDays days"
            }
        }

        # 5. Confirm and delete.
        if (-not $action) {
            $verb = if ($Permanent) { "Permanently delete ($sizeMB MB)" } else { "Move to Recycle Bin ($sizeMB MB)" }
            # ShouldProcess asks the user. It throws if nobody can answer
            # (e.g. a scheduled task), so treat that as "not confirmed".
            $confirmed = $false
            $askFailed = $false
            try {
                $confirmed = $PSCmdlet.ShouldProcess($full, $verb)
            }
            catch {
                $askFailed = $true
            }

            if ($askFailed) {
                $action = "Skipped"; $reason = "Could not ask for confirmation (use -Force for unattended runs)"
            }
            elseif ($confirmed) {
                try {
                    if ($Permanent) {
                        Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop -Confirm:$false -WhatIf:$false
                        $action = "Deleted"
                    }
                    else {
                        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                            $full,
                            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,
                            [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException)
                        $action = "Recycled"
                    }
                    if (Test-Path -LiteralPath $full) {
                        $action = "Failed"; $reason = "Folder still exists after delete"
                    }
                }
                catch {
                    $action = "Failed"; $reason = $_.Exception.Message
                }
            }
            elseif ($WhatIfPreference) {
                $action = "WhatIf"
            }
            else {
                $action = "Skipped"; $reason = "Not confirmed"
            }
        }

        $colour = switch ($action) {
            'Recycled' { 'Green' }
            'Deleted'  { 'Green' }
            'WhatIf'   { 'Yellow' }
            'Failed'   { 'Red' }
            default    { 'Gray' }
        }
        $line = "{0,-9} {1}" -f $action, $name
        if ($reason) { $line += "  ($reason)" }
        Write-Host $line -ForegroundColor $colour

        $Log.Add([PSCustomObject]@{
            Time       = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            Action     = $action
            FolderName = $name
            SizeMB     = $sizeMB
            FullPath   = $full
            Reason     = $reason
        })
    }

    # ------------------------------------------------------------
    # Summary and log
    # ------------------------------------------------------------

    function Get-ActionCount {
        param([string]$Name)
        return @($Log | Where-Object Action -eq $Name).Count
    }

    $Removed = @($Log | Where-Object { $_.Action -in 'Recycled', 'Deleted' })
    $FreedMB = 0
    if ($Removed.Count -gt 0) {
        $FreedMB = [math]::Round((($Removed | Measure-Object -Property SizeMB -Sum).Sum), 2)
    }
    $FailedCount = Get-ActionCount 'Failed'

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host " Summary" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host "Moved to Recycle Bin: $(Get-ActionCount 'Recycled')"
    Write-Host "Permanently deleted:  $(Get-ActionCount 'Deleted')"
    if ($WhatIfPreference) {
        Write-Host "Would be removed:     $(Get-ActionCount 'WhatIf')"
    }
    Write-Host "Skipped:              $(Get-ActionCount 'Skipped')"
    Write-Host "Failed:               $FailedCount"
    Write-Host "Space freed:          $FreedMB MB"

    if ([string]::IsNullOrWhiteSpace($LogPath)) {
        $csvDir  = Split-Path -Path ([System.IO.Path]::GetFullPath($CsvPath)) -Parent
        $LogPath = Join-Path $csvDir ("WinPkgScan-DeleteLog-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    }

    $LogSaved = $false
    try {
        $logDir = Split-Path -Path $LogPath -Parent
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force -WhatIf:$false -Confirm:$false | Out-Null
        }
        $Log | Export-Csv -LiteralPath $LogPath -NoTypeInformation -Encoding UTF8 -Force -WhatIf:$false -Confirm:$false -ErrorAction Stop
        $LogSaved = $true
        Write-Host ""
        Write-Host "Log saved:" -ForegroundColor Green
        Write-Host $LogPath
    }
    catch {
        Write-Host ""
        Write-Host "WARNING: Could not save the log: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # Add this run to the scan history (total space freed with WinPkgScan).
    # The log path lets the app restore this delete later.
    if (-not $NoHistory -and -not $WhatIfPreference -and $Removed.Count -gt 0) {
        try {
            $HistoryPath = Get-HistoryPath
            $History = Read-History -Path $HistoryPath
            $History.Removals = @(@($History.Removals) + [PSCustomObject]@{
                Time    = (Get-Date).ToString('yyyy-MM-dd HH:mm')
                Folders = $Removed.Count
                FreedMB = $FreedMB
                Mode    = if ($Permanent) { 'Deleted' } else { 'Recycled' }
                Log     = if ($LogSaved) { (Resolve-Path -LiteralPath $LogPath).ProviderPath } else { '' }
            })
            Save-History -History $History -Path $HistoryPath
            Write-Host "Freed with WinPkgScan so far: $(Get-FreedMB $History) MB"
        }
        catch {
            Write-Host "WARNING: Could not update the scan history: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if (Get-ActionCount 'Recycled') {
        Write-Host ""
        Write-Host "Removed folders can be restored from the Recycle Bin." -ForegroundColor Green
    }

    if ($FailedCount -gt 0) {
        Exit-Script 1
    }
    Exit-Script 0
}

# ------------------------------------------------------------

# Command: restore

# ------------------------------------------------------------


function Invoke-RestoreCommand {
    <#
    .SYNOPSIS
        Puts folders removed by WinPkgScan delete back from the
        Recycle Bin.

    .DESCRIPTION
        Reads a delete log (WinPkgScan-DeleteLog-*.csv) and restores every
        folder with the action "Recycled" to where it was.

        - Folders deleted with -Permanent cannot be restored.
        - A folder is skipped if something already exists at its original path,
          or if it is no longer in the Recycle Bin.
        - Only folders from your own %LOCALAPPDATA%\Packages are restored.

    .PARAMETER LogPath
        The delete log to read. If not given, the newest
        WinPkgScan-DeleteLog-*.csv on your Desktop or in your Downloads folder
        is used.

    .PARAMETER SearchFolder
        Folders to look in when -LogPath is not given. Defaults to your Desktop
        and Downloads folders.

    .PARAMETER Name
        Only restore folders whose name matches. Wildcards allowed.

    .PARAMETER NoHistory
        Do not record this run in the scan history
        (%LOCALAPPDATA%\WinPkgScan\history.json), which keeps the total
        space freed with WinPkgScan (restored folders are subtracted).

    .PARAMETER NoPause
        Never pause at the end. The script only pauses when it opened its own
        window (a batch file or "Run with PowerShell"), not when run from an
        open PowerShell prompt.

    .EXAMPLE
        WinPkgScan restore -WhatIf
        Shows what would be restored from the newest delete log.

    .EXAMPLE
        WinPkgScan restore -Name 'Contoso.*'

    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Position = 0)]
        [string]$LogPath,

        [string[]]$SearchFolder,

        [string[]]$Name,

        [switch]$NoHistory,

        [switch]$NoPause
    )
    $script:WpsPauseAtEnd = Test-PauseAtEnd -NoPause $NoPause.IsPresent

    function Get-DesktopFolder {
        $path = [Environment]::GetFolderPath("Desktop")
        if ([string]::IsNullOrWhiteSpace($path)) { $path = Join-Path $env:USERPROFILE "Desktop" }
        return $path
    }

    function Get-DownloadsFolder {
        # The Downloads folder can be moved, so ask Windows where it is.
        $key  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'
        $name = '{374DE290-123F-4565-9164-39C4925E467B}'
        try {
            $value = (Get-ItemProperty -Path $key -Name $name -ErrorAction Stop).$name
            if ($value) { return $value }
        }
        catch {
            Write-Verbose "Downloads folder not found in the registry: $($_.Exception.Message)"
        }
        $base = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
        return Join-Path $base "Downloads"
    }

    function Find-NewestFile {
        param([string[]]$Folders, [string[]]$Patterns)
        $found = foreach ($folder in $Folders) {
            if ($folder -and (Test-Path -LiteralPath $folder -PathType Container)) {
                foreach ($pattern in $Patterns) {
                    Get-ChildItem -LiteralPath $folder -Filter $pattern -File -ErrorAction SilentlyContinue
                }
            }
        }
        return $found | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }

    function Read-CsvFile {
        # Reads a CSV saved by WinPkgScan, a browser or Excel. Detects the text
        # encoding (UTF-8 with or without BOM, UTF-16, or Excel's ANSI code page)
        # and the separator ("," or ";").
        param([string]$Path)
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
        }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
            $text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
        }
        else {
            try {
                $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
            }
            catch {
                $codePage = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage
                $text = [System.Text.Encoding]::GetEncoding($codePage).GetString($bytes)
            }
        }
        $rows = @($text | ConvertFrom-Csv)
        if ($rows.Count -gt 0 -and -not ($rows[0].PSObject.Properties.Name -contains 'FullPath')) {
            $rows = @($text | ConvertFrom-Csv -Delimiter ';')
        }
        return , $rows
    }

    function Get-LongPath {
        # Expands Windows 8.3 short names (e.g. C:\Users\RUNNER~1) so two
        # spellings of the same path compare equal. Other systems: unchanged.
        param([string]$Path)
        if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or [string]::IsNullOrWhiteSpace($Path)) {
            return $Path
        }
        try {
            if (-not ('WinPkgScanNative.PathApi' -as [type])) {
                Add-Type -Namespace WinPkgScanNative -Name PathApi -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint size);
'@
            }
            $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
            # Expand the deepest part that exists, then add the rest back.
            $existing = $full
            $rest = @()
            while ($existing -and -not (Test-Path -LiteralPath $existing)) {
                $rest = @([System.IO.Path]::GetFileName($existing)) + $rest
                $existing = [System.IO.Path]::GetDirectoryName($existing)
            }
            if (-not $existing) { return $full }
            $buffer = New-Object System.Text.StringBuilder 1024
            $length = [WinPkgScanNative.PathApi]::GetLongPathName($existing, $buffer, [uint32]$buffer.Capacity)
            $long = if ($length -gt 0 -and $length -lt $buffer.Capacity) { $buffer.ToString() } else { $existing }
            foreach ($part in $rest) { $long = Join-Path $long $part }
            return $long.TrimEnd('\', '/')
        }
        catch {
            Write-Verbose "Could not expand $Path : $($_.Exception.Message)"
            return $Path
        }
    }

    function Get-HistoryPath {
        return Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'history.json'
    }

    function Read-History {
        # Scan history: past scans (with folder names), removals and restores.
        param([string]$Path)
        $history = [PSCustomObject]@{ Scans = @(); Removals = @(); Restores = @() }
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $history }
        try {
            $text = [System.IO.File]::ReadAllText($Path)
            if ($text.Trim()) {
                $data = $text | ConvertFrom-Json -ErrorAction Stop
                if ($data.Scans)    { $history.Scans    = @($data.Scans) }
                if ($data.Removals) { $history.Removals = @($data.Removals) }
                if ($data.Restores) { $history.Restores = @($data.Restores) }
            }
        }
        catch {
            Write-Host "WARNING: The scan history could not be read, so it starts again: $($_.Exception.Message)" -ForegroundColor Yellow
            try {
                Copy-Item -LiteralPath $Path -Destination "$Path.bad" -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
            }
            catch {
                Write-Verbose "Could not keep a copy of the unreadable history: $($_.Exception.Message)"
            }
        }
        return $history
    }

    function Save-History {
        param($History, [string]$Path)
        $dir = Split-Path -Path $Path -Parent
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force -WhatIf:$false -Confirm:$false | Out-Null
        }
        $data = [ordered]@{
            Version  = 1
            Scans    = @(@($History.Scans)    | Select-Object -Last 50)
            Removals = @(@($History.Removals) | Select-Object -Last 1000)
            Restores = @(@($History.Restores) | Select-Object -Last 1000)
        }
        $json = ConvertTo-Json -InputObject $data -Depth 6
        [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($true)))
    }

    function Get-RecycleBinFolder {
        # Every folder in the Recycle Bin, with where it came from.
        $shell = New-Object -ComObject Shell.Application
        $bin   = $shell.Namespace(10)
        foreach ($entry in @($bin.Items())) {
            $from = $entry.ExtendedProperty('System.Recycle.DeletedFrom')
            if (-not $from) { $from = $bin.GetDetailsOf($entry, 1) }
            if (-not $from) { continue }
            $when = $entry.ExtendedProperty('System.Recycle.DateDeleted')
            [PSCustomObject]@{
                OriginalPath = Get-LongPath (Join-Path $from $entry.Name)
                DateDeleted  = if ($when) { [datetime]$when } else { [datetime]::MinValue }
                Entry        = $entry
            }
        }
    }

    $PackagesPath = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA "Packages"))
    $PackagesLong = Get-LongPath $PackagesPath

    $LogPicked = $false
    if ([string]::IsNullOrWhiteSpace($LogPath)) {
        if (-not $SearchFolder) {
            $SearchFolder = @((Get-DesktopFolder), (Get-DownloadsFolder)) | Select-Object -Unique
        }
        $newest = Find-NewestFile -Folders $SearchFolder -Patterns 'WinPkgScan-DeleteLog-*.csv'
        if ($newest) {
            $LogPath   = $newest.FullName
            $LogPicked = $true
        }
    }

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host " AppData\Local\Packages Folder Restore v$ScriptVersion" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""

    if ([string]::IsNullOrWhiteSpace($LogPath) -or -not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        Write-Host "ERROR: No delete log was found." -ForegroundColor Red
        Write-Host "Delete logs are named WinPkgScan-DeleteLog-<date-time>.csv and are saved"
        Write-Host "next to the CSV you deleted from. Use -LogPath to choose one."
        Exit-Script 1
    }

    Write-Host "Log:  $LogPath"
    if ($LogPicked) {
        Write-Host "      (newest delete log found; use -LogPath to choose another)" -ForegroundColor Gray
    }
    if ($WhatIfPreference) {
        Write-Host "WhatIf: on (nothing will be restored)" -ForegroundColor Yellow
    }
    Write-Host ""

    try {
        $Rows = Read-CsvFile -Path $LogPath
    }
    catch {
        Write-Host "ERROR: Could not read the delete log: $($_.Exception.Message)" -ForegroundColor Red
        Exit-Script 1
    }

    if ($Rows.Count -gt 0 -and -not ($Rows[0].PSObject.Properties.Name -contains 'Action')) {
        Write-Host "ERROR: This is not a WinPkgScan delete log (no Action column)." -ForegroundColor Red
        Exit-Script 1
    }

    $Recycled  = @($Rows | Where-Object { $_.Action -eq 'Recycled' })
    $Permanent = @($Rows | Where-Object { $_.Action -eq 'Deleted' })
    if ($Name) {
        $Recycled = @($Recycled | Where-Object { $n = $_.FolderName; @($Name | Where-Object { $n -like $_ }).Count -gt 0 })
    }

    Write-Host "Moved to Recycle Bin in this log: $($Recycled.Count)"
    if ($Permanent.Count -gt 0) {
        Write-Host "Permanently deleted (cannot be restored): $($Permanent.Count)" -ForegroundColor Yellow
    }
    Write-Host ""

    if ($Recycled.Count -eq 0) {
        Write-Host "Nothing to restore." -ForegroundColor Green
        Exit-Script 0
    }

    try {
        $InBin = @(Get-RecycleBinFolder)
    }
    catch {
        Write-Host "ERROR: Could not open the Recycle Bin: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Restore needs Windows. You can also restore the folders by hand from the Recycle Bin."
        Exit-Script 1
    }

    $Results = New-Object System.Collections.Generic.List[object]

    foreach ($Row in $Recycled) {
        $target = Get-LongPath ([System.IO.Path]::GetFullPath("$($Row.FullPath)").TrimEnd('\', '/'))
        $action = $null
        $reason = ""

        if (-not [string]::Equals([System.IO.Path]::GetDirectoryName($target), $PackagesLong, [StringComparison]::OrdinalIgnoreCase)) {
            $action = "Skipped"; $reason = "Not in your Packages folder"
        }
        elseif (Test-Path -LiteralPath $target) {
            $action = "Skipped"; $reason = "Something already exists at the original path"
        }

        if (-not $action) {
            # If the same folder was recycled more than once, restore the newest.
            $match = $InBin |
                Where-Object { [string]::Equals($_.OriginalPath.TrimEnd('\', '/'), $target, [StringComparison]::OrdinalIgnoreCase) } |
                Sort-Object DateDeleted -Descending |
                Select-Object -First 1
            if (-not $match) {
                $action = "Skipped"; $reason = "Not in the Recycle Bin (emptied or already restored?)"
            }
            elseif ($PSCmdlet.ShouldProcess($target, "Restore from Recycle Bin")) {
                try {
                    $match.Entry.InvokeVerb('undelete')
                    for ($i = 0; $i -lt 20 -and -not (Test-Path -LiteralPath $target); $i++) {
                        Start-Sleep -Milliseconds 250
                    }
                    if (Test-Path -LiteralPath $target) { $action = "Restored" }
                    else { $action = "Failed"; $reason = "Folder did not reappear" }
                }
                catch {
                    $action = "Failed"; $reason = $_.Exception.Message
                }
            }
            elseif ($WhatIfPreference) {
                $action = "WhatIf"
            }
            else {
                $action = "Skipped"; $reason = "Not confirmed"
            }
        }

        $colour = switch ($action) {
            'Restored' { 'Green' }
            'WhatIf'   { 'Yellow' }
            'Failed'   { 'Red' }
            default    { 'Gray' }
        }
        $line = "{0,-9} {1}" -f $action, $Row.FolderName
        if ($reason) { $line += "  ($reason)" }
        Write-Host $line -ForegroundColor $colour
        $sizeValue = 0.0
        [void][double]::TryParse("$($Row.SizeMB)", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sizeValue)
        $Results.Add([PSCustomObject]@{ Action = $action; FolderName = $Row.FolderName; SizeMB = $sizeValue })
    }

    $restored = @($Results | Where-Object Action -eq 'Restored').Count
    $failed   = @($Results | Where-Object Action -eq 'Failed').Count
    $skipped  = @($Results | Where-Object Action -eq 'Skipped').Count

    Write-Host ""
    Write-Host "Restored: $restored   Skipped: $skipped   Failed: $failed"

    # Restored folders take space again: record that in the scan history.
    if (-not $NoHistory -and $restored -gt 0) {
        try {
            $restoredMB = [math]::Round((($Results | Where-Object Action -eq 'Restored' | Measure-Object -Property SizeMB -Sum).Sum), 2)
            $HistoryPath = Get-HistoryPath
            $History = Read-History -Path $HistoryPath
            $History.Restores = @(@($History.Restores) + [PSCustomObject]@{
                Time    = (Get-Date).ToString('yyyy-MM-dd HH:mm')
                Folders = $restored
                SizeMB  = $restoredMB
                Log     = (Resolve-Path -LiteralPath $LogPath).ProviderPath
            })
            Save-History -History $History -Path $HistoryPath
        }
        catch {
            Write-Host "WARNING: Could not update the scan history: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if ($failed -gt 0) { Exit-Script 1 }
    Exit-Script 0
}

# ------------------------------------------------------------

# Command: schedule

# ------------------------------------------------------------


function Invoke-ScheduleCommand {
    <#
    .SYNOPSIS
        Turns the scheduled WinPkgScan scan on or off, or shows it.

    .DESCRIPTION
        Adds a task to Windows Task Scheduler that scans for leftover app
        folders daily or weekly, for you only, while you are signed in. No
        administrator rights are needed.

        - The scan is read-only: it never removes anything.
        - When it finds orphaned folders that were not there at the last scan,
          it shows a Windows notification. Clicking it opens the HTML report.
        - The results go to %LOCALAPPDATA%\WinPkgScan\app, so the WinPkgScan
          app shows them the next time you open it.
        - If the computer is off at the scheduled time, the scan runs as soon
          as possible afterwards.

        The task runs the scanner in this script's folder. If you move or
        delete that folder, run this script again from the new place.

    .PARAMETER Frequency
        Daily, Weekly, or Off to remove the scheduled scan.

    .PARAMETER Day
        The day for weekly scans. Default: Sunday.

    .PARAMETER Time
        The time of day, 24-hour HH:mm. Default: 19:00.

    .PARAMETER Show
        Show the current schedule and change nothing. This is also what
        happens when -Frequency is not given. Returns an object with the
        details.

    .PARAMETER TaskName
        The name of the task in Task Scheduler.

    .PARAMETER NoPause
        Never pause at the end. The script only pauses when it opened its own
        window, not when run from an open PowerShell prompt.

    .EXAMPLE
        WinPkgScan schedule -Frequency Weekly -Day Sunday -Time 19:00

    .EXAMPLE
        WinPkgScan schedule -Frequency Off

    .EXAMPLE
        WinPkgScan schedule -Show

    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        [ValidateSet('Daily', 'Weekly', 'Off')]
        [string]$Frequency,

        [ValidateSet('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')]
        [string]$Day = 'Sunday',

        [string]$Time = '19:00',

        [switch]$Show,

        [string]$TaskName = 'WinPkgScan scheduled scan',

        [switch]$NoPause
    )
    $script:WpsPauseAtEnd = Test-PauseAtEnd -NoPause $NoPause.IsPresent

    function ConvertTo-ScheduleTime {
        # "7:05" or "19:00" -> a DateTime today at that time, or $null.
        param([string]$Text)
        $parsed = [datetime]::MinValue
        $ok = [datetime]::TryParseExact("$Text".Trim(), [string[]]@('H:mm', 'HH:mm'),
            [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)
        if (-not $ok) { return $null }
        return (Get-Date).Date.Add($parsed.TimeOfDay)
    }

    function Get-ScheduleText {
        param([string]$Frequency, [string]$Day, [string]$Time)
        if ($Frequency -eq 'Weekly') { return "Weekly on $Day at $Time" }
        if ($Frequency -eq 'Daily') { return "Daily at $Time" }
        return 'Off'
    }

    function Get-ScheduleDescription {
        # Stored in the task, so -Show and the app can read the schedule back.
        param([string]$Frequency, [string]$Day, [string]$Time)
        return "WinPkgScan schedule: $Frequency $Day $Time. Scans for leftover app folders (read-only) and shows a notification when new ones are found."
    }

    function ConvertFrom-ScheduleDescription {
        param([string]$Description)
        $m = [regex]::Match("$Description", 'WinPkgScan schedule: (Daily|Weekly) (\w+) (\d{1,2}:\d{2})')
        if (-not $m.Success) { return $null }
        return [PSCustomObject]@{ Frequency = $m.Groups[1].Value; Day = $m.Groups[2].Value; Time = $m.Groups[3].Value }
    }

    function Get-CurrentUserName {
        try { return [Security.Principal.WindowsIdentity]::GetCurrent().Name }
        catch { return "$env:USERDOMAIN\$env:USERNAME" }
    }

    function Get-ScheduleState {
        # The current schedule, from Task Scheduler.
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $task) {
            return [PSCustomObject]@{ Enabled = $false; Frequency = 'Off'; Day = ''; Time = ''; Text = 'Off'; NextRun = $null; LastRun = $null }
        }
        $parsed = ConvertFrom-ScheduleDescription -Description $task.Description
        $info = $null
        try { $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction Stop } catch { $info = $null }
        $state = [PSCustomObject]@{
            Enabled   = ("$($task.State)" -ne 'Disabled')
            Frequency = if ($parsed) { $parsed.Frequency } else { 'Custom' }
            Day       = if ($parsed) { $parsed.Day } else { '' }
            Time      = if ($parsed) { $parsed.Time } else { '' }
            Text      = if ($parsed) { Get-ScheduleText -Frequency $parsed.Frequency -Day $parsed.Day -Time $parsed.Time } else { 'Custom (changed in Task Scheduler)' }
            NextRun   = if ($info) { $info.NextRunTime } else { $null }
            LastRun   = if ($info) { $info.LastRunTime } else { $null }
        }
        return $state
    }

    function Write-ScheduleState {
        param($State)
        Write-Host "Scheduled scan: $($State.Text)$(if ($State.Frequency -ne 'Off' -and -not $State.Enabled) { ' (disabled in Task Scheduler)' })"
        if ($State.NextRun) { Write-Host "Next scan:      $($State.NextRun)" }
        if ($State.LastRun -and $State.LastRun.Year -gt 2000) { Write-Host "Last scan:      $($State.LastRun)" }
    }

    # ------------------------------------------------------------
    # Main
    # ------------------------------------------------------------

    Write-Host ""
    Write-Host "WinPkgScan scheduled scan (v$ScriptVersion)" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: Task Scheduler commands are not available. Scheduled scans need Windows." -ForegroundColor Red
        Exit-Script 1
    }

    try {
        if ($Show -or -not $Frequency) {
            $state = Get-ScheduleState
            Write-ScheduleState -State $state
            Write-Output $state
            Exit-Script 0
        }

        if ($Frequency -eq 'Off') {
            if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
                if ($PSCmdlet.ShouldProcess($TaskName, 'Remove the scheduled scan')) {
                    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
                    Write-Host "The scheduled scan is turned off." -ForegroundColor Green
                }
            }
            else {
                Write-Host "There is no scheduled scan. Nothing to turn off."
            }
            Exit-Script 0
        }

        $at = ConvertTo-ScheduleTime -Text $Time
        if (-not $at) {
            Write-Host "ERROR: '$Time' is not a time. Use 24-hour HH:mm, for example 19:00." -ForegroundColor Red
            Exit-Script 1
        }
        $Time = $at.ToString('HH:mm')

        $appDir = Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'app'
        $report = Join-Path $appDir 'Orphaned-Appx-Packages.txt'
        $text   = Get-ScheduleText -Frequency $Frequency -Day $Day -Time $Time

        if (-not $PSCmdlet.ShouldProcess($TaskName, "Scan $text")) {
            Write-Host "Preview only: nothing was changed."
            Exit-Script 0
        }
        if (-not (Test-Path -LiteralPath $appDir)) { New-Item -ItemType Directory -Path $appDir -Force | Out-Null }

        # WinPkgScan.ps1 runs without a window. Without it, WinPkgScan.exe runs instead.
        $run = Get-WinPkgScanCommand -Folder $WpsAppFolder -Command 'scan' -Hidden -WindowsPowerShell `
            -Arguments @('-Csv', '-Html', '-NoPause', '-Notify', '-ReportPath', $report)
        $action = New-ScheduledTaskAction -Execute $run.FilePath -Argument $run.Arguments -WorkingDirectory $WpsAppFolder
        $trigger = if ($Frequency -eq 'Daily') {
            New-ScheduledTaskTrigger -Daily -At $at
        }
        else {
            New-ScheduledTaskTrigger -Weekly -DaysOfWeek $Day -At $at
        }
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
        $principal = New-ScheduledTaskPrincipal -UserId (Get-CurrentUserName) -LogonType Interactive -RunLevel Limited

        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
            -Description (Get-ScheduleDescription -Frequency $Frequency -Day $Day -Time $Time) -Force -ErrorAction Stop | Out-Null

        Write-Host "Scheduled scan: $text" -ForegroundColor Green
        Write-Host "Runs:           $($run.FilePath) $($run.Arguments)"
        Write-Host "Results:        $appDir"
        Write-Host "You get a notification when new leftover app folders are found."
        Exit-Script 0
    }
    catch {
        Write-Host ""
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        Exit-Script 1
    }
}

# ------------------------------------------------------------

# Command: install and uninstall

# ------------------------------------------------------------


function Invoke-InstallCommand {
    <#
    .SYNOPSIS
        Installs WinPkgScan for the current user, with Start menu and desktop
        shortcuts to the app. Also uninstalls it.

    .DESCRIPTION
        Copies the WinPkgScan files to %LOCALAPPDATA%\Programs\WinPkgScan, adds
        a "WinPkgScan" shortcut to the Start menu and the desktop, and adds
        WinPkgScan to Settings > Apps so it can be uninstalled there.
        No administrator rights are needed.

        Run it again from a newer download to update. Files from older versions
        are removed, and an old exclude list next to the scripts is moved to
        your own list in %LOCALAPPDATA%\WinPkgScan\exclude.txt.

        -Uninstall removes the files, the shortcuts, the Settings entry and the
        scheduled scan. It
        only removes the WinPkgScan files: anything else in the folder is left.
        Your scan history, settings and exclude list in
        %LOCALAPPDATA%\WinPkgScan are kept unless you add -RemoveData.

    .PARAMETER Uninstall
        Remove WinPkgScan instead of installing it.

    .PARAMETER InstallPath
        Where to install. Default: %LOCALAPPDATA%\Programs\WinPkgScan

    .PARAMETER NoDesktopShortcut
        Do not add a desktop shortcut. The Start menu shortcut is still added.

    .PARAMETER NoShortcuts
        Do not add any shortcuts.

    .PARAMETER NoUninstallEntry
        Do not add WinPkgScan to Settings > Apps.

    .PARAMETER Launch
        Start the app when the install has finished.

    .PARAMETER RemoveData
        With -Uninstall: also delete %LOCALAPPDATA%\WinPkgScan (scan history,
        settings, your exclude list and the app's scan results).

    .PARAMETER StartMenuPath
        Folder for the Start menu shortcut. Default: your Start menu Programs
        folder.

    .PARAMETER DesktopPath
        Folder for the desktop shortcut. Default: your desktop.

    .PARAMETER UninstallKey
        Registry key for the Settings > Apps entry.

    .PARAMETER NoPause
        Never pause at the end. The script only pauses when it opened its own
        window (double-clicked, or Settings > Apps), not when run from an open
        PowerShell prompt.

    .EXAMPLE
        WinPkgScan install
        Installs WinPkgScan with Start menu and desktop shortcuts.

    .EXAMPLE
        WinPkgScan uninstall
        Removes WinPkgScan, and keeps your history and settings.

    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [switch]$Uninstall,

        [string]$InstallPath,

        [switch]$NoDesktopShortcut,

        [switch]$NoShortcuts,

        [switch]$NoUninstallEntry,

        [switch]$Launch,

        [switch]$RemoveData,

        [string]$StartMenuPath,

        [string]$DesktopPath,

        [string]$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\WinPkgScan',

        [switch]$NoPause
    )
    $ErrorActionPreference = 'Stop'

    # Files that make up WinPkgScan. WinPkgScan.exe or WinPkgScan.ps1 is needed.
    $AppFiles = @('WinPkgScan.exe', 'WinPkgScan.ps1', 'WinPkgScan.ico', 'README.md', 'LICENSE')
    # Files from version 1, removed when updating or uninstalling.
    $OldFiles = @(
        'Find-OrphanedAppxFolders.ps1', 'Remove-OrphanedAppxFolders.ps1', 'Restore-OrphanedAppxFolders.ps1',
        'WinPkgScan-App.ps1', 'Register-WinPkgScanSchedule.ps1', 'Install.ps1', 'Install.bat',
        'WinPkgScan.bat', 'WinPkgScan-App.bat', 'Run-Scan.bat', 'Run-Scan-Unattended.bat', 'Run-Delete.bat'
    )
    $OldExcludeName = 'WinPkgScan.exclude.txt'
    $ScheduleTaskName = 'WinPkgScan scheduled scan'
    $MarkerName   = 'WinPkgScan.install'
    $ShortcutName = 'WinPkgScan.lnk'

    $script:WpsPauseAtEnd = Test-PauseAtEnd -NoPause $NoPause.IsPresent

    function Get-DefaultInstallPath {
        return Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'WinPkgScan'
    }

    function Get-FullPath {
        param([string]$Path)
        return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    }

    function Test-SamePath {
        param([string]$A, [string]$B)
        return [string]::Equals((Get-FullPath $A), (Get-FullPath $B), [StringComparison]::OrdinalIgnoreCase)
    }

    function Get-ShortcutPath {
        # Where the shortcuts go: Start menu always, desktop unless turned off.
        param([string]$StartMenu, [string]$Desktop, [bool]$NoDesktop, [bool]$NoLinks)
        $folders = @()
        if ($NoLinks) { return $folders }
        if (-not $StartMenu) { $StartMenu = [Environment]::GetFolderPath('Programs') }
        if ($StartMenu) { $folders += Join-Path $StartMenu $ShortcutName }
        if (-not $NoDesktop) {
            if (-not $Desktop) { $Desktop = [Environment]::GetFolderPath('Desktop') }
            if ($Desktop) { $folders += Join-Path $Desktop $ShortcutName }
        }
        return $folders
    }

    function Add-AppShortcut {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Path, [string]$Folder)
        if (-not $PSCmdlet.ShouldProcess($Path, 'Add shortcut')) { return }
        $dir = Split-Path -Path $Path -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $shell = New-Object -ComObject WScript.Shell
        $run  = Get-WinPkgScanCommand -Folder $Folder -Command 'app' -Prefer Exe -Hidden -Sta -WindowsPowerShell
        $link = $shell.CreateShortcut($Path)
        $link.TargetPath       = $run.FilePath
        $link.Arguments        = $run.Arguments
        $link.WorkingDirectory = $Folder
        $link.Description      = 'Find and safely remove leftover app folders'
        $link.WindowStyle      = 7
        $icon = Join-Path $Folder 'WinPkgScan.ico'
        if ($run.IsExe) { $link.IconLocation = "$($run.FilePath),0" }
        elseif (Test-Path -LiteralPath $icon) { $link.IconLocation = "$icon,0" }
        $link.Save()
    }

    function Test-OurShortcut {
        # True if the shortcut starts the app in this install folder.
        param([string]$Path, [string]$Folder)
        try {
            $shell = New-Object -ComObject WScript.Shell
            $link = $shell.CreateShortcut($Path)
            return ("$($link.TargetPath) $($link.Arguments)".IndexOf($Folder, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        }
        catch {
            return $false
        }
    }

    function Get-FolderSizeKB {
        param([string]$Folder)
        $bytes = 0
        foreach ($f in @(Get-ChildItem -LiteralPath $Folder -File -ErrorAction SilentlyContinue)) { $bytes += $f.Length }
        return [int][math]::Ceiling($bytes / 1KB)
    }

    function Register-UninstallEntry {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Folder)
        if (-not $PSCmdlet.ShouldProcess('Settings > Apps', 'Add WinPkgScan')) { return }
        if (-not (Test-Path -LiteralPath $UninstallKey)) { New-Item -Path $UninstallKey -Force | Out-Null }
        $run = Get-WinPkgScanCommand -Folder $Folder -Command 'uninstall' -Prefer Exe -WindowsPowerShell
        $uninstall = '"' + $run.FilePath + '" ' + $run.Arguments
        $values = [ordered]@{
            DisplayName     = 'WinPkgScan'
            DisplayVersion  = $ScriptVersion
            Publisher       = 'Louis Yvan Alcayde'
            InstallLocation = $Folder
            UninstallString = $uninstall
            URLInfoAbout    = 'https://github.com/leaurix/WinPkgScan'
            HelpLink        = 'https://github.com/leaurix/WinPkgScan#readme'
        }
        foreach ($key in $values.Keys) {
            New-ItemProperty -Path $UninstallKey -Name $key -Value $values[$key] -PropertyType String -Force | Out-Null
        }
        $icon = if ($run.IsExe) { $run.FilePath } else { Join-Path $Folder 'WinPkgScan.ico' }
        if (Test-Path -LiteralPath $icon) {
            New-ItemProperty -Path $UninstallKey -Name 'DisplayIcon' -Value $icon -PropertyType String -Force | Out-Null
        }
        foreach ($flag in 'NoModify', 'NoRepair') {
            New-ItemProperty -Path $UninstallKey -Name $flag -Value 1 -PropertyType DWord -Force | Out-Null
        }
        New-ItemProperty -Path $UninstallKey -Name 'EstimatedSize' -Value (Get-FolderSizeKB $Folder) -PropertyType DWord -Force | Out-Null
    }

    function Install-WinPkgScanFile {
        param([string]$Source, [string]$Target)
        if (-not (Test-Path -LiteralPath $Target)) { New-Item -ItemType Directory -Path $Target -Force | Out-Null }
        $copied = 0
        foreach ($name in $AppFiles) {
            # Only the program itself must be next to this script: the other
            # files can also come from the repository folders.
            $from = if ($name -like 'WinPkgScan.*' -and $name -ne 'WinPkgScan.ico') { Join-Path $Source $name }
                    else { Find-WinPkgScanFile -Name $name -Folder $Source }
            $to   = Join-Path $Target $name
            if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { continue }
            Copy-Item -LiteralPath $from -Destination $to -Force
            $copied++
        }
        foreach ($name in $OldFiles) {
            $old = Join-Path $Target $name
            if (Test-Path -LiteralPath $old -PathType Leaf) { Remove-Item -LiteralPath $old -Force }
        }
        Move-OldExcludeList -Target $Target
        Write-InstallMarker -Target $Target
        return $copied
    }

    function Get-UserExcludePath {
        if (-not $env:LOCALAPPDATA) { return $null }
        return Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'exclude.txt'
    }

    function Move-OldExcludeList {
        # Older versions kept the exclude list next to the scripts. Its patterns
        # move to your own list in %LOCALAPPDATA%\WinPkgScan, which the app and
        # the scripts all use.
        param([string]$Target)
        $old = Join-Path $Target $OldExcludeName
        $mine = Get-UserExcludePath
        if (-not (Test-Path -LiteralPath $old -PathType Leaf) -or -not $mine) { return }
        $patterns = @(Get-Content -LiteralPath $old | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
        $existing = @()
        if (Test-Path -LiteralPath $mine) {
            $existing = @(Get-Content -LiteralPath $mine | ForEach-Object { $_.Trim() })
        }
        $new = @($patterns | Where-Object { $existing -notcontains $_ })
        if ($new.Count -gt 0) {
            $dir = Split-Path -Path $mine -Parent
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            if (-not (Test-Path -LiteralPath $mine)) {
                Set-Content -LiteralPath $mine -Encoding UTF8 -Value '# Your WinPkgScan exclude list. One folder name or pattern per line.'
            }
            Add-Content -LiteralPath $mine -Encoding UTF8 -Value $new
            Write-Host "  Moved $($new.Count) exclude pattern$(if ($new.Count -ne 1) { 's' }) to your list: $mine"
        }
        Remove-Item -LiteralPath $old -Force
    }

    function Unregister-OurSchedule {
        # Removes the scheduled scan if it runs the scanner in this folder.
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Folder)
        if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) { return }
        $task = Get-ScheduledTask -TaskName $ScheduleTaskName -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $task) { return }
        $arguments = (@($task.Actions) | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' '
        if ($arguments.IndexOf($Folder, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return }
        if ($PSCmdlet.ShouldProcess($ScheduleTaskName, 'Remove the scheduled scan')) {
            Unregister-ScheduledTask -TaskName $ScheduleTaskName -Confirm:$false -ErrorAction Stop
            Write-Host "  Removed the scheduled scan"
        }
    }

    function Update-OurSchedule {
        # A scheduled scan from version 1 runs Find-OrphanedAppxFolders.ps1,
        # which updating removes. Add it again with the same day and time.
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Folder)
        if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) { return }
        $task = Get-ScheduledTask -TaskName $ScheduleTaskName -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $task) { return }
        $arguments = (@($task.Actions) | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' '
        if ($arguments.IndexOf($Folder, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return }
        if ($arguments -notmatch 'Find-OrphanedAppxFolders\.ps1') { return }
        $m = [regex]::Match("$($task.Description)", '(Daily|Weekly) (\w+) (\d{1,2}:\d{2})')
        if (-not $m.Success) { return }
        if (-not $PSCmdlet.ShouldProcess($ScheduleTaskName, 'Update the scheduled scan')) { return }
        $run = Get-WinPkgScanCommand -Folder $Folder -Command 'schedule' -Hidden -WindowsPowerShell -Arguments @(
            '-Frequency', $m.Groups[1].Value, '-Day', $m.Groups[2].Value, '-Time', $m.Groups[3].Value, '-NoPause')
        $proc = Start-Process -FilePath $run.FilePath -ArgumentList $run.Arguments -WindowStyle Hidden -Wait -PassThru
        if ($proc.ExitCode -eq 0) { Write-Host "  Updated the scheduled scan" }
        else { Write-Host "  WARNING: could not update the scheduled scan. Turn it on again in the app's Settings." -ForegroundColor Yellow }
    }

    function Write-InstallMarker {
        # Uninstall only removes files from a folder with this marker.
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([string]$Target)
        $marker = Join-Path $Target $MarkerName
        if ($PSCmdlet.ShouldProcess($marker, 'Write install marker')) {
            Set-Content -LiteralPath $marker -Encoding ASCII -Value @(
                'WinPkgScan install folder. WinPkgScan uninstall only removes files from folders with this file.'
                "Version: $ScriptVersion"
                "Installed: $((Get-Date).ToString('yyyy-MM-dd HH:mm'))"
            )
        }
    }

    function Uninstall-WinPkgScanFile {
        # Removes the WinPkgScan files, then the folder if nothing else is left.
        param([string]$Target)
        $removed = 0
        Move-OldExcludeList -Target $Target
        foreach ($name in @($AppFiles) + @($OldFiles) + @($MarkerName)) {
            $path = Join-Path $Target $name
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                Remove-Item -LiteralPath $path -Force
                $removed++
            }
        }
        if (@(Get-ChildItem -LiteralPath $Target -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $Target -Force
        }
        return $removed
    }

    # ------------------------------------------------------------
    # Main
    # ------------------------------------------------------------

    if (-not $InstallPath) { $InstallPath = Get-DefaultInstallPath }
    $InstallPath = Get-FullPath $InstallPath
    $Source = $WpsAppFolder
    $Marker = Join-Path $InstallPath $MarkerName
    $Shortcuts = @(Get-ShortcutPath -StartMenu $StartMenuPath -Desktop $DesktopPath -NoDesktop $NoDesktopShortcut.IsPresent -NoLinks $NoShortcuts.IsPresent)

    Write-Host ""
    Write-Host "WinPkgScan $ScriptVersion $(if ($Uninstall) { 'uninstall' } else { 'install' })" -ForegroundColor Cyan
    Write-Host "Folder: $InstallPath"
    Write-Host ""

    try {
        if ($Uninstall) {
            # Never delete from a folder this script did not install into.
            if ((Test-Path -LiteralPath $InstallPath) -and -not (Test-Path -LiteralPath $Marker)) {
                Write-Host "ERROR: $InstallPath is not a WinPkgScan install folder (no $MarkerName file). Nothing was removed." -ForegroundColor Red
                Exit-Script 1
            }
            # The folder cannot be removed while it is the current folder.
            if ((Get-Location).ProviderPath -and (Get-FullPath (Get-Location).ProviderPath).StartsWith($InstallPath, [StringComparison]::OrdinalIgnoreCase)) {
                Set-Location -LiteralPath ([System.IO.Path]::GetTempPath())
            }

            foreach ($link in $Shortcuts) {
                if ((Test-Path -LiteralPath $link) -and (Test-OurShortcut -Path $link -Folder $InstallPath)) {
                    Remove-Item -LiteralPath $link -Force
                    Write-Host "  Removed shortcut: $link"
                }
            }
            if (-not $NoUninstallEntry -and (Test-Path -LiteralPath $UninstallKey)) {
                Remove-Item -LiteralPath $UninstallKey -Recurse -Force
                Write-Host "  Removed WinPkgScan from Settings > Apps"
            }
            Unregister-OurSchedule -Folder $InstallPath
            if (Test-Path -LiteralPath $InstallPath) {
                $count = Uninstall-WinPkgScanFile -Target $InstallPath
                Write-Host "  Removed $count file$(if ($count -ne 1) { 's' })"
                if (-not $WhatIfPreference -and (Test-Path -LiteralPath $InstallPath)) {
                    Write-Host "  Kept the folder $InstallPath`: it has other files in it." -ForegroundColor Yellow
                }
            }
            else {
                Write-Host "  WinPkgScan files were not found in $InstallPath."
            }

            $data = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'WinPkgScan' } else { $null }
            if ($RemoveData) {
                if ($data -and (Test-Path -LiteralPath $data)) {
                    Remove-Item -LiteralPath $data -Recurse -Force
                    Write-Host "  Removed your history and settings: $data"
                }
            }
            elseif ($data -and (Test-Path -LiteralPath $data)) {
                Write-Host "  Kept your history and settings: $data"
            }

            Write-Host ""
            if ($WhatIfPreference) { Write-Host "Preview only: nothing was changed." -ForegroundColor Green }
            else { Write-Host "WinPkgScan was uninstalled." -ForegroundColor Green }
            Exit-Script 0
        }

        # ---- Install ----
        $hasApp = @('WinPkgScan.exe', 'WinPkgScan.ps1' | Where-Object { Test-Path -LiteralPath (Join-Path $Source $_) -PathType Leaf })
        if ($hasApp.Count -eq 0) {
            Write-Host "ERROR: WinPkgScan.exe or WinPkgScan.ps1 was not found in $Source. Run it from the extracted WinPkgScan folder." -ForegroundColor Red
            Exit-Script 1
        }
        $samePlace = Test-SamePath $Source $InstallPath
        if (-not $samePlace -and (Test-Path -LiteralPath $InstallPath) -and -not (Test-Path -LiteralPath $Marker) -and
            @(Get-ChildItem -LiteralPath $InstallPath -Force -ErrorAction SilentlyContinue).Count -gt 0) {
            Write-Host "ERROR: $InstallPath already has other files in it. Choose an empty folder with -InstallPath." -ForegroundColor Red
            Exit-Script 1
        }

        if ($samePlace) {
            Write-InstallMarker -Target $InstallPath
            Write-Host "  Already in the install folder: files not copied."
        }
        else {
            $copied = Install-WinPkgScanFile -Source $Source -Target $InstallPath
            Write-Host "  Copied $copied file$(if ($copied -ne 1) { 's' })"
        }
        Update-OurSchedule -Folder $InstallPath

        foreach ($link in $Shortcuts) {
            Add-AppShortcut -Path $link -Folder $InstallPath
            Write-Host "  Shortcut: $link"
        }
        if (-not $NoUninstallEntry) {
            Register-UninstallEntry -Folder $InstallPath
            Write-Host "  Added to Settings > Apps, where you can uninstall it"
        }

        Write-Host ""
        if ($WhatIfPreference) {
            Write-Host "Preview only: nothing was changed." -ForegroundColor Green
            Exit-Script 0
        }
        Write-Host "WinPkgScan $ScriptVersion is installed." -ForegroundColor Green
        if (-not $NoShortcuts) { Write-Host "Start it from the Start menu: WinPkgScan." }
        Write-Host "To uninstall: Settings > Apps, or run WinPkgScan uninstall."

        if ($Launch) {
            $run = Get-WinPkgScanCommand -Folder $InstallPath -Command 'app' -Prefer Exe -Hidden -Sta -WindowsPowerShell
            Start-Process -FilePath $run.FilePath -ArgumentList $run.Arguments -WorkingDirectory $InstallPath -WindowStyle Hidden
        }
        Exit-Script 0
    }
    catch {
        Write-Host ""
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        Exit-Script 1
    }
}

# ------------------------------------------------------------

# The app: logic (also used by the tests)

# ------------------------------------------------------------

# ------------------------------------------------------------
# Row shown in the results list. A small class, so tick boxes update the
# marked total as soon as they are clicked.
# ------------------------------------------------------------

function Initialize-AppType {
    # The list row type of the app. Compiled once, when the app needs it.
    if ('WinPkgScanApp.Row' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System.ComponentModel;

namespace WinPkgScanApp
{
    public class Row : INotifyPropertyChanged
    {
        private bool _marked;
        public event PropertyChangedEventHandler PropertyChanged;

        public bool Marked
        {
            get { return _marked; }
            set
            {
                if (_marked == value) { return; }
                _marked = value;
                PropertyChangedEventHandler handler = PropertyChanged;
                if (handler != null) { handler(this, new PropertyChangedEventArgs("Marked")); }
            }
        }

        public bool CanMark { get; set; }
        public string FolderName { get; set; }
        public double SizeMB { get; set; }
        public string LastModified { get; set; }
        public string Category { get; set; }
        public string Notes { get; set; }
        public bool IsNew { get; set; }
        public string NewText { get { return IsNew ? "New" : ""; } }
        public string FullPath { get; set; }
        public string Status { get; set; }
        public string DisplayName { get; set; }
        public string Publisher { get; set; }
        public string Advice { get; set; }
        public string AdviceReason { get; set; }
        public string PublisherGroup { get { return string.IsNullOrEmpty(Publisher) ? "No publisher" : Publisher; } }
    }
}
'@
}
function Read-History {
    # Scan history: past scans (with folder names), removals and restores.
    param([string]$Path)
    $history = [PSCustomObject]@{ Scans = @(); Removals = @(); Restores = @() }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $history }
    try {
        $text = [System.IO.File]::ReadAllText($Path)
        if ($text.Trim()) {
            $data = $text | ConvertFrom-Json -ErrorAction Stop
            if ($data.Scans)    { $history.Scans    = @($data.Scans) }
            if ($data.Removals) { $history.Removals = @($data.Removals) }
            if ($data.Restores) { $history.Restores = @($data.Restores) }
        }
    }
    catch {
        Write-Host "WARNING: The scan history could not be read, so it starts again: $($_.Exception.Message)" -ForegroundColor Yellow
        try {
            Copy-Item -LiteralPath $Path -Destination "$Path.bad" -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
        }
        catch {
            Write-Verbose "Could not keep a copy of the unreadable history: $($_.Exception.Message)"
        }
    }
    return $history
}

function Get-FreedMB {
    # Space freed with WinPkgScan: removals minus restores.
    param($History)
    $freed = 0.0
    foreach ($r in @($History.Removals)) { if ($r) { $freed += [double]$r.FreedMB } }
    foreach ($r in @($History.Restores)) { if ($r) { $freed -= [double]$r.SizeMB } }
    if ($freed -lt 0) { $freed = 0 }
    return [math]::Round($freed, 2)
}

# ------------------------------------------------------------
# Logic (no window). Tested by tests/App.Tests.ps1.
# ------------------------------------------------------------

function Get-AppPath {
    # Where the app keeps its files.
    param([string]$ScriptFolder = $WpsAppFolder)
    $data = Join-Path $env:LOCALAPPDATA 'WinPkgScan'
    $app  = Join-Path $data 'app'
    [PSCustomObject]@{
        DataDir    = $data
        AppDir     = $app
        Report     = Join-Path $app 'Orphaned-Appx-Packages.txt'
        Csv        = Join-Path $app 'Orphaned-Appx-Packages.csv'
        Html       = Join-Path $app 'Orphaned-Appx-Packages.html'
        Marked     = Join-Path $app 'WinPkgScan-marked-app.csv'
        PreviewLog = Join-Path $app 'preview-log.csv'
        Output     = Join-Path $app 'last-output.txt'
        History    = Join-Path $data 'history.json'
        Settings   = Join-Path $data 'settings.json'
        Exclude    = Join-Path $data 'exclude.txt'
        Icon       = Find-WinPkgScanFile -Name 'WinPkgScan.ico' -Folder $ScriptFolder
        Update     = Join-Path $data 'update.json'
    }
}

function ConvertTo-AppRow {
    param($Item)
    Initialize-AppType
    $size = 0.0
    [void][double]::TryParse("$($Item.SizeMB)", [System.Globalization.NumberStyles]::Float,
        [System.Globalization.CultureInfo]::InvariantCulture, [ref]$size)
    $row = New-Object WinPkgScanApp.Row
    $row.FolderName   = "$($Item.FolderName)"
    $row.SizeMB       = $size
    $row.LastModified = "$($Item.LastModified)"
    $row.Category     = "$($Item.Category)"
    $row.Notes        = "$($Item.Notes)"
    $row.IsNew        = ("$($Item.New)" -eq 'Yes')
    $row.FullPath     = "$($Item.FullPath)"
    $row.Status       = "$($Item.Status)"
    $row.DisplayName  = if ("$($Item.DisplayName)") { "$($Item.DisplayName)" } else { "$($Item.FolderName)" }
    $row.Publisher    = "$($Item.Publisher)"
    $row.Advice       = "$($Item.Advice)"
    $row.AdviceReason = Get-AdviceReason -Advice $row.Advice -Category $row.Category -LastModified $row.LastModified -Notes $row.Notes
    # Only orphaned package folders can be marked. Windows components and
    # other folders are shown for information.
    $row.CanMark      = ($row.Category -eq 'Orphaned package')
    return $row
}

function Read-ScanResult {
    # Reads the scanner CSV into rows for the list.
    param([string]$CsvPath)
    $rows = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) { return }
    foreach ($item in @(Import-Csv -LiteralPath $CsvPath)) {
        if ($item.FolderName) { $rows.Add((ConvertTo-AppRow $item)) }
    }
    return $rows.ToArray()
}

function Get-MarkedTotal {
    param([object[]]$Rows)
    $marked = @($Rows | Where-Object { $_.Marked -and $_.CanMark })
    $mb = 0.0
    foreach ($r in $marked) { $mb += $r.SizeMB }
    [PSCustomObject]@{ Count = $marked.Count; SizeMB = [math]::Round($mb, 2) }
}

function Get-AdviceReason {
    # Why the scanner gave this advice, for the tooltip.
    param([string]$Advice, [string]$Category, [string]$LastModified, [string]$Notes)
    switch ($Advice) {
        'Keep'        { return 'Part of Windows. The remover will not delete it.' }
        'Likely safe' { return "The app is not installed, and nothing in the folder changed since $LastModified." }
        'Check first' {
            if ($Category -ne 'Orphaned package') { return 'Not named like an app package. Often used by Windows.' }
            if ($Notes -match 'Provisioned') { return 'Windows may reinstall this app.' }
            return "Changed recently ($LastModified). Make sure the app is really gone."
        }
    }
    return ''
}

function Test-RowVisible {
    # View: 0 = orphaned folders, 1 = new since last scan, 2 = all folders,
    # 3 = likely safe to remove.
    param($Row, [int]$View, [string]$Filter)
    if ($View -eq 0 -and $Row.Category -ne 'Orphaned package') { return $false }
    if ($View -eq 1 -and -not $Row.IsNew) { return $false }
    if ($View -eq 3 -and -not ($Row.CanMark -and $Row.Advice -eq 'Likely safe')) { return $false }
    if (-not [string]::IsNullOrWhiteSpace($Filter)) {
        $q = $Filter.Trim()
        $hit = $false
        foreach ($text in $Row.FolderName, $Row.DisplayName, $Row.Publisher, $Row.Notes) {
            if ($text -and $text.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hit = $true; break }
        }
        if (-not $hit) { return $false }
    }
    return $true
}

function Export-MarkedCsv {
    # Writes the marked rows in the remover's CSV format (UTF-8 with BOM).
    param([object[]]$Rows, [string]$Path)
    $marked = @($Rows | Where-Object { $_.Marked -and $_.CanMark } | ForEach-Object {
        [PSCustomObject]@{
            Delete       = 'Yes'
            Category     = $_.Category
            FolderName   = $_.FolderName
            SizeMB       = $_.SizeMB.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
            LastModified = $_.LastModified
            FullPath     = $_.FullPath
            Status       = $_.Status
            Notes        = $_.Notes
        }
    })
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $lines = @($marked | ConvertTo-Csv -NoTypeInformation)
    [System.IO.File]::WriteAllText($Path, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    return $marked.Count
}

function Get-LogSummary {
    # Reads a delete log and counts what happened to each folder.
    param([string]$Path)
    $rows = @(if (Test-Path -LiteralPath $Path -PathType Leaf) { Import-Csv -LiteralPath $Path })
    $count = { param($a) @($rows | Where-Object Action -eq $a).Count }
    $mb = 0.0
    foreach ($r in @($rows | Where-Object { $_.Action -in 'Recycled', 'Deleted', 'WhatIf' })) {
        $v = 0.0
        [void][double]::TryParse("$($r.SizeMB)", [System.Globalization.NumberStyles]::Float,
            [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)
        $mb += $v
    }
    [PSCustomObject]@{
        Rows     = $rows
        Recycled = & $count 'Recycled'
        Deleted  = & $count 'Deleted'
        WhatIf   = & $count 'WhatIf'
        Skipped  = & $count 'Skipped'
        Failed   = & $count 'Failed'
        SizeMB   = [math]::Round($mb, 2)
    }
}

function Format-LogSummary {
    # The text shown after Preview or Move to Recycle Bin.
    param($Summary, [switch]$Preview)
    $lines = New-Object System.Collections.Generic.List[string]
    if ($Preview) {
        $lines.Add("Would move to the Recycle Bin: $($Summary.WhatIf) ($($Summary.SizeMB) MB)")
    }
    else {
        $lines.Add("Moved to the Recycle Bin: $($Summary.Recycled + $Summary.Deleted) ($($Summary.SizeMB) MB)")
    }
    $lines.Add("Skipped: $($Summary.Skipped)")
    if ($Summary.Failed -gt 0) { $lines.Add("Failed: $($Summary.Failed)") }
    $problems = @($Summary.Rows | Where-Object { $_.Action -in 'Skipped', 'Failed' } | Select-Object -First 12)
    if ($problems.Count -gt 0) {
        $lines.Add('')
        foreach ($p in $problems) { $lines.Add("$($p.Action): $($p.FolderName)  -  $($p.Reason)") }
        $more = @($Summary.Rows | Where-Object { $_.Action -in 'Skipped', 'Failed' }).Count - $problems.Count
        if ($more -gt 0) { $lines.Add("...and $more more. See the log for all of them.") }
    }
    if (-not $Preview -and ($Summary.Recycled -gt 0)) {
        $lines.Add('')
        $lines.Add('You can put them back with Restore last delete.')
    }
    return ($lines -join "`n")
}

function Get-NewestDeleteLog {
    param([string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    return Get-ChildItem -LiteralPath $Folder -Filter 'WinPkgScan-DeleteLog-*.csv' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

function ConvertTo-ArgumentText {
    # Joins arguments for a command line, quoting any with spaces.
    param([string[]]$Arguments)
    $parts = foreach ($a in $Arguments) {
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    return ($parts -join ' ')
}


# ------------------------------------------------------------
# Settings, theme, progress and history logic (no window).
# ------------------------------------------------------------

function Get-DefaultAppSetting {
    [PSCustomObject]@{
        MinAgeDays = 30; AdminChecks = 'Auto'; Theme = 'System'
        ScheduleFrequency = 'Off'; ScheduleDay = 'Sunday'; ScheduleTime = '19:00'; CheckForUpdates = $true
    }
}

function Read-AppSetting {
    # Reads settings.json. Missing or invalid values fall back to the defaults.
    param([string]$Path)
    $setting = Get-DefaultAppSetting
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $setting }
    try {
        $data = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop
        $days = 0
        if ($null -ne $data.MinAgeDays -and [int]::TryParse("$($data.MinAgeDays)", [ref]$days) -and $days -ge 0 -and $days -le 36500) {
            $setting.MinAgeDays = $days
        }
        $admin = @('Auto', 'On', 'Off') | Where-Object { $_ -eq "$($data.AdminChecks)" } | Select-Object -First 1
        if ($admin) { $setting.AdminChecks = $admin }
        $theme = @('System', 'Light', 'Dark') | Where-Object { $_ -eq "$($data.Theme)" } | Select-Object -First 1
        if ($theme) { $setting.Theme = $theme }
        $frequency = @('Off', 'Daily', 'Weekly') | Where-Object { $_ -eq "$($data.ScheduleFrequency)" } | Select-Object -First 1
        if ($frequency) { $setting.ScheduleFrequency = $frequency }
        $day = Get-WeekDay | Where-Object { $_ -eq "$($data.ScheduleDay)" } | Select-Object -First 1
        if ($day) { $setting.ScheduleDay = $day }
        if (Test-ScheduleTime -Text "$($data.ScheduleTime)") { $setting.ScheduleTime = "$($data.ScheduleTime)".Trim() }
        if ($data.CheckForUpdates -is [bool]) { $setting.CheckForUpdates = $data.CheckForUpdates }
    }
    catch {
        Write-Verbose "Settings could not be read, using defaults: $($_.Exception.Message)"
    }
    return $setting
}

function Save-AppSetting {
    param($Setting, [string]$Path)
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = ConvertTo-Json -InputObject ([ordered]@{
        MinAgeDays  = [int]$Setting.MinAgeDays
        AdminChecks = "$($Setting.AdminChecks)"
        Theme       = "$($Setting.Theme)"
        ScheduleFrequency = "$($Setting.ScheduleFrequency)"
        ScheduleDay       = "$($Setting.ScheduleDay)"
        ScheduleTime      = "$($Setting.ScheduleTime)"
        CheckForUpdates   = [bool]$Setting.CheckForUpdates
    })
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($true)))
}

function Test-MinAgeDay {
    # True if the text is a whole number of days from 0 to 36500.
    param([string]$Text)
    $days = 0
    return ([int]::TryParse("$Text".Trim(), [ref]$days) -and $days -ge 0 -and $days -le 36500)
}

function Get-WeekDay {
    return @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')
}

function Test-ScheduleTime {
    # True for a 24-hour time like 7:05 or 19:00.
    param([string]$Text)
    return ("$Text".Trim() -match '^([01]?\d|2[0-3]):[0-5]\d$')
}

function Test-ScheduleChanged {
    param($Old, $New)
    if ("$($Old.ScheduleFrequency)" -ne "$($New.ScheduleFrequency)") { return $true }
    if ("$($New.ScheduleFrequency)" -eq 'Off') { return $false }
    return ("$($Old.ScheduleDay)" -ne "$($New.ScheduleDay)") -or ("$($Old.ScheduleTime)" -ne "$($New.ScheduleTime)")
}

function Get-ScheduleArgument {
    # Options for "WinPkgScan schedule".
    param($Setting)
    $arguments = @{ Frequency = "$($Setting.ScheduleFrequency)"; NoPause = $true }
    if ($arguments.Frequency -ne 'Off') {
        $arguments.Day  = "$($Setting.ScheduleDay)"
        $arguments.Time = "$($Setting.ScheduleTime)"
    }
    return $arguments
}

function Add-ExcludePattern {
    # Adds a folder name to your exclude list. False if it was already there.
    param([string]$Path, [string]$Pattern)
    $text = Read-ExcludeText -Path $Path
    $lines = @($text -split "\r?\n" | ForEach-Object { $_.Trim() })
    foreach ($line in $lines) {
        if ([string]::Equals($line, $Pattern, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    Save-ExcludeText -Path $Path -Text ($text.TrimEnd() + "`r`n" + $Pattern)
    return $true
}

function Find-DeleteLog {
    # The delete log for a removal in the history: its Log path, or for older
    # entries, the app's log written closest to that time (within 15 minutes).
    param([string]$Time, [string]$Log, [string]$Folder)
    if ($Log -and (Test-Path -LiteralPath $Log -PathType Leaf)) { return $Log }
    $when = [datetime]::MinValue
    if (-not [datetime]::TryParseExact("$Time", 'yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::None, [ref]$when)) { return $null }
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    $best = $null
    $bestGap = [double]::MaxValue
    foreach ($file in @(Get-ChildItem -LiteralPath $Folder -Filter 'WinPkgScan-DeleteLog-*.csv' -File -ErrorAction SilentlyContinue)) {
        $m = [regex]::Match($file.Name, '^WinPkgScan-DeleteLog-(\d{8}-\d{6})\.csv$')
        if (-not $m.Success) { continue }
        $stamp = [datetime]::ParseExact($m.Groups[1].Value, 'yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
        $gap = [math]::Abs(($stamp - $when).TotalMinutes)
        if ($gap -le 15 -and $gap -lt $bestGap) { $best = $file.FullName; $bestGap = $gap }
    }
    return $best
}

function ConvertTo-AppVersion {
    # "v1.9.0" -> [version] 1.9.0, or $null.
    param([string]$Text)
    $v = $null
    if ([version]::TryParse(("$Text".Trim() -replace '^[vV]', ''), [ref]$v)) { return $v }
    return $null
}

function Get-UpdateInfo {
    # Reads a GitHub "latest release" answer and compares it with this version.
    param($Release, [string]$Current)
    $latest = ConvertTo-AppVersion "$($Release.tag_name)"
    $mine   = ConvertTo-AppVersion $Current
    [PSCustomObject]@{
        Newer   = [bool]($latest -and $mine -and $latest -gt $mine)
        Version = if ($latest) { "$latest" } else { '' }
        Url     = "$($Release.html_url)"
    }
}

function Test-UpdateCheckDue {
    # Check at most once a day.
    param([string]$LastCheck, [datetime]$Now = (Get-Date))
    $last = [datetime]::MinValue
    if (-not [datetime]::TryParse("$LastCheck", [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$last)) { return $true }
    return (($Now - $last).TotalHours -ge 20) -or ($last -gt $Now)
}

function Read-UpdateState {
    param([string]$Path)
    $state = [PSCustomObject]@{ LastCheck = ''; Version = ''; Url = '' }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $state }
    try {
        $data = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop
        $state.LastCheck = "$($data.LastCheck)"; $state.Version = "$($data.Version)"; $state.Url = "$($data.Url)"
    }
    catch {
        Write-Verbose "Update state not read: $($_.Exception.Message)"
    }
    return $state
}

function Save-UpdateState {
    param([string]$Path, [string]$Version, [string]$Url)
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = ConvertTo-Json -InputObject ([ordered]@{ LastCheck = (Get-Date).ToString('o'); Version = $Version; Url = $Url })
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-RuleText {
    # The safety note under the marked total.
    param([int]$Days)
    $text = 'Marked folders are checked again before anything is removed, and go to the Recycle Bin.'
    if ($Days -gt 0) { $text += " Folders changed in the last $Days day$(if ($Days -ne 1) { 's' }) are skipped." }
    return $text
}

function Get-SystemUsesLightTheme {
    # Windows "app mode" setting: $true light, $false dark, $null unknown.
    try {
        $value = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' `
            -Name 'AppsUseLightTheme' -ErrorAction Stop
        return ([int]$value -ne 0)
    }
    catch {
        return $null
    }
}

function Resolve-ThemeName {
    # The theme to show: the setting, or Windows' app mode for "System".
    param([string]$Setting, $SystemUsesLight)
    if ($Setting -eq 'Light' -or $Setting -eq 'Dark') { return $Setting }
    if ($SystemUsesLight -eq $false) { return 'Dark' }
    return 'Light'
}

function Get-ThemePalette {
    param([string]$Name)
    if ($Name -eq 'Dark') {
        return [ordered]@{
            BgBrush = '#161618'; CardBrush = '#1F1F22'; TextBrush = '#ECECEE'; MutedBrush = '#9A9AA2'
            LineBrush = '#33333A'; AccentBrush = '#6EA0FF'; AccentTextBrush = '#0B1530'; HeadBrush = '#26262A'
            MarkBrush = '#1D2A42'; AltBrush = '#1C1C1F'; InputBrush = '#26262A'; HoverBrush = '#2C2C31'
            SafeBrush = '#7BC47F'; WarnBrush = '#F0A843'
        }
    }
    return [ordered]@{
        BgBrush = '#F7F7F5'; CardBrush = '#FFFFFF'; TextBrush = '#1D1D1F'; MutedBrush = '#6B6B70'
        LineBrush = '#E2E2E0'; AccentBrush = '#2F6FDE'; AccentTextBrush = '#FFFFFF'; HeadBrush = '#F0F0EE'
        MarkBrush = '#EAF1FD'; AltBrush = '#FAFAF8'; InputBrush = '#FFFFFF'; HoverBrush = '#F0F0EE'
        SafeBrush = '#2E7D32'; WarnBrush = '#B26A00'
    }
}

function Get-ProgressInfo {
    # Reads a "PROGRESS done/total name" line printed by the scanner.
    param([string]$Line)
    $m = [regex]::Match("$Line", '^PROGRESS (\d+)/(\d+)\s*(.*)$')
    if (-not $m.Success) { return $null }
    $done  = [int]$m.Groups[1].Value
    $total = [int]$m.Groups[2].Value
    [PSCustomObject]@{
        Done    = $done
        Total   = $total
        Name    = $m.Groups[3].Value.Trim()
        Percent = if ($total -gt 0) { [math]::Round(100.0 * [math]::Min($done, $total) / $total, 1) } else { 0 }
    }
}

function Get-OutputLastLine {
    # Last non-empty line of a file that another process may still be writing.
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    try {
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $take = [int][math]::Min($stream.Length, 8192)
            if ($take -le 0) { return '' }
            [void]$stream.Seek(-$take, [System.IO.SeekOrigin]::End)
            $buffer = New-Object byte[] $take
            $read = $stream.Read($buffer, 0, $take)
            $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
        }
        finally {
            $stream.Dispose()
        }
        $lines = @($text -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($lines.Count -eq 0) { return '' }
        return $lines[-1]
    }
    catch {
        return ''
    }
}

function Get-ScanArgument {
    param($Paths, $Setting)
    @('-Csv', '-Html', '-NoPause', '-ProgressLines', '-AdminChecks', "$($Setting.AdminChecks)", '-ReportPath', $Paths.Report)
}

function Get-RemoveArgument {
    param($Paths, $Setting, [string]$LogPath, [switch]$Preview)
    @('-CsvPath', $Paths.Marked, '-LogPath', $LogPath, '-NoPause',
      '-MinAgeDays', "$([int]$Setting.MinAgeDays)", '-AdminChecks', "$($Setting.AdminChecks)",
      $(if ($Preview) { '-WhatIf' } else { '-Force' }))
}

function Get-DefaultExcludeText {
    return (@(
        '# Your WinPkgScan exclude list'
        '#'
        '# Folders matching a line here are left out of scans and are never deleted.'
        '# One folder name or pattern per line. * matches anything, ? matches one character.'
        '# Lines starting with # are ignored. Example:'
        '# Contoso.*'
    ) -join "`r`n") + "`r`n"
}

function Read-ExcludeText {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return [System.IO.File]::ReadAllText($Path) }
    return Get-DefaultExcludeText
}

function Save-ExcludeText {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $normal = ("$Text" -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd("`n") -replace "`n", "`r`n"
    [System.IO.File]::WriteAllText($Path, $normal + "`r`n", (New-Object System.Text.UTF8Encoding($true)))
}

function Get-ExcludeCount {
    # Number of active patterns in an exclude list.
    param([string]$Text)
    return @("$Text" -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }).Count
}

function Get-HistoryActivity {
    # Scans, removals and restores from the history, newest first.
    param($History)
    $rows = New-Object System.Collections.Generic.List[object]
    $restoredLogs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @($History.Restores)) { if ($r -and $r.Log) { [void]$restoredLogs.Add("$($r.Log)") } }
    foreach ($s in @($History.Scans)) {
        if (-not $s) { continue }
        $rows.Add([PSCustomObject]@{ Time = "$($s.Time)"; Event = 'Scan'; Folders = [int]$s.Orphans
            SizeMB = [math]::Round([double]$s.OrphanMB, 2); Detail = "$([int]$s.Orphans) orphaned folders found"
            Log = ''; CanRestore = $false })
    }
    foreach ($r in @($History.Removals)) {
        if (-not $r) { continue }
        $recycled  = $r.Mode -ne 'Deleted'
        $eventName = if ($recycled) { 'Moved to Recycle Bin' } else { 'Deleted permanently' }
        $detail    = "$([int]$r.Folders) folders removed"
        if ($r.Log -and $restoredLogs.Contains("$($r.Log)")) { $detail += ', restored since' }
        elseif ($recycled) { $detail += '. Select it and click Restore to put them back' }
        $rows.Add([PSCustomObject]@{ Time = "$($r.Time)"; Event = $eventName; Folders = [int]$r.Folders
            SizeMB = [math]::Round([double]$r.FreedMB, 2); Detail = $detail
            Log = "$($r.Log)"; CanRestore = $recycled })
    }
    foreach ($r in @($History.Restores)) {
        if (-not $r) { continue }
        $rows.Add([PSCustomObject]@{ Time = "$($r.Time)"; Event = 'Restored'; Folders = [int]$r.Folders
            SizeMB = [math]::Round([double]$r.SizeMB, 2); Detail = "$([int]$r.Folders) folders put back"
            Log = "$($r.Log)"; CanRestore = $false })
    }
    return @($rows | Sort-Object Time -Descending)
}

function Get-FreedSeries {
    # Running total of space freed after each removal or restore, oldest first.
    param($History)
    $events = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($History.Removals)) { if ($r) { $events.Add([PSCustomObject]@{ Time = "$($r.Time)"; Delta = [double]$r.FreedMB }) } }
    foreach ($r in @($History.Restores)) { if ($r) { $events.Add([PSCustomObject]@{ Time = "$($r.Time)"; Delta = -[double]$r.SizeMB }) } }
    $total = 0.0
    foreach ($e in @($events | Sort-Object Time)) {
        $total = [math]::Max(0.0, $total + $e.Delta)
        [PSCustomObject]@{ Time = $e.Time; TotalMB = [math]::Round($total, 2) }
    }
}

function Get-ChartPoint {
    # Scales a freed-space series into a Width x Height box (y grows downward).
    param([object[]]$Series, [double]$Width, [double]$Height)
    $count = @($Series).Count
    if ($count -eq 0) { return }
    $max = (@($Series) | Measure-Object -Property TotalMB -Maximum).Maximum
    if ($max -le 0) { $max = 1 }
    for ($i = 0; $i -lt $count; $i++) {
        $x = if ($count -eq 1) { $Width / 2 } else { $Width * $i / ($count - 1) }
        [PSCustomObject]@{
            X = [math]::Round($x, 2)
            Y = [math]::Round($Height - ($Height * $Series[$i].TotalMB / $max), 2)
        }
    }
}

function Format-Size {
    # 950 MB, 1.25 GB.
    param([double]$MB)
    if ($MB -ge 1024) { return ('{0:0.##} GB' -f ($MB / 1024)) }
    return ('{0:0.##} MB' -f $MB)
}


# ------------------------------------------------------------

# Command: app (the window)

# ------------------------------------------------------------


function Invoke-AppCommand {
    <#
    .SYNOPSIS
        Opens the WinPkgScan app.
    .PARAMETER SelfTest
        Build the windows without showing them, check every part, and exit with 0 (OK) or 1.
    #>
    [CmdletBinding()]
    param([switch]$SelfTest)
    # ------------------------------------------------------------
    # Windows (Windows only)
    # ------------------------------------------------------------

    # WPF needs a single-threaded apartment. Restart with -STA if needed.
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
        $run = Get-WinPkgScanCommand -Folder $WpsAppFolder -Command 'app' -Arguments $(if ($SelfTest) { @('-SelfTest') } else { @() }) -Sta
        $proc = Start-Process -FilePath $run.FilePath -ArgumentList $run.Arguments -WindowStyle Hidden -PassThru -Wait:$SelfTest
        if ($SelfTest) { exit $proc.ExitCode }
        exit 0
    }

    # Colours and styles shared by both windows. Colours are swapped at run time
    # for the light or dark theme.
    $SharedResources = @'
    <SolidColorBrush x:Key="BgBrush" Color="#F7F7F5"/>
    <SolidColorBrush x:Key="CardBrush" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="TextBrush" Color="#1D1D1F"/>
    <SolidColorBrush x:Key="MutedBrush" Color="#6B6B70"/>
    <SolidColorBrush x:Key="LineBrush" Color="#E2E2E0"/>
    <SolidColorBrush x:Key="AccentBrush" Color="#2F6FDE"/>
    <SolidColorBrush x:Key="AccentTextBrush" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="HeadBrush" Color="#F0F0EE"/>
    <SolidColorBrush x:Key="MarkBrush" Color="#EAF1FD"/>
    <SolidColorBrush x:Key="AltBrush" Color="#FAFAF8"/>
    <SolidColorBrush x:Key="InputBrush" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="HoverBrush" Color="#F0F0EE"/>
    <SolidColorBrush x:Key="SafeBrush" Color="#2E7D32"/>
    <SolidColorBrush x:Key="WarnBrush" Color="#B26A00"/>

    <Style TargetType="Button">
      <Setter Property="Padding" Value="14,6"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{DynamicResource AccentBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
      <Setter Property="Foreground" Value="{DynamicResource AccentTextBrush}"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="12,10"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
    </Style>
    <Style x:Key="CardValue" TargetType="TextBlock">
      <Setter Property="FontSize" Value="20"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="Text" Value="-"/>
    </Style>
    <Style x:Key="CardLabel" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{DynamicResource MutedBrush}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="Muted" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{DynamicResource MutedBrush}"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource InputBrush}"/>
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="CaretBrush" Value="{DynamicResource TextBrush}"/>
      <Setter Property="Padding" Value="4,3"/>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
      <Setter Property="RowBackground" Value="{DynamicResource CardBrush}"/>
      <Setter Property="AlternatingRowBackground" Value="{DynamicResource AltBrush}"/>
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="HorizontalGridLinesBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="RowHeight" Value="30"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="{DynamicResource HeadBrush}"/>
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource LineBrush}"/>
      <Setter Property="BorderThickness" Value="0,0,0,1"/>
      <Setter Property="Padding" Value="8,6"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="8,0"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="{DynamicResource MarkBrush}"/>
          <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton Focusable="False" ClickMode="Press"
                            IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border x:Name="Bd" Background="{DynamicResource InputBrush}" BorderBrush="{DynamicResource LineBrush}"
                            BorderThickness="1" CornerRadius="6">
                      <Path HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0" Data="M 0 0 L 4 4 L 8 0"
                            Stroke="{DynamicResource MutedBrush}" StrokeThickness="1.5"/>
                    </Border>
                    <ControlTemplate.Triggers>
                      <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                      </Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter IsHitTestVisible="False" Margin="10,0,28,0" VerticalAlignment="Center" HorizontalAlignment="Left"
                                Content="{TemplateBinding SelectionBoxItem}" ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"/>
              <Popup x:Name="PART_Popup" IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True"
                     Focusable="False" PopupAnimation="Fade">
                <Border Background="{DynamicResource CardBrush}" BorderBrush="{DynamicResource LineBrush}" BorderThickness="1"
                        CornerRadius="6" Margin="0,2,0,0" Padding="0,4"
                        MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
                  <ScrollViewer MaxHeight="{TemplateBinding MaxDropDownHeight}">
                    <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Contained"/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="Bd" Padding="10,5" Background="Transparent">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource MarkBrush}"/>
              </Trigger>
              <Trigger Property="IsHighlighted" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource HoverBrush}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="{DynamicResource MutedBrush}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="Bd" BorderThickness="0,0,0,2" BorderBrush="Transparent" Padding="2,4,2,6" Margin="0,0,20,0" Background="Transparent">
              <ContentPresenter ContentSource="Header" TextElement.FontSize="14" TextElement.FontWeight="SemiBold"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
'@

    $Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinPkgScan" Width="1100" Height="760" MinWidth="840" MinHeight="560"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13"
        Background="{DynamicResource BgBrush}" Foreground="{DynamicResource TextBrush}">
  <Window.Resources>
<!--SHARED-->
  </Window.Resources>

  <DockPanel Margin="18">

    <!-- Header -->
    <Grid DockPanel.Dock="Top" Margin="0,0,0,10">
      <StackPanel>
        <TextBlock Text="WinPkgScan" FontSize="22" FontWeight="SemiBold"/>
        <TextBlock Style="{StaticResource Muted}" Text="Find and safely remove leftover app folders"/>
      </StackPanel>
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
        <Button x:Name="UpdateButton" Content="Update available" Visibility="Collapsed" Foreground="{DynamicResource AccentBrush}"
                BorderBrush="{DynamicResource AccentBrush}" ToolTip="A newer version of WinPkgScan is out. Click to open its download page."/>
        <Button x:Name="SettingsButton" Content="Settings"/>
        <Button x:Name="ReportButton" Content="Open HTML report"/>
        <Button x:Name="AdminScanButton" Content="Scan as administrator"
                ToolTip="Extra checks: apps still registered to you in an unfinished state are kept out"/>
        <Button x:Name="ScanButton" Content="Scan" Style="{StaticResource Primary}"/>
      </StackPanel>
    </Grid>

    <!-- Status bar -->
    <Grid DockPanel.Dock="Bottom" Margin="0,10,0,0">
      <TextBlock x:Name="StatusText" Style="{StaticResource Muted}" VerticalAlignment="Center" TextWrapping="NoWrap"
                 TextTrimming="CharacterEllipsis" Margin="0,0,180,0" Text="Click Scan to find leftover app folders."/>
      <ProgressBar x:Name="BusyBar" IsIndeterminate="True" Width="160" Height="6" Minimum="0" Maximum="100"
                   HorizontalAlignment="Right" Visibility="Collapsed"
                   Foreground="{DynamicResource AccentBrush}" Background="{DynamicResource LineBrush}" BorderThickness="0"/>
    </Grid>

    <TabControl x:Name="Tabs" Background="Transparent" BorderThickness="0" Padding="0,12,0,0">

      <!-- Results -->
      <TabItem Header="Results">
        <DockPanel>
          <UniformGrid DockPanel.Dock="Top" Columns="5" Margin="0,0,-10,12">
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="OrphanValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Orphaned folders"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="SafeValue" Style="{StaticResource CardValue}" Foreground="{DynamicResource SafeBrush}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Likely safe to remove"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="NewValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="New since last scan"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="WindowsValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Windows components (keep)"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="FreedValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Freed with WinPkgScan"/></StackPanel>
            </Border>
          </UniformGrid>

          <!-- Action bar -->
          <Border DockPanel.Dock="Bottom" Style="{StaticResource Card}" Margin="0,12,0,0">
            <DockPanel>
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                <Button x:Name="RestoreButton" Content="Restore last delete"/>
                <Button x:Name="PreviewButton" Content="Preview" IsEnabled="False"/>
                <Button x:Name="DeleteButton" Content="Move to Recycle Bin" Style="{StaticResource Primary}" IsEnabled="False"/>
              </StackPanel>
              <StackPanel VerticalAlignment="Center">
                <TextBlock x:Name="MarkedText" Text="0 marked (0.00 MB)" FontWeight="SemiBold"/>
                <TextBlock x:Name="RuleText" Style="{StaticResource Muted}" FontSize="12"
                           Text="Marked folders are checked again before anything is removed, and go to the Recycle Bin."/>
              </StackPanel>
            </DockPanel>
          </Border>

          <!-- View and filter -->
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8" LastChildFill="True">
            <TextBlock Text="Show" VerticalAlignment="Center" Margin="0,0,8,0"/>
            <ComboBox x:Name="ViewBox" Width="200" SelectedIndex="0" VerticalContentAlignment="Center">
              <ComboBoxItem Content="Orphaned folders"/>
              <ComboBoxItem Content="New since last scan"/>
              <ComboBoxItem Content="All folders"/>
              <ComboBoxItem Content="Likely safe to remove"/>
            </ComboBox>
            <CheckBox x:Name="MarkAllBox" Content="Mark all shown" VerticalAlignment="Center" Margin="16,0,0,0"/>
            <CheckBox x:Name="GroupByBox" Content="Group by publisher" VerticalAlignment="Center" Margin="16,0,0,0"/>
            <TextBlock Text="Filter" VerticalAlignment="Center" Margin="16,0,8,0"/>
            <TextBox x:Name="FilterBox" VerticalContentAlignment="Center" ToolTip="Type part of a folder name or note"/>
          </DockPanel>

          <!-- Results list -->
          <Grid>
            <DataGrid x:Name="ResultsGrid" AutoGenerateColumns="False" CanUserAddRows="False" CanUserDeleteRows="False"
                      SelectionMode="Extended">
              <DataGrid.RowStyle>
                <Style TargetType="DataGridRow">
                  <Style.Triggers>
                    <DataTrigger Binding="{Binding CanMark}" Value="False">
                      <Setter Property="Foreground" Value="{DynamicResource MutedBrush}"/>
                    </DataTrigger>
                    <DataTrigger Binding="{Binding Marked}" Value="True">
                      <Setter Property="Background" Value="{DynamicResource MarkBrush}"/>
                    </DataTrigger>
                  </Style.Triggers>
                </Style>
              </DataGrid.RowStyle>
              <DataGrid.Columns>
                <DataGridTemplateColumn Width="40" CanUserSort="False">
                  <DataGridTemplateColumn.CellTemplate>
                    <DataTemplate>
                      <CheckBox IsChecked="{Binding Marked, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                IsEnabled="{Binding CanMark}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </DataTemplate>
                  </DataGridTemplateColumn.CellTemplate>
                </DataGridTemplateColumn>
                <DataGridTextColumn Header="App" Binding="{Binding DisplayName}" Width="1.4*" IsReadOnly="True"/>
                <DataGridTemplateColumn Header="Advice" Width="100" SortMemberPath="Advice">
                  <DataGridTemplateColumn.CellTemplate>
                    <DataTemplate>
                      <TextBlock Text="{Binding Advice}" ToolTip="{Binding AdviceReason}" FontWeight="SemiBold">
                        <TextBlock.Style>
                          <Style TargetType="TextBlock">
                            <Style.Triggers>
                              <DataTrigger Binding="{Binding Advice}" Value="Likely safe">
                                <Setter Property="Foreground" Value="{DynamicResource SafeBrush}"/>
                              </DataTrigger>
                              <DataTrigger Binding="{Binding Advice}" Value="Check first">
                                <Setter Property="Foreground" Value="{DynamicResource WarnBrush}"/>
                              </DataTrigger>
                            </Style.Triggers>
                          </Style>
                        </TextBlock.Style>
                      </TextBlock>
                    </DataTemplate>
                  </DataGridTemplateColumn.CellTemplate>
                </DataGridTemplateColumn>
                <DataGridTextColumn Header="Folder" Binding="{Binding FolderName}" Width="2*" IsReadOnly="True"/>
                <DataGridTextColumn Header="New" Binding="{Binding NewText}" Width="50" IsReadOnly="True" FontWeight="SemiBold"/>
                <DataGridTextColumn Header="Size (MB)" Binding="{Binding SizeMB, StringFormat=N2}" Width="90" IsReadOnly="True">
                  <DataGridTextColumn.ElementStyle>
                    <Style TargetType="TextBlock"><Setter Property="HorizontalAlignment" Value="Right"/></Style>
                  </DataGridTextColumn.ElementStyle>
                </DataGridTextColumn>
                <DataGridTextColumn Header="Last modified" Binding="{Binding LastModified}" Width="110" IsReadOnly="True"/>
                <DataGridTextColumn Header="Publisher" Binding="{Binding Publisher}" Width="130" IsReadOnly="True"/>
                <DataGridTextColumn Header="Notes" Binding="{Binding Notes}" Width="*" IsReadOnly="True"/>
              </DataGrid.Columns>
              <DataGrid.GroupStyle>
                <GroupStyle>
                  <GroupStyle.HeaderTemplate>
                    <DataTemplate>
                      <TextBlock Margin="8,10,0,4" FontWeight="SemiBold">
                        <Run Text="{Binding Name, Mode=OneWay}"/>
                        <Run Text="{Binding ItemCount, Mode=OneWay, StringFormat='({0})'}" Foreground="{DynamicResource MutedBrush}"/>
                      </TextBlock>
                    </DataTemplate>
                  </GroupStyle.HeaderTemplate>
                </GroupStyle>
              </DataGrid.GroupStyle>
            </DataGrid>
            <TextBlock x:Name="EmptyText" HorizontalAlignment="Center" VerticalAlignment="Center"
                       Style="{StaticResource Muted}" FontSize="14" TextAlignment="Center" MaxWidth="420"
                       Text="No scan yet. Click Scan to find leftover app folders."/>
          </Grid>
        </DockPanel>
      </TabItem>

      <!-- History -->
      <TabItem x:Name="HistoryTab" Header="History">
        <DockPanel>
          <UniformGrid DockPanel.Dock="Top" Columns="3" Margin="0,0,-10,12">
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="HistScansValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Scans"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="HistRemovedValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Folders removed"/></StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel><TextBlock x:Name="HistFreedValue" Style="{StaticResource CardValue}"/>
                <TextBlock Style="{StaticResource CardLabel}" Text="Freed with WinPkgScan"/></StackPanel>
            </Border>
          </UniformGrid>

          <Border DockPanel.Dock="Top" Style="{StaticResource Card}" Margin="0,0,0,12">
            <DockPanel>
              <TextBlock DockPanel.Dock="Top" Text="Space freed over time" FontWeight="SemiBold" Margin="0,0,0,8"/>
              <Grid DockPanel.Dock="Bottom" Margin="0,4,0,0">
                <TextBlock x:Name="ChartStartText" Style="{StaticResource Muted}" FontSize="11" HorizontalAlignment="Left"/>
                <TextBlock x:Name="ChartEndText" Style="{StaticResource Muted}" FontSize="11" HorizontalAlignment="Right"/>
              </Grid>
              <Grid Height="150">
                <Canvas x:Name="FreedChart" ClipToBounds="True"/>
                <TextBlock x:Name="ChartMaxText" Style="{StaticResource Muted}" FontSize="11"
                           HorizontalAlignment="Left" VerticalAlignment="Top"/>
                <TextBlock x:Name="ChartEmptyText" Style="{StaticResource Muted}" HorizontalAlignment="Center"
                           VerticalAlignment="Center" Text="Remove some folders to see the space freed over time."/>
              </Grid>
            </DockPanel>
          </Border>

          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
            <Button x:Name="RestoreSelectedButton" DockPanel.Dock="Right" Content="Restore selected delete" IsEnabled="False"
                    ToolTip="Put the folders from the selected delete back from the Recycle Bin"/>
            <TextBlock Text="Activity" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </DockPanel>
          <DataGrid x:Name="ActivityGrid" AutoGenerateColumns="False" IsReadOnly="True" CanUserAddRows="False" SelectionMode="Single">
            <DataGrid.Columns>
              <DataGridTextColumn Header="Time" Binding="{Binding Time}" Width="140"/>
              <DataGridTextColumn Header="Event" Binding="{Binding Event}" Width="170"/>
              <DataGridTextColumn Header="Folders" Binding="{Binding Folders}" Width="80"/>
              <DataGridTextColumn Header="Size (MB)" Binding="{Binding SizeMB, StringFormat=N2}" Width="100"/>
              <DataGridTextColumn Header="Details" Binding="{Binding Detail}" Width="*"/>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@

    $SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinPkgScan settings" Width="580" Height="720" MinWidth="480" MinHeight="600"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False" FontFamily="Segoe UI" FontSize="13"
        Background="{DynamicResource BgBrush}" Foreground="{DynamicResource TextBrush}">
  <Window.Resources>
<!--SHARED-->
  </Window.Resources>
  <DockPanel Margin="18">
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="CancelButton" Content="Cancel" IsCancel="True"/>
      <Button x:Name="SaveButton" Content="Save" Style="{StaticResource Primary}" IsDefault="True"/>
    </StackPanel>
    <StackPanel DockPanel.Dock="Top">
      <TextBlock Text="Settings" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,12"/>

      <TextBlock Text="Skip folders changed in the last" FontWeight="SemiBold"/>
      <StackPanel Orientation="Horizontal" Margin="0,4,0,2">
        <TextBox x:Name="MinAgeBox" Width="70" TextAlignment="Right"/>
        <TextBlock Text="days" VerticalAlignment="Center" Margin="8,0,0,0"/>
      </StackPanel>
      <TextBlock Style="{StaticResource Muted}" FontSize="12" Margin="0,0,0,12"
                 Text="A folder with anything changed more recently is never removed. 0 turns this off. Default 30."/>

      <TextBlock Text="Administrator checks" FontWeight="SemiBold"/>
      <ComboBox x:Name="AdminBox" Width="200" HorizontalAlignment="Left" Margin="0,4,0,2">
        <ComboBoxItem Content="Auto"/>
        <ComboBoxItem Content="On"/>
        <ComboBoxItem Content="Off"/>
      </ComboBox>
      <TextBlock Style="{StaticResource Muted}" FontSize="12" Margin="0,0,0,12"
                 Text="Auto runs them when the scan runs as administrator. On always tries them. Off never does."/>

      <TextBlock Text="Theme" FontWeight="SemiBold"/>
      <ComboBox x:Name="ThemeBox" Width="200" HorizontalAlignment="Left" Margin="0,4,0,12">
        <ComboBoxItem Content="System"/>
        <ComboBoxItem Content="Light"/>
        <ComboBoxItem Content="Dark"/>
      </ComboBox>

      <TextBlock Text="Scheduled scan" FontWeight="SemiBold"/>
      <StackPanel Orientation="Horizontal" Margin="0,4,0,2">
        <ComboBox x:Name="ScheduleBox" Width="110">
          <ComboBoxItem Content="Off"/>
          <ComboBoxItem Content="Daily"/>
          <ComboBoxItem Content="Weekly"/>
        </ComboBox>
        <ComboBox x:Name="DayBox" Width="130" Margin="8,0,0,0">
          <ComboBoxItem Content="Monday"/>
          <ComboBoxItem Content="Tuesday"/>
          <ComboBoxItem Content="Wednesday"/>
          <ComboBoxItem Content="Thursday"/>
          <ComboBoxItem Content="Friday"/>
          <ComboBoxItem Content="Saturday"/>
          <ComboBoxItem Content="Sunday"/>
        </ComboBox>
        <TextBlock Text="at" VerticalAlignment="Center" Margin="8,0"/>
        <TextBox x:Name="TimeBox" Width="64" TextAlignment="Center" ToolTip="24-hour time, e.g. 19:00"/>
      </StackPanel>
      <TextBlock x:Name="ScheduleNoteText" Style="{StaticResource Muted}" FontSize="12" Margin="0,0,0,12"
                 Text="Scans in the background while you are signed in, and shows a notification when new leftover folders are found. It never removes anything."/>

      <CheckBox x:Name="UpdateBox" Content="Check for new versions once a day" Margin="0,0,0,14"/>

      <TextBlock Text="Exclude list" FontWeight="SemiBold"/>
      <TextBlock Style="{StaticResource Muted}" FontSize="12" Margin="0,2,0,4"
                 Text="Folders matching a line here are left out of scans and never removed. One name or pattern per line, e.g. Contoso.*"/>
    </StackPanel>
    <TextBlock x:Name="ExcludePathText" DockPanel.Dock="Bottom" Style="{StaticResource Muted}" FontSize="11" Margin="0,4,0,0"/>
    <TextBox x:Name="ExcludeBox" AcceptsReturn="True" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
             FontFamily="Consolas" TextWrapping="NoWrap" VerticalContentAlignment="Top"/>
  </DockPanel>
</Window>
'@

    $ControlNames = @(
        'SettingsButton', 'ReportButton', 'AdminScanButton', 'ScanButton',
        'StatusText', 'BusyBar', 'Tabs', 'HistoryTab',
        'OrphanValue', 'SafeValue', 'NewValue', 'WindowsValue', 'FreedValue', 'UpdateButton', 'GroupByBox', 'RestoreSelectedButton',
        'RestoreButton', 'PreviewButton', 'DeleteButton', 'MarkedText', 'RuleText',
        'ViewBox', 'MarkAllBox', 'FilterBox', 'ResultsGrid', 'EmptyText',
        'HistScansValue', 'HistRemovedValue', 'HistFreedValue',
        'ChartStartText', 'ChartEndText', 'FreedChart', 'ChartMaxText', 'ChartEmptyText', 'ActivityGrid'
    )

    $SettingsControlNames = @(
        'CancelButton', 'SaveButton', 'MinAgeBox', 'AdminBox', 'ThemeBox', 'ExcludeBox', 'ExcludePathText',
        'ScheduleBox', 'DayBox', 'TimeBox', 'ScheduleNoteText', 'UpdateBox'
    )

    function Show-Message {
        param([string]$Text, [string]$Icon = 'Information', [string]$Buttons = 'OK')
        if ($script:MainWindow -and $script:MainWindow.IsVisible) {
            return [System.Windows.MessageBox]::Show($script:MainWindow, $Text, 'WinPkgScan', $Buttons, $Icon)
        }
        return [System.Windows.MessageBox]::Show($Text, 'WinPkgScan', $Buttons, $Icon)
    }

    function Get-OutputTail {
        # Last lines a script printed, for error messages.
        if (Test-Path -LiteralPath $Paths.Output) {
            return ((Get-Content -LiteralPath $Paths.Output -Tail 12) -join "`n")
        }
        return ''
    }

    function Get-WindowFromXaml {
        # Loads a window from XAML with the shared styles.
        param([string]$Text)
        $full = $Text.Replace('<!--SHARED-->', $SharedResources)
        $reader = New-Object System.Xml.XmlNodeReader ([xml]$full)
        return [System.Windows.Markup.XamlReader]::Load($reader)
    }

    function Show-DarkTitleBar {
        # Dark or light title bar to match the theme (Windows 10 20H1 and later).
        param($Window, [bool]$Dark)
        try {
            if (-not ('WinPkgScanApp.Dwm' -as [type])) {
                Add-Type -Namespace WinPkgScanApp -Name Dwm -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("dwmapi.dll")]
public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attribute, ref int value, int size);
'@
            }
            $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).EnsureHandle()
            $value = [int]$Dark
            if ([WinPkgScanApp.Dwm]::DwmSetWindowAttribute($hwnd, 20, [ref]$value, 4) -ne 0) {
                [void][WinPkgScanApp.Dwm]::DwmSetWindowAttribute($hwnd, 19, [ref]$value, 4)
            }
        }
        catch {
            Write-Verbose "Title bar theme not changed: $($_.Exception.Message)"
        }
    }

    function Show-Theme {
        # Puts the light or dark colours into a window.
        param($Window, [string]$Name)
        $converter = New-Object System.Windows.Media.BrushConverter
        $palette = Get-ThemePalette -Name $Name
        foreach ($key in $palette.Keys) {
            $brush = $converter.ConvertFromString($palette[$key])
            $brush.Freeze()
            $Window.Resources[$key] = $brush
        }
        Show-DarkTitleBar -Window $Window -Dark ($Name -eq 'Dark')
    }

    function Get-CurrentThemeName {
        return Resolve-ThemeName -Setting $script:Setting.Theme -SystemUsesLight (Get-SystemUsesLightTheme)
    }

    function Show-WindowIcon {
        param($Window)
        try {
            if (Test-Path -LiteralPath $Paths.Icon -PathType Leaf) {
                $Window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri $Paths.Icon))
            }
            elseif ($WpsIsExe) {
                Add-Type -AssemblyName System.Drawing
                $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($WpsSelfPath)
                $Window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($icon.Handle,
                    [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
            }
        }
        catch {
            Write-Verbose "Icon not loaded: $($_.Exception.Message)"
        }
    }

    function Show-BusyState {
        param([bool]$Busy, [string]$Text)
        $script:IsBusy = $Busy
        $ui.BusyBar.IsIndeterminate = $true
        $ui.BusyBar.Value = 0
        $ui.BusyBar.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
        foreach ($b in 'ScanButton', 'AdminScanButton', 'RestoreButton', 'ReportButton', 'SettingsButton') { $ui[$b].IsEnabled = -not $Busy }
        Show-RestoreSelectedState
        if ($Text) { $ui.StatusText.Text = $Text }
        Show-MarkedTotal
    }

    function Show-Progress {
        # Moves the progress bar for a "PROGRESS done/total name" line.
        param($Info)
        if (-not $Info) { return }
        $ui.BusyBar.IsIndeterminate = $false
        $ui.BusyBar.Value = $Info.Percent
        $ui.StatusText.Text = "Scanning... $($Info.Done) of $($Info.Total) folders  $($Info.Name)"
    }

    function Show-MarkedTotal {
        $total = Get-MarkedTotal -Rows @($script:Rows)
        $ui.MarkedText.Text = "$($total.Count) marked ($(Format-Size $total.SizeMB))"
        $canAct = ($total.Count -gt 0) -and -not $script:IsBusy
        $ui.PreviewButton.IsEnabled = $canAct
        $ui.DeleteButton.IsEnabled  = $canAct
    }

    function Show-ResultView {
        if ($script:View) { $script:View.Refresh() }
        $shown = 0
        if ($script:View) { foreach ($r in $script:View) { $shown++ } }
        if (@($script:Rows).Count -eq 0) {
            $ui.EmptyText.Text = if (Test-Path -LiteralPath $Paths.Csv) { 'No leftover app folders were found.' } else { 'No scan yet. Click Scan to find leftover app folders.' }
            $ui.EmptyText.Visibility = 'Visible'
        }
        elseif ($shown -eq 0) {
            $ui.EmptyText.Text = 'Nothing to show here. Try another view or clear the filter.'
            $ui.EmptyText.Visibility = 'Visible'
        }
        else {
            $ui.EmptyText.Visibility = 'Collapsed'
        }
    }

    function Show-FreedChart {
        # Draws the space freed over time. Width and Height default to the canvas size.
        param($History, [double]$Width = 0, [double]$Height = 0)
        $canvas = $ui.FreedChart
        $canvas.Children.Clear()
        if ($Width -le 0)  { $Width  = $canvas.ActualWidth }
        if ($Height -le 0) { $Height = $canvas.ActualHeight }
        $series = @(Get-FreedSeries -History $History)
        if ($series.Count -eq 0) {
            $ui.ChartEmptyText.Visibility = 'Visible'
            $ui.ChartMaxText.Text = ''; $ui.ChartStartText.Text = ''; $ui.ChartEndText.Text = ''
            return
        }
        $ui.ChartEmptyText.Visibility = 'Collapsed'
        $max = ($series | Measure-Object -Property TotalMB -Maximum).Maximum
        $ui.ChartMaxText.Text   = Format-Size $max
        $ui.ChartStartText.Text = $series[0].Time
        $ui.ChartEndText.Text   = $series[-1].Time
        if ($Width -lt 20 -or $Height -lt 20) { return }

        # Start the line at zero, before the first removal.
        $line = @([PSCustomObject]@{ Time = $series[0].Time; TotalMB = 0.0 }) + $series
        $top = 18.0
        $points = @(Get-ChartPoint -Series $line -Width ($Width - 8) -Height ($Height - $top - 2))

        $base = New-Object System.Windows.Shapes.Line
        $base.X1 = 0; $base.X2 = $Width; $base.Y1 = $Height - 1; $base.Y2 = $Height - 1; $base.StrokeThickness = 1
        $base.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'LineBrush')
        [void]$canvas.Children.Add($base)

        $area = New-Object System.Windows.Shapes.Polygon
        $poly = New-Object System.Windows.Shapes.Polyline
        $area.Points.Add((New-Object System.Windows.Point(($points[0].X + 4), ($Height - 1))))
        foreach ($p in $points) {
            $pt = New-Object System.Windows.Point(($p.X + 4), ($p.Y + $top))
            $area.Points.Add($pt)
            $poly.Points.Add($pt)
        }
        $area.Points.Add((New-Object System.Windows.Point(($points[-1].X + 4), ($Height - 1))))
        $area.Opacity = 0.15
        $area.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'AccentBrush')
        $poly.StrokeThickness = 2
        $poly.StrokeLineJoin = 'Round'
        $poly.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'AccentBrush')
        [void]$canvas.Children.Add($area)
        [void]$canvas.Children.Add($poly)

        foreach ($p in $points | Select-Object -Skip 1) {
            $dot = New-Object System.Windows.Shapes.Ellipse
            $dot.Width = 6; $dot.Height = 6
            $dot.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'AccentBrush')
            [System.Windows.Controls.Canvas]::SetLeft($dot, $p.X + 1)
            [System.Windows.Controls.Canvas]::SetTop($dot, $p.Y + $top - 3)
            [void]$canvas.Children.Add($dot)
        }
    }

    function Show-HistoryView {
        param($History)
        if (-not $History) { $History = Read-History -Path $Paths.History }
        $script:History = $History
        $removed = 0
        foreach ($r in @($History.Removals)) { if ($r) { $removed += [int]$r.Folders } }
        $ui.HistScansValue.Text   = "$(@($History.Scans | Where-Object { $_ }).Count)"
        $ui.HistRemovedValue.Text = "$removed"
        $ui.HistFreedValue.Text   = Format-Size (Get-FreedMB $History)
        $ui.FreedValue.Text       = $ui.HistFreedValue.Text
        $ui.ActivityGrid.ItemsSource = @(Get-HistoryActivity -History $History)
        Show-FreedChart -History $History
    }

    function Import-ScanView {
        # Loads the app's last scan into the list and the summary cards.
        $rows = @(Read-ScanResult -CsvPath $Paths.Csv)
        $script:Rows = New-Object System.Collections.ObjectModel.ObservableCollection[object]
        foreach ($r in $rows) {
            $r.add_PropertyChanged({ Show-MarkedTotal })
            $script:Rows.Add($r)
        }
        $ui.ResultsGrid.ItemsSource = $script:Rows
        $script:View = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:Rows)
        $script:View.Filter = [Predicate[object]] {
            param($item)
            Test-RowVisible -Row $item -View $ui.ViewBox.SelectedIndex -Filter $ui.FilterBox.Text
        }

        $orphans = @($rows | Where-Object Category -eq 'Orphaned package')
        $mb = 0.0; foreach ($o in $orphans) { $mb += $o.SizeMB }
        $history = Read-History -Path $Paths.History
        $ui.OrphanValue.Text  = "$($orphans.Count)  ($(Format-Size $mb))"
        $ui.NewValue.Text     = if (-not (Test-Path -LiteralPath $Paths.Csv)) { '-' }
                                elseif (@($history.Scans).Count -gt 1) { "$(@($rows | Where-Object { $_.IsNew }).Count)" }
                                else { 'First scan' }
        $ui.WindowsValue.Text = "$(@($rows | Where-Object Category -eq 'Windows component').Count)"
        $safe = @($orphans | Where-Object Advice -eq 'Likely safe')
        $safeMB = 0.0; foreach ($o in $safe) { $safeMB += $o.SizeMB }
        $ui.SafeValue.Text    = if (Test-Path -LiteralPath $Paths.Csv) { "$($safe.Count)  ($(Format-Size $safeMB))" } else { '-' }

        $ui.MarkAllBox.IsChecked = $false
        if (Test-Path -LiteralPath $Paths.Csv) {
            $when = (Get-Item -LiteralPath $Paths.Csv).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
            $ui.StatusText.Text = "Scanned $when. Tick the orphaned folders to remove. Right-click a row for more."
        }
        Show-HistoryView -History $history
        Show-Grouping
        Show-ResultView
        Show-MarkedTotal
    }

    function Invoke-ScriptAsync {
        # Runs a WinPkgScan command in the background. $OnDone gets the exit code.
        param([string]$Command, [string[]]$Arguments, [string]$BusyText, [scriptblock]$OnDone, [switch]$Elevated, [switch]$ShowProgress)
        if (-not (Test-Path -LiteralPath $Paths.AppDir)) { New-Item -ItemType Directory -Path $Paths.AppDir -Force | Out-Null }
        Remove-Item -LiteralPath $Paths.Output -ErrorAction SilentlyContinue
        $run  = Get-WinPkgScanCommand -Folder $WpsAppFolder -Command $Command -Arguments $Arguments
        $exe  = $run.FilePath
        $line = $run.Arguments
        if ($Elevated) {
            $proc = Start-Process -FilePath $exe -ArgumentList $line -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
        }
        else {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName        = $env:ComSpec
            $psi.Arguments       = '/d /s /c ""' + $exe + '" ' + $line + ' > "' + $Paths.Output + '" 2>&1"'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow  = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
        }
        $script:Job = [PSCustomObject]@{ Process = $proc; OnDone = $OnDone; ShowProgress = ($ShowProgress -and -not $Elevated) }
        Show-BusyState -Busy $true -Text $BusyText
        $script:Timer.Start()
    }

    function Invoke-Scan {
        param([switch]$Elevated)
        if ($script:IsBusy) { return }
        $text = if ($Elevated) { 'Scanning as administrator... Windows may ask for permission.' } else { 'Scanning...' }
        $script:ScanStarted = Get-Date
        try {
            Invoke-ScriptAsync -Command 'scan' -Arguments (Get-ScanArgument -Paths $Paths -Setting $script:Setting) `
                -BusyText $text -Elevated:$Elevated -ShowProgress -OnDone {
                    param($code)
                    # An elevated scan may not report its exit code: then check the CSV is new.
                    $fresh = (Test-Path -LiteralPath $Paths.Csv) -and
                             ((Get-Item -LiteralPath $Paths.Csv).LastWriteTime -ge $script:ScanStarted.AddSeconds(-2))
                    if ($code -eq 0 -or ($null -eq $code -and $fresh)) { Import-ScanView }
                    else {
                        $ui.StatusText.Text = 'The scan did not finish.'
                        Show-Message -Text "The scan did not finish (exit code $code).`n`n$(Get-OutputTail)" -Icon 'Warning' | Out-Null
                    }
                }
        }
        catch {
            Show-BusyState -Busy $false -Text 'The scan was not started.'
            Show-Message -Text "The scan was not started: $($_.Exception.Message)" -Icon 'Warning' | Out-Null
        }
    }

    function Invoke-Remove {
        param([switch]$Preview)
        $total = Get-MarkedTotal -Rows @($script:Rows)
        if ($total.Count -eq 0 -or $script:IsBusy) { return }
        if (-not $Preview) {
            $answer = Show-Message -Icon 'Question' -Buttons 'YesNo' -Text (
                "Move $($total.Count) folder$(if ($total.Count -ne 1) { 's' }) ($(Format-Size $total.SizeMB)) to the Recycle Bin?`n`n" +
                "Each folder is checked again first, and skipped if any check fails. " +
                "You can put them back with Restore last delete.")
            if ("$answer" -ne 'Yes') { return }
        }
        Export-MarkedCsv -Rows @($script:Rows) -Path $Paths.Marked | Out-Null
        $log = if ($Preview) { $Paths.PreviewLog } else { Join-Path $Paths.AppDir ("WinPkgScan-DeleteLog-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss')) }
        Remove-Item -LiteralPath $Paths.PreviewLog -ErrorAction SilentlyContinue
        $script:LastLog = $log
        $script:LastWasPreview = [bool]$Preview
        Invoke-ScriptAsync -Command 'delete' -Arguments (Get-RemoveArgument -Paths $Paths -Setting $script:Setting -LogPath $log -Preview:$Preview) `
            -BusyText $(if ($Preview) { 'Checking the marked folders...' } else { 'Moving the marked folders to the Recycle Bin...' }) `
            -OnDone {
                param($code)
                $summary = Get-LogSummary -Path $script:LastLog
                if (@($summary.Rows).Count -eq 0) {
                    Show-Message -Text "Nothing was done (exit code $code).`n`n$(Get-OutputTail)" -Icon 'Warning' | Out-Null
                    return
                }
                if ($script:LastWasPreview) {
                    $ui.StatusText.Text = 'Preview finished. Nothing was changed.'
                    Show-Message -Text ("Preview: nothing was changed.`n`n" + (Format-LogSummary -Summary $summary -Preview)) | Out-Null
                }
                else {
                    Show-Message -Text (Format-LogSummary -Summary $summary) -Icon $(if ($summary.Failed -gt 0) { 'Warning' } else { 'Information' }) | Out-Null
                    Invoke-Scan
                }
            }
    }

    function Invoke-Restore {
        # Restores the app's last delete, or the delete log given.
        param([string]$LogPath)
        if ($script:IsBusy) { return }
        $log = if ($LogPath) { Get-Item -LiteralPath $LogPath -ErrorAction SilentlyContinue } else { Get-NewestDeleteLog -Folder $Paths.AppDir }
        $summary = if ($log) { Get-LogSummary -Path $log.FullName } else { $null }
        if (-not $summary -or $summary.Recycled -eq 0) {
            $why = if ($LogPath) { 'the delete log of that run was not found, or it moved nothing to the Recycle Bin.' }
                   else { 'the app has not moved any folders to the Recycle Bin yet.' }
            Show-Message -Text "There is nothing to restore: $why" | Out-Null
            return
        }
        $which = if ($LogPath) { 'the selected delete' } else { 'the last delete' }
        $answer = Show-Message -Icon 'Question' -Buttons 'YesNo' -Text (
            "Put back the $($summary.Recycled) folder$(if ($summary.Recycled -ne 1) { 's' }) from $which ($($log.LastWriteTime.ToString('yyyy-MM-dd HH:mm')))?`n`n" +
            "A folder is skipped if something already exists at its place, or if it is no longer in the Recycle Bin.")
        if ("$answer" -ne 'Yes') { return }
        Invoke-ScriptAsync -Command 'restore' -Arguments @('-LogPath', $log.FullName, '-NoPause') `
            -BusyText 'Restoring folders from the Recycle Bin...' -OnDone {
                param($code)
                $result = (Get-OutputTail) -split "`n" | Where-Object { $_ -match '^Restored:' } | Select-Object -Last 1
                $icon = if ($code -eq 0) { 'Information' } else { 'Warning' }
                Show-Message -Text $(if ($result) { $result.Trim() } else { "Restore finished with exit code $code.`n`n$(Get-OutputTail)" }) -Icon $icon | Out-Null
                Invoke-Scan
            }
    }

    function Get-SettingsWindow {
        # Builds the Settings window, filled in with the current settings.
        $dialog = Get-WindowFromXaml -Text $SettingsXaml
        $sui = @{}
        foreach ($name in $SettingsControlNames) { $sui[$name] = $dialog.FindName($name) }
        $sui.MinAgeBox.Text = "$($script:Setting.MinAgeDays)"
        $sui.AdminBox.SelectedIndex = [array]::IndexOf(@('Auto', 'On', 'Off'), "$($script:Setting.AdminChecks)")
        $sui.ThemeBox.SelectedIndex = [array]::IndexOf(@('System', 'Light', 'Dark'), "$($script:Setting.Theme)")
        $sui.ScheduleBox.SelectedIndex = [array]::IndexOf(@('Off', 'Daily', 'Weekly'), "$($script:Setting.ScheduleFrequency)")
        $sui.DayBox.SelectedIndex = [array]::IndexOf((Get-WeekDay), "$($script:Setting.ScheduleDay)")
        $sui.TimeBox.Text = "$($script:Setting.ScheduleTime)"
        $sui.UpdateBox.IsChecked = [bool]$script:Setting.CheckForUpdates
        $sui.ExcludeBox.Text = Read-ExcludeText -Path $Paths.Exclude
        $sui.ExcludePathText.Text = "Saved in $($Paths.Exclude). The scripts and the menu use this list too."
        Show-Theme -Window $dialog -Name (Get-CurrentThemeName)
        Show-WindowIcon -Window $dialog
        return [PSCustomObject]@{ Window = $dialog; Controls = $sui }
    }

    function Show-SettingsDialog {
        $built = Get-SettingsWindow
        $built.Window.Owner = $script:MainWindow
        $script:SettingsWindow = $built
        $script:SettingsResult = $null

        $built.Controls.SaveButton.Add_Click({
            $sui = $script:SettingsWindow.Controls
            if (-not (Test-MinAgeDay -Text $sui.MinAgeBox.Text)) {
                [System.Windows.MessageBox]::Show($script:SettingsWindow.Window, 'Enter a whole number of days from 0 to 36500.',
                    'WinPkgScan', 'OK', 'Warning') | Out-Null
                $sui.MinAgeBox.Focus() | Out-Null
                return
            }
            if (-not (Test-ScheduleTime -Text $sui.TimeBox.Text)) {
                [System.Windows.MessageBox]::Show($script:SettingsWindow.Window, 'Enter the scan time as 24-hour HH:mm, for example 19:00.',
                    'WinPkgScan', 'OK', 'Warning') | Out-Null
                $sui.TimeBox.Focus() | Out-Null
                return
            }
            $script:SettingsResult = [PSCustomObject]@{
                MinAgeDays  = [int]$sui.MinAgeBox.Text.Trim()
                AdminChecks = @('Auto', 'On', 'Off')[[math]::Max(0, $sui.AdminBox.SelectedIndex)]
                Theme       = @('System', 'Light', 'Dark')[[math]::Max(0, $sui.ThemeBox.SelectedIndex)]
                ScheduleFrequency = @('Off', 'Daily', 'Weekly')[[math]::Max(0, $sui.ScheduleBox.SelectedIndex)]
                ScheduleDay       = (Get-WeekDay)[[math]::Max(0, $sui.DayBox.SelectedIndex)]
                ScheduleTime      = $sui.TimeBox.Text.Trim()
                CheckForUpdates   = [bool]$sui.UpdateBox.IsChecked
                Exclude     = $sui.ExcludeBox.Text
            }
            $script:SettingsWindow.Window.DialogResult = $true
        })

        $saved = $built.Window.ShowDialog()
        $script:SettingsWindow = $null
        if (-not $saved -or -not $script:SettingsResult) { return }
        $new = $script:SettingsResult
        $old = $script:Setting
        if (Test-ScheduleChanged -Old $old -New $new) {
            $result = Invoke-ScheduleScript -Arguments (Get-ScheduleArgument -Setting $new)
            if (-not $result.Ok) {
                Show-Message -Icon 'Warning' -Text "The scheduled scan could not be changed, so it was left as it was.`n`n$($result.Output)" | Out-Null
                $new.ScheduleFrequency = $old.ScheduleFrequency
                $new.ScheduleDay = $old.ScheduleDay
                $new.ScheduleTime = $old.ScheduleTime
            }
        }
        try {
            Save-AppSetting -Setting $new -Path $Paths.Settings
            if ($new.Exclude -ne (Read-ExcludeText -Path $Paths.Exclude)) { Save-ExcludeText -Path $Paths.Exclude -Text $new.Exclude }
        }
        catch {
            Show-Message -Text "The settings could not be saved: $($_.Exception.Message)" -Icon 'Warning' | Out-Null
            return
        }
        $script:Setting = Read-AppSetting -Path $Paths.Settings
        Show-Theme -Window $script:MainWindow -Name (Get-CurrentThemeName)
        $ui.RuleText.Text = Get-RuleText -Days $script:Setting.MinAgeDays
        $count = Get-ExcludeCount -Text (Read-ExcludeText -Path $Paths.Exclude)
        $schedule = switch ($script:Setting.ScheduleFrequency) {
            'Daily'  { "daily at $($script:Setting.ScheduleTime)" }
            'Weekly' { "every $($script:Setting.ScheduleDay) at $($script:Setting.ScheduleTime)" }
            default  { 'off' }
        }
        $ui.StatusText.Text = "Settings saved. Exclude list: $count pattern$(if ($count -ne 1) { 's' }). Scheduled scan: $schedule."
        if ($script:Setting.CheckForUpdates) { Request-UpdateCheck }
    }

    function Invoke-ScheduleScript {
        # Runs "WinPkgScan schedule" and waits for it. It takes a few seconds.
        param([hashtable]$Arguments)
        $list = @()
        foreach ($key in $Arguments.Keys) {
            $value = $Arguments[$key]
            if ($value -is [bool]) { if ($value) { $list += "-$key" } }
            else { $list += @("-$key", "$value") }
        }
        try {
            if (-not (Test-Path -LiteralPath $Paths.AppDir)) { New-Item -ItemType Directory -Path $Paths.AppDir -Force | Out-Null }
            $out = Join-Path $Paths.AppDir 'schedule-output.txt'
            $run = Get-WinPkgScanCommand -Folder $WpsAppFolder -Command 'schedule' -Arguments $list
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName        = $env:ComSpec
            $psi.Arguments       = '/d /s /c ""' + $run.FilePath + '" ' + $run.Arguments + ' > "' + $out + '" 2>&1"'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow  = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            if (-not $proc.WaitForExit(120000)) { return [PSCustomObject]@{ Ok = $false; Output = 'Task Scheduler did not answer in time.' } }
            $text = if (Test-Path -LiteralPath $out) { (Get-Content -LiteralPath $out | Where-Object { $_.Trim() }) -join "`n" } else { '' }
            return [PSCustomObject]@{ Ok = ($proc.ExitCode -eq 0); Output = $text }
        }
        catch {
            return [PSCustomObject]@{ Ok = $false; Output = $_.Exception.Message }
        }
    }

    function Show-UpdateOffer {
        param([string]$Version, [string]$Url)
        if (-not $Version -or -not $Url) { return }
        $newer = Get-UpdateInfo -Release ([PSCustomObject]@{ tag_name = "v$Version"; html_url = $Url }) -Current $AppVersion
        if (-not $newer.Newer) { $ui.UpdateButton.Visibility = 'Collapsed'; return }
        $script:UpdateUrl = $Url
        $ui.UpdateButton.Content = "Update to $Version"
        $ui.UpdateButton.Visibility = 'Visible'
    }

    function Request-UpdateCheck {
        # Asks GitHub for the latest release, at most once a day, without
        # holding up the window. The answer is picked up by the update timer.
        if (-not $script:Setting.CheckForUpdates -or $script:UpdateTask) { return }
        $state = Read-UpdateState -Path $Paths.Update
        Show-UpdateOffer -Version $state.Version -Url $state.Url
        if (-not (Test-UpdateCheckDue -LastCheck $state.LastCheck)) { return }
        try {
            Add-Type -AssemblyName System.Net.Http
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromSeconds(20)
            [void]$client.DefaultRequestHeaders.UserAgent.TryParseAdd("WinPkgScan/$AppVersion")
            $script:UpdateClient = $client
            $script:UpdateTask = $client.GetStringAsync('https://api.github.com/repos/leaurix/WinPkgScan/releases/latest')
            $script:UpdateTimer.Start()
        }
        catch {
            Write-Verbose "Update check not started: $($_.Exception.Message)"
            $script:UpdateTask = $null
        }
    }

    function Complete-UpdateCheck {
        $task = $script:UpdateTask
        if (-not $task -or -not $task.IsCompleted) { return }
        $script:UpdateTimer.Stop()
        $script:UpdateTask = $null
        try {
            if ("$($task.Status)" -eq 'RanToCompletion') {
                $info = Get-UpdateInfo -Release ($task.Result | ConvertFrom-Json) -Current $AppVersion
                Save-UpdateState -Path $Paths.Update -Version $info.Version -Url $info.Url
                Show-UpdateOffer -Version $info.Version -Url $info.Url
            }
        }
        catch {
            Write-Verbose "Update check failed: $($_.Exception.Message)"
        }
        finally {
            if ($script:UpdateClient) { $script:UpdateClient.Dispose(); $script:UpdateClient = $null }
        }
    }

    function Find-RowFromSource {
        # The results row under the mouse, from the element that was clicked.
        param($Source)
        $element = $Source
        while ($element -and -not ($element -is [System.Windows.Controls.DataGridRow])) {
            if ($element -is [System.Windows.Media.Visual] -or $element -is [System.Windows.Media.Media3D.Visual3D]) {
                $element = [System.Windows.Media.VisualTreeHelper]::GetParent($element)
            }
            else {
                $element = $element.Parent
            }
        }
        return $element
    }

    function Get-ResultsMenu {
        # Right-click menu for the results list.
        $menu = New-Object System.Windows.Controls.ContextMenu
        $items = [ordered]@{
            'Open folder'         = { $r = $ui.ResultsGrid.SelectedItem; if ($r -and (Test-Path -LiteralPath $r.FullPath)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($r.FullPath)`"" } }
            'Copy path'           = { $r = $ui.ResultsGrid.SelectedItem; if ($r) { [System.Windows.Clipboard]::SetText($r.FullPath) ; $ui.StatusText.Text = "Copied: $($r.FullPath)" } }
            'Copy name'           = { $r = $ui.ResultsGrid.SelectedItem; if ($r) { [System.Windows.Clipboard]::SetText($r.FolderName); $ui.StatusText.Text = "Copied: $($r.FolderName)" } }
            'Mark'                = { foreach ($r in @($ui.ResultsGrid.SelectedItems)) { if ($r.CanMark) { $r.Marked = $true } } }
            'Unmark'              = { foreach ($r in @($ui.ResultsGrid.SelectedItems)) { $r.Marked = $false } }
            'Exclude this folder' = { Invoke-ExcludeRow -Row $ui.ResultsGrid.SelectedItem }
        }
        foreach ($header in $items.Keys) {
            $item = New-Object System.Windows.Controls.MenuItem
            $item.Header = $header
            $item.Add_Click($items[$header])
            [void]$menu.Items.Add($item)
            if ($header -eq 'Copy name' -or $header -eq 'Unmark') { [void]$menu.Items.Add((New-Object System.Windows.Controls.Separator)) }
        }
        $menu.Add_Opened({
            # Popups do not see the window's colours: copy them in.
            $this.Background  = $script:MainWindow.Resources['CardBrush']
            $this.Foreground  = $script:MainWindow.Resources['TextBrush']
            $this.BorderBrush = $script:MainWindow.Resources['LineBrush']
        })
        return $menu
    }

    function Invoke-ExcludeRow {
        # Adds the folder to your exclude list and takes it out of the list.
        param($Row)
        if (-not $Row) { return }
        $answer = Show-Message -Icon 'Question' -Buttons 'YesNo' -Text (
            "Add $($Row.FolderName) to your exclude list?`n`nIt will be left out of future scans and never removed. " +
            "You can take it out again in Settings.")
        if ("$answer" -ne 'Yes') { return }
        try {
            [void](Add-ExcludePattern -Path $Paths.Exclude -Pattern $Row.FolderName)
            $Row.Marked = $false
            [void]$script:Rows.Remove($Row)
            Show-ResultView
            Show-MarkedTotal
            $ui.StatusText.Text = "Excluded $($Row.FolderName). It is left out of future scans."
        }
        catch {
            Show-Message -Icon 'Warning' -Text "The exclude list could not be saved: $($_.Exception.Message)" | Out-Null
        }
    }

    function Show-Grouping {
        # Groups the results by publisher when the box is ticked.
        if (-not $script:View) { return }
        $script:View.GroupDescriptions.Clear()
        if ($ui.GroupByBox.IsChecked) {
            $script:View.GroupDescriptions.Add((New-Object System.Windows.Data.PropertyGroupDescription 'PublisherGroup'))
        }
    }

    function Show-RestoreSelectedState {
        $row = $ui.ActivityGrid.SelectedItem
        $ui.RestoreSelectedButton.IsEnabled = [bool]($row -and $row.CanRestore -and -not $script:IsBusy)
    }

    # ------------------------------------------------------------
    # Build the window
    # ------------------------------------------------------------

    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        Initialize-AppType

        $Paths   = Get-AppPath
        $window  = Get-WindowFromXaml -Text $Xaml
        $script:MainWindow = $window
        $ui = @{}
        foreach ($name in $ControlNames) { $ui[$name] = $window.FindName($name) }

        $script:Setting = Read-AppSetting -Path $Paths.Settings
        $script:Rows    = New-Object System.Collections.ObjectModel.ObservableCollection[object]
        $script:View    = $null
        $script:Job     = $null
        $script:IsBusy  = $false
        $script:History = $null
        $script:Timer   = New-Object System.Windows.Threading.DispatcherTimer
        $script:Timer.Interval = [TimeSpan]::FromMilliseconds(300)
        $script:UpdateTask   = $null
        $script:UpdateClient = $null
        $script:UpdateUrl    = $null
        $script:UpdateTimer  = New-Object System.Windows.Threading.DispatcherTimer
        $script:UpdateTimer.Interval = [TimeSpan]::FromSeconds(1)
        $script:UpdateTimer.Add_Tick({ Complete-UpdateCheck })
        $window.Title = "WinPkgScan $AppVersion"
        $ui.RuleText.Text = Get-RuleText -Days $script:Setting.MinAgeDays
        Show-WindowIcon -Window $window
        Show-Theme -Window $window -Name (Get-CurrentThemeName)

        $script:Timer.Add_Tick({
            $job = $script:Job
            if (-not $job) { $script:Timer.Stop(); return }
            $finished = $true
            try { $finished = $job.Process.HasExited } catch { $finished = $true }
            if (-not $finished) {
                if ($job.ShowProgress) { Show-Progress -Info (Get-ProgressInfo -Line (Get-OutputLastLine -Path $Paths.Output)) }
                return
            }
            $script:Timer.Stop()
            $code = $null
            try { $code = $job.Process.ExitCode } catch { $code = $null }
            $script:Job = $null
            Show-BusyState -Busy $false -Text 'Done.'
            try { & $job.OnDone $code }
            catch { Show-Message -Text "Something went wrong: $($_.Exception.Message)" -Icon 'Error' | Out-Null }
        })

        $ui.ScanButton.Add_Click({ Invoke-Scan })
        $ui.AdminScanButton.Add_Click({ Invoke-Scan -Elevated })
        $ui.PreviewButton.Add_Click({ Invoke-Remove -Preview })
        $ui.DeleteButton.Add_Click({ Invoke-Remove })
        $ui.RestoreButton.Add_Click({ Invoke-Restore })
        $ui.SettingsButton.Add_Click({ Show-SettingsDialog })
        $ui.ReportButton.Add_Click({
            if (Test-Path -LiteralPath $Paths.Html) { Invoke-Item -LiteralPath $Paths.Html }
            else { Show-Message -Text 'There is no report yet. Click Scan first.' | Out-Null }
        })
        $ui.ViewBox.Add_SelectionChanged({ $ui.MarkAllBox.IsChecked = $false; Show-ResultView })
        $ui.FilterBox.Add_TextChanged({ Show-ResultView })
        $ui.MarkAllBox.Add_Click({
            $state = [bool]$ui.MarkAllBox.IsChecked
            if ($script:View) { foreach ($r in $script:View) { if ($r.CanMark) { $r.Marked = $state } } }
            Show-MarkedTotal
        })
        $ui.GroupByBox.Add_Click({ Show-Grouping; Show-ResultView })
        $ui.ResultsGrid.ContextMenu = Get-ResultsMenu
        $ui.ResultsGrid.Add_PreviewMouseRightButtonDown({
            # Right-clicking a row that is not selected selects just that row.
            $row = Find-RowFromSource -Source $args[1].OriginalSource
            if ($row -and -not $row.IsSelected) {
                $ui.ResultsGrid.SelectedItems.Clear()
                $row.IsSelected = $true
            }
        })
        $ui.ActivityGrid.Add_SelectionChanged({ Show-RestoreSelectedState })
        $ui.RestoreSelectedButton.Add_Click({
            $row = $ui.ActivityGrid.SelectedItem
            if (-not $row) { return }
            $log = Find-DeleteLog -Time $row.Time -Log $row.Log -Folder $Paths.AppDir
            if (-not $log) {
                Show-Message -Icon 'Warning' -Text ("The delete log of that run was not found, so the app cannot tell which folders to put back.`n`n" +
                    "You can still restore them by hand from the Recycle Bin.") | Out-Null
                return
            }
            Invoke-Restore -LogPath $log
        })
        $ui.UpdateButton.Add_Click({
            if ($script:UpdateUrl) { Start-Process -FilePath $script:UpdateUrl }
        })
        $ui.ResultsGrid.Add_MouseDoubleClick({
            $row = $ui.ResultsGrid.SelectedItem
            if ($row -and $row.FullPath -and (Test-Path -LiteralPath $row.FullPath)) {
                Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($row.FullPath)`""
            }
        })
        $ui.Tabs.Add_SelectionChanged({
            $e = $args[1]
            # Lists and boxes inside the tabs raise this event too: only react to the tabs.
            if ($e.OriginalSource -eq $ui.Tabs -and $ui.Tabs.SelectedItem -eq $ui.HistoryTab) { Show-HistoryView }
        })
        $ui.FreedChart.Add_SizeChanged({ if ($script:History) { Show-FreedChart -History $script:History } })
        $window.Add_KeyDown({
            $e = $args[1]
            if ($e.Key -eq 'F5' -and -not $script:IsBusy) { Invoke-Scan; $e.Handled = $true }
        })
        $window.Add_Closing({
            $e = $args[1]
            if ($script:IsBusy) {
                $answer = Show-Message -Icon 'Question' -Buttons 'YesNo' -Text 'A task is still running. Close the app anyway? The task keeps running in the background.'
                if ("$answer" -ne 'Yes') { $e.Cancel = $true }
            }
        })

        Import-ScanView
        if (-not $SelfTest) { Request-UpdateCheck }

        if ($SelfTest) {
            # Build everything without showing it, and check each part works.
            # Each part reports on its own, so a failure says where it happened.
            $problems = New-Object System.Collections.Generic.List[string]
            $checks = [ordered]@{
                'controls' = {
                    $missing = @($ControlNames | Where-Object { -not $ui[$_] })
                    if ($missing.Count -gt 0) { "main window is missing $($missing -join ', ')" }
                }
                'marking' = {
                    $sample = New-Object WinPkgScanApp.Row
                    $sample.FolderName = 'Sample.App_abc123def4567'; $sample.CanMark = $true; $sample.Category = 'Orphaned package'
                    $sample.Advice = 'Likely safe'; $sample.Publisher = 'Contoso'
                    $sample.add_PropertyChanged({ Show-MarkedTotal })
                    $script:Rows.Add($sample)
                    $sample.Marked = $true
                    Show-ResultView
                    if ($ui.MarkedText.Text -notmatch '^1 marked') { "marked text is '$($ui.MarkedText.Text)'" }
                }
                'likely safe view' = {
                    # The list may also hold your own last scan: only look at the samples.
                    $check = New-Object WinPkgScanApp.Row
                    $check.FolderName = 'Check.App_abc123def4567'; $check.CanMark = $true; $check.Category = 'Orphaned package'
                    $check.Advice = 'Check first'
                    $script:Rows.Add($check)
                    $ui.ViewBox.SelectedIndex = 3
                    $names = @(foreach ($r in $script:View) { $r.FolderName })
                    $ui.ViewBox.SelectedIndex = 0
                    if ($names -notcontains 'Sample.App_abc123def4567') { 'likely safe view hides a likely safe folder' }
                    if ($names -contains 'Check.App_abc123def4567') { 'likely safe view shows a check first folder' }
                }
                'group by publisher' = {
                    $ui.GroupByBox.IsChecked = $true; Show-Grouping
                    $groups = $script:View.GroupDescriptions.Count
                    $ui.GroupByBox.IsChecked = $false; Show-Grouping
                    if ($groups -ne 1 -or $script:View.GroupDescriptions.Count -ne 0) { "grouping gave $groups groups" }
                }
                'right-click menu' = {
                    $count = @($ui.ResultsGrid.ContextMenu.Items | Where-Object { $_ -is [System.Windows.Controls.MenuItem] }).Count
                    if ($count -ne 6) { "menu has $count items" }
                }
                'settings window' = {
                    $settings = Get-SettingsWindow
                    $missing = @($SettingsControlNames | Where-Object { -not $settings.Controls[$_] })
                    $result = $null
                    if ($missing.Count -gt 0) { $result = "settings window is missing $($missing -join ', ')" }
                    elseif ($settings.Controls.AdminBox.SelectedIndex -lt 0) { $result = 'no administrator checks choice' }
                    elseif ($settings.Controls.ScheduleBox.SelectedIndex -lt 0 -or $settings.Controls.DayBox.SelectedIndex -lt 0) { $result = 'no schedule choice' }
                    $settings.Window.Close()
                    $result
                }
                'themes' = {
                    foreach ($theme in 'Dark', 'Light') {
                        Show-Theme -Window $window -Name $theme
                        $want = (Get-ThemePalette -Name $theme).BgBrush
                        $got = $window.Resources['BgBrush'].Color.ToString()
                        if ($got -ne ('#FF' + $want.TrimStart('#'))) { "$theme theme: background is $got" }
                    }
                }
                'history' = {
                    $fakeHistory = [PSCustomObject]@{
                        Scans    = @([PSCustomObject]@{ Time = '2026-10-01 10:00'; Orphans = 3; OrphanMB = 120 })
                        Removals = @([PSCustomObject]@{ Time = '2026-10-01 10:05'; Folders = 2; FreedMB = 100; Mode = 'Recycled'; Log = 'x.csv' },
                                     [PSCustomObject]@{ Time = '2026-10-09 09:00'; Folders = 1; FreedMB = 50; Mode = 'Recycled' })
                        Restores = @([PSCustomObject]@{ Time = '2026-10-02 08:00'; Folders = 1; SizeMB = 20; Log = 'x.csv' })
                    }
                    Show-HistoryView -History $fakeHistory
                    Show-FreedChart -History $fakeHistory -Width 600 -Height 150
                    if ($ui.FreedChart.Children.Count -lt 4) { "chart has $($ui.FreedChart.Children.Count) shapes" }
                    if ($ui.HistFreedValue.Text -ne '130 MB') { "freed is '$($ui.HistFreedValue.Text)'" }
                    if (@($ui.ActivityGrid.ItemsSource).Count -ne 4) { "activity has $(@($ui.ActivityGrid.ItemsSource).Count) rows" }
                    $items = @($ui.ActivityGrid.ItemsSource)
                    for ($i = 0; $i -lt $items.Count; $i++) { if ($items[$i].CanRestore) { $ui.ActivityGrid.SelectedIndex = $i; break } }
                    Show-RestoreSelectedState
                    if (-not $ui.RestoreSelectedButton.IsEnabled) { 'restore selected stays disabled for a recycled delete' }
                }
                'progress' = {
                    Show-BusyState -Busy $true -Text 'Testing'
                    Show-Progress -Info (Get-ProgressInfo -Line 'PROGRESS 5/20 Contoso.App_abc123def4567')
                    $value = $ui.BusyBar.Value; $indeterminate = $ui.BusyBar.IsIndeterminate
                    Show-BusyState -Busy $false -Text 'Done.'
                    if ($indeterminate -or $value -ne 25) { "progress bar is at $value" }
                }
                'update offer' = {
                    Show-UpdateOffer -Version '99.0.0' -Url 'https://github.com/leaurix/WinPkgScan/releases'
                    $visible = "$($ui.UpdateButton.Visibility)"
                    $ui.UpdateButton.Visibility = 'Collapsed'
                    if ($visible -ne 'Visible') { 'update button not shown for a newer version' }
                }
            }
            foreach ($name in $checks.Keys) {
                try {
                    foreach ($problem in @(& $checks[$name])) { if ($problem) { $problems.Add("${name}: $problem") } }
                }
                catch {
                    $problems.Add("${name}: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))")
                }
            }

            if ($problems.Count -gt 0) { Write-Host "SELFTEST FAILED: $($problems -join '; ')"; exit 1 }
            Write-Host "SELFTEST OK: windows built ($($ControlNames.Count) + $($SettingsControlNames.Count) controls), $($checks.Count) checks passed"
            exit 0
        }

        [void]$window.ShowDialog()
    }
    catch {
        $message = "WinPkgScan app could not start: $($_.Exception.Message)"
        if ($SelfTest) { Write-Host "SELFTEST FAILED: $message"; exit 1 }
        try { [System.Windows.MessageBox]::Show($message, 'WinPkgScan', 'OK', 'Error') | Out-Null }
        catch { Write-Host $message; Read-Host 'Press Enter to exit' | Out-Null }
        exit 1
    }
}

# ------------------------------------------------------------
# Run the command
# ------------------------------------------------------------

$WpsCommands = [ordered]@{
    'scan'      = 'Invoke-ScanCommand'
    'delete'    = 'Invoke-DeleteCommand'
    'restore'   = 'Invoke-RestoreCommand'
    'schedule'  = 'Invoke-ScheduleCommand'
    'install'   = 'Invoke-InstallCommand'
    'uninstall' = 'Invoke-InstallCommand'
    'app'       = 'Invoke-AppCommand'
}

function Show-Usage {
    param([string]$Topic)
    $name = "$Topic".Trim().ToLowerInvariant()
    if ($name -and $WpsCommands.Contains($name)) {
        $text = Get-Help $WpsCommands[$name] -Full | Out-String -Width 120
        foreach ($key in $WpsCommands.Keys) { $text = $text.Replace($WpsCommands[$key], "WinPkgScan $key") }
        Write-Output $text
        return
    }
    @"
WinPkgScan $($ScriptVersion): finds leftover app folders and safely removes the ones you choose.

Usage: WinPkgScan [command] [options]

  (no command)   open the app
  scan           scan for leftover folders (read-only)
  delete         remove the folders marked in the CSV (Recycle Bin, checked again first)
  restore        put removed folders back from the Recycle Bin
  schedule       turn the scheduled scan on or off
  install        install with Start menu and desktop shortcuts
  uninstall      remove WinPkgScan again
  help <command> show every option of a command
  version        show the version

Examples:
  WinPkgScan scan -Csv -Html -Open
  WinPkgScan delete -WhatIf
  WinPkgScan schedule -Frequency Weekly -Day Sunday -Time 19:00
"@ | Write-Output
}

# The tests load the functions without running anything: . WinPkgScan.ps1 load
$WpsName = if ($Command) { $Command.Trim().ToLowerInvariant() } else { 'app' }
if ($WpsName -eq 'load') { return }
if ($WpsName -in 'version', '-version', '--version') { Write-Output "WinPkgScan $ScriptVersion"; exit 0 }
if ($WpsName -in 'help', '-help', '--help', '-?', '/?', '-h') { Show-Usage -Topic $(if ($args.Count) { "$($args[0])" }); exit 0 }
if (-not $WpsCommands.Contains($WpsName)) {
    Write-Host "Unknown command: $Command" -ForegroundColor Red
    Write-Host ""
    Show-Usage
    exit 2
}
try {
    $WpsParsed = ConvertTo-CommandArgument -Command $WpsName -Name $WpsCommands[$WpsName] -Arguments $args
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 2
}
$WpsNamed = $WpsParsed.Named
if ($WpsName -eq 'uninstall') { $WpsNamed['Uninstall'] = $true }
$WpsPositional = $WpsParsed.Positional
& $WpsCommands[$WpsName] @WpsPositional @WpsNamed
