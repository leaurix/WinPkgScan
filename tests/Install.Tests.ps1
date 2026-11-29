#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
    Pester tests for "WinPkgScan install" and "WinPkgScan uninstall"

    - Unit tests: run anywhere. Install into a test folder without shortcuts,
      update, uninstall, and the safety guards.
    - Integration tests (tag "Integration"): Windows only. Real shortcuts and
      a Settings > Apps entry, in test locations.

    Run:  Invoke-Pester ./tests
#>

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
}

BeforeAll {
    $script:RepoRoot      = Split-Path -Parent $PSScriptRoot
    $script:WinPkgScan    = Join-Path $RepoRoot 'src/WinPkgScan.ps1'
    $script:SavedLocalAppData = $env:LOCALAPPDATA

    function Invoke-Installer {
        param([hashtable]$Params = @{})
        $Params['NoPause'] = $true
        foreach ($k in 'NoShortcuts', 'NoUninstallEntry') {
            if (-not $Params.ContainsKey($k)) { $Params[$k] = $true }
        }
        # Join the lines ourselves: Out-String in Windows PowerShell 5.1 wraps long lines.
        $command = 'install'
        if ($Params['Uninstall']) { $command = 'uninstall'; $Params.Remove('Uninstall') }
        $out = (& $script:WinPkgScan $command @Params 6>&1 | ForEach-Object { "$_" }) -join "`n"
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
    }

    function Get-ListFromScript {
        # Reads the names in a list like $X = @( 'a' 'b' ) or the keys of
        # $X = [ordered]@{ 'a' = ... } from a script.
        param([string]$Path, [string]$Name)
        $text = Get-Content -LiteralPath $Path -Raw
        $hash = [regex]::Match($text, '(?s)\$' + $Name + ' = \[ordered\]@\{(.*?)\}')
        if ($hash.Success) {
            return @([regex]::Matches($hash.Groups[1].Value, "(?m)^\s*'([^']+)'\s*=") | ForEach-Object { $_.Groups[1].Value })
        }
        $body = [regex]::Match($text, '(?s)\$' + $Name + ' = @\((.*?)\)').Groups[1].Value
        return @([regex]::Matches($body, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    }
}

AfterAll {
    $env:LOCALAPPDATA = $script:SavedLocalAppData
}

Describe 'Install command' {

    It 'has help, with -WhatIf' {
        $help = & $WinPkgScan help install | Out-String
        $help | Should -Match 'Installs WinPkgScan'
        $help | Should -Match '-WhatIf'
    }

    It 'installs every file that ships in the release zip, and the .exe' {
        $installed = @(Get-ListFromScript -Path $WinPkgScan -Name 'AppFiles')
        $released  = @(Get-ListFromScript -Path (Join-Path $RepoRoot 'build/build.ps1') -Name 'ReleaseFiles') + 'WinPkgScan.exe'
        $released.Count | Should -BeGreaterThan 4
        foreach ($name in $released) { $installed | Should -Contain $name }
    }
}

Describe 'Installing and uninstalling (no shortcuts)' {

    BeforeEach {
        $env:LOCALAPPDATA = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:Target    = Join-Path $env:LOCALAPPDATA 'Programs-WinPkgScan'
        $script:DataDir   = Join-Path $env:LOCALAPPDATA 'WinPkgScan'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null
    }

    AfterEach {
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    It 'copies the files and marks the folder as an install' {
        $r = Invoke-Installer @{ InstallPath = $Target }
        $r.ExitCode | Should -Be 0
        foreach ($name in 'WinPkgScan.ps1', 'WinPkgScan.ico', 'README.md', 'LICENSE', 'WinPkgScan.install') {
            Join-Path $Target $name | Should -Exist
        }
        $r.Output | Should -Match 'is installed'
    }

    It 'changes nothing with -WhatIf' {
        $r = Invoke-Installer @{ InstallPath = $Target; WhatIf = $true }
        $r.ExitCode | Should -Be 0
        $Target | Should -Not -Exist
        $r.Output | Should -Match 'Preview only'
    }

    It 'moves an old exclude list to your own list, and removes the version 1 files, when updating' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        Set-Content -LiteralPath (Join-Path $Target 'WinPkgScan.exclude.txt') -Value @('# old list', 'Mine.*', 'Shared.*')
        $oldFiles = 'Run-Scan.bat', 'WinPkgScan.bat', 'Find-OrphanedAppxFolders.ps1', 'WinPkgScan-App.ps1', 'Install.ps1'
        foreach ($name in $oldFiles) { Set-Content -LiteralPath (Join-Path $Target $name) -Value '# old' }
        $mine = Join-Path $DataDir 'exclude.txt'
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
        Set-Content -LiteralPath $mine -Value @('# my list', 'Shared.*')
        $r = Invoke-Installer @{ InstallPath = $Target }
        $r.ExitCode | Should -Be 0
        Join-Path $Target 'WinPkgScan.exclude.txt' | Should -Not -Exist
        foreach ($name in $oldFiles) { Join-Path $Target $name | Should -Not -Exist }
        $lines = @(Get-Content -LiteralPath $mine | ForEach-Object { $_.Trim() })
        @($lines | Where-Object { $_ -eq 'Mine.*' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -eq 'Shared.*' }).Count | Should -Be 1
        $r.Output | Should -Match 'Moved 1 exclude pattern'
    }

    It 'adds a version 1 scheduled scan again for the new version, with the same day and time' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        $stub = -not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)
        if ($stub) { Set-Item -Path 'Function:\global:Get-ScheduledTask' -Value { [CmdletBinding()] param([string]$TaskName) } }
        try {
            $global:WpsTestOldTask = [pscustomobject]@{
                Description = 'WinPkgScan schedule: Weekly Friday 07:30. Scans and notifies.'
                Actions     = @([pscustomobject]@{ Execute = 'powershell.exe'; Arguments = "-File `"$(Join-Path $Target 'Find-OrphanedAppxFolders.ps1')`" -Notify" })
            }
            Mock Get-ScheduledTask { $global:WpsTestOldTask }
            Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
            $r = Invoke-Installer @{ InstallPath = $Target }
            $r.ExitCode | Should -Be 0 -Because $r.Output
            Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
                "$ArgumentList" -match 'WinPkgScan\.ps1"? schedule -Frequency Weekly -Day Friday -Time 07:30'
            }
            $r.Output | Should -Match 'Updated the scheduled scan'

            $global:WpsTestOldTask.Actions[0].Arguments = "-File `"$(Join-Path $Target 'WinPkgScan.ps1')`" scan -Notify"
            Invoke-Installer @{ InstallPath = $Target } | Out-Null
            Should -Invoke Start-Process -Times 1 -Exactly -Because 'a scheduled scan of version 2 is left as it is'
        }
        finally {
            if ($stub) { Remove-Item -Path 'Function:\global:Get-ScheduledTask' -ErrorAction SilentlyContinue }
            Remove-Variable -Name WpsTestOldTask -Scope Global -ErrorAction SilentlyContinue
        }
    }

    It 'refuses a folder that already has other files in it' {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Target 'other.txt') -Value 'x'
        $r = Invoke-Installer @{ InstallPath = $Target }
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'already has other files'
        Join-Path $Target 'WinPkgScan.ps1' | Should -Not -Exist
    }

    It 'uninstalls the files and the folder, and keeps your history and settings' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $DataDir 'history.json') -Value '{}'
        $r = Invoke-Installer @{ InstallPath = $Target; Uninstall = $true }
        $r.ExitCode | Should -Be 0
        $Target | Should -Not -Exist
        Join-Path $DataDir 'history.json' | Should -Exist
        $r.Output | Should -Match 'Kept your history and settings'
    }

    It 'leaves your own files in the folder when uninstalling' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        Set-Content -LiteralPath (Join-Path $Target 'notes.txt') -Value 'mine'
        $r = Invoke-Installer @{ InstallPath = $Target; Uninstall = $true }
        $r.ExitCode | Should -Be 0
        Join-Path $Target 'notes.txt' | Should -Exist
        Join-Path $Target 'WinPkgScan.ps1' | Should -Not -Exist
        Join-Path $Target 'WinPkgScan.install' | Should -Not -Exist
    }

    It 'removes your history and settings with -RemoveData' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $DataDir 'settings.json') -Value '{}'
        (Invoke-Installer @{ InstallPath = $Target; Uninstall = $true; RemoveData = $true }).ExitCode | Should -Be 0
        $DataDir | Should -Not -Exist
    }

    It 'refuses to uninstall from a folder it did not install' {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Target 'WinPkgScan.ps1') -Value '# not ours'
        $r = Invoke-Installer @{ InstallPath = $Target; Uninstall = $true }
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'not a WinPkgScan install folder'
        Join-Path $Target 'WinPkgScan.ps1' | Should -Exist
    }

    It 'removes nothing with -Uninstall -WhatIf' {
        Invoke-Installer @{ InstallPath = $Target } | Out-Null
        (Invoke-Installer @{ InstallPath = $Target; Uninstall = $true; WhatIf = $true }).ExitCode | Should -Be 0
        Join-Path $Target 'WinPkgScan.ps1' | Should -Exist
    }
}

Describe 'Installing on Windows: shortcuts and the Settings entry' -Tag 'Integration' -Skip:(-not $OnWindows) {

    BeforeAll {
        $env:LOCALAPPDATA   = Join-Path $TestDrive 'winlocal'
        $script:Target      = Join-Path $env:LOCALAPPDATA 'Programs\WinPkgScan'
        $script:StartMenu   = Join-Path $TestDrive 'StartMenu'
        $script:Desktop     = Join-Path $TestDrive 'Desktop'
        $script:Key         = "HKCU:\Software\WinPkgScanTests\$([guid]::NewGuid().ToString('N'))"
        $script:Common      = @{
            InstallPath = $Target; StartMenuPath = $StartMenu; DesktopPath = $Desktop
            UninstallKey = $Key; NoShortcuts = $false; NoUninstallEntry = $false
        }
        $script:Result = Invoke-Installer $Common.Clone()
        $script:Shell  = New-Object -ComObject WScript.Shell
    }

    AfterAll {
        Remove-Item -LiteralPath 'HKCU:\Software\WinPkgScanTests' -Recurse -Force -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    It 'installs' {
        $Result.ExitCode | Should -Be 0 -Because $Result.Output
    }

    It 'adds Start menu and desktop shortcuts that start the app' {
        foreach ($link in (Join-Path $StartMenu 'WinPkgScan.lnk'), (Join-Path $Desktop 'WinPkgScan.lnk')) {
            $link | Should -Exist
            $s = $Shell.CreateShortcut($link)
            $s.TargetPath | Should -BeLike '*powershell.exe'
            $s.Arguments  | Should -Match '-STA'
            $s.Arguments  | Should -Match ([regex]::Escape((Join-Path $Target 'WinPkgScan.ps1')))
            $s.Arguments  | Should -Match ' app$'
            $s.IconLocation | Should -BeLike '*WinPkgScan.ico*'
        }
    }

    It 'adds an entry to Settings > Apps' {
        $entry = Get-ItemProperty -LiteralPath $Key
        $entry.DisplayName    | Should -Be 'WinPkgScan'
        $entry.DisplayVersion | Should -Match '^\d+\.\d+\.\d+$'
        $entry.UninstallString | Should -Match 'WinPkgScan\.ps1"? uninstall$'
        $entry.InstallLocation | Should -Be $Target
    }

    It 'adds only the Start menu shortcut with -NoDesktopShortcut' {
        Remove-Item -LiteralPath (Join-Path $Desktop 'WinPkgScan.lnk') -Force
        $p = $Common.Clone(); $p['NoDesktopShortcut'] = $true
        (Invoke-Installer $p).ExitCode | Should -Be 0
        Join-Path $Desktop 'WinPkgScan.lnk' | Should -Not -Exist
        Join-Path $StartMenu 'WinPkgScan.lnk' | Should -Exist
    }

    It 'removes the files, shortcuts and entry when uninstalling' {
        $p = $Common.Clone(); $p['Uninstall'] = $true
        $r = Invoke-Installer $p
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Join-Path $StartMenu 'WinPkgScan.lnk' | Should -Not -Exist
        Test-Path -LiteralPath $Key | Should -BeFalse
        $Target | Should -Not -Exist
    }
}
