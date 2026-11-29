#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
    Pester tests for "WinPkgScan restore" and the command line

    - Unit tests: run anywhere. Finding and reading the delete log, and the
      commands of WinPkgScan.ps1.
    - Integration tests (tag "Integration"): Windows only. A real round trip
      through the Recycle Bin, and WinPkgScan.exe when out/WinPkgScan.exe
      was built (build/build.ps1 -Task Exe).

    Run:  Invoke-Pester ./tests
#>

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
    $script:HasExe    = $OnWindows -and (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'out/WinPkgScan.exe'))
}

BeforeAll {
    $script:RepoRoot    = Split-Path -Parent $PSScriptRoot
    $script:WinPkgScan  = Join-Path $RepoRoot 'src/WinPkgScan.ps1'
    $script:SavedLocalAppData = $env:LOCALAPPDATA

    $script:EmptyExclude = Join-Path $TestDrive 'empty.exclude.txt'
    Set-Content -LiteralPath $script:EmptyExclude -Value ''

    function New-PackageFolder {
        param([string]$Name)
        $dir = Join-Path $script:PackagesDir $Name
        $sub = Join-Path $dir 'LocalState'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sub 'settings.dat') -Value 'keep me'
        foreach ($p in (Join-Path $sub 'settings.dat'), $sub, $dir) {
            (Get-Item -LiteralPath $p).LastWriteTime = [datetime]'2024-03-15'
        }
        return $dir
    }

    function New-DeleteLog {
        param([string]$Folder, [object[]]$Rows, [string]$Stamp = '20261008-100000')
        $path = Join-Path $Folder "WinPkgScan-DeleteLog-$Stamp.csv"
        $Rows | ForEach-Object {
            [pscustomobject]@{
                Time = '2026-10-08 10:00:00'; Action = $_.Action; FolderName = $_.Name
                SizeMB = '0'; FullPath = (Join-Path $script:PackagesDir $_.Name); Reason = ''
            }
        } | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
        return $path
    }

    function Invoke-Restore {
        param([hashtable]$Params = @{})
        $Params['NoPause'] = $true
        if (-not $Params.ContainsKey('NoHistory')) { $Params['NoHistory'] = $true }
        # Join the lines ourselves: Out-String in Windows PowerShell 5.1 wraps
        # long lines at the console width, which would split long paths.
        $out  = (& $script:WinPkgScan restore @Params 6>&1 | ForEach-Object { "$_" }) -join "`n"
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
    }
}

AfterAll {
    $env:LOCALAPPDATA = $script:SavedLocalAppData
}

Describe 'Restore command' {

    It 'has help, with -WhatIf' {
        $help = & $WinPkgScan help restore | Out-String
        $help | Should -Match 'Recycle Bin'
        $help | Should -Match '-WhatIf'
    }
}

Describe 'Restore: finding and reading the log' {

    BeforeEach {
        $env:LOCALAPPDATA   = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:PackagesDir = Join-Path $env:LOCALAPPDATA 'Packages'
        $script:LogDir      = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $PackagesDir, $LogDir -Force | Out-Null
    }

    It 'exits 1 when no delete log is found' {
        $r = Invoke-Restore @{ SearchFolder = @($LogDir) }
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'No delete log was found'
    }

    It 'uses the newest delete log' {
        $old = New-DeleteLog -Folder $LogDir -Stamp '20261001-100000' -Rows @(@{ Action = 'Recycled'; Name = 'Old.App_abc123def4567' })
        (Get-Item -LiteralPath $old).LastWriteTime = (Get-Date).AddDays(-2)
        $new = New-DeleteLog -Folder $LogDir -Stamp '20261008-100000' -Rows @(@{ Action = 'Deleted'; Name = 'New.App_abc123def4567' })
        $r = Invoke-Restore @{ SearchFolder = @($LogDir) }
        $r.Output | Should -Match ([regex]::Escape($new))
    }

    It 'has nothing to restore when every folder was deleted permanently' {
        New-DeleteLog -Folder $LogDir -Rows @(@{ Action = 'Deleted'; Name = 'Gone.App_abc123def4567' }) | Out-Null
        $r = Invoke-Restore @{ SearchFolder = @($LogDir) }
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'cannot be restored\): 1'
        $r.Output | Should -Match 'Nothing to restore'
    }

    It 'ignores skipped, failed and WhatIf rows' {
        New-DeleteLog -Folder $LogDir -Rows @(
            @{ Action = 'Skipped'; Name = 'A.App_abc123def4567' },
            @{ Action = 'WhatIf';  Name = 'B.App_abc123def4567' },
            @{ Action = 'Failed';  Name = 'C.App_abc123def4567' }) | Out-Null
        (Invoke-Restore @{ SearchFolder = @($LogDir) }).Output | Should -Match 'Nothing to restore'
    }

    It 'only restores names matching -Name' {
        New-DeleteLog -Folder $LogDir -Rows @(@{ Action = 'Recycled'; Name = 'Contoso.App_abc123def4567' }) | Out-Null
        $r = Invoke-Restore @{ SearchFolder = @($LogDir); Name = @('Fabrikam.*') }
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'Nothing to restore'
    }

    It 'exits 1 for a CSV that is not a delete log' {
        $path = Join-Path $LogDir 'WinPkgScan-DeleteLog-20261008-100000.csv'
        Set-Content -LiteralPath $path -Value @('"Delete","FolderName","FullPath"', '"Yes","x","y"')
        $r = Invoke-Restore @{ LogPath = $path }
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'not a WinPkgScan delete log'
    }
}

Describe 'Restore on Windows: Recycle Bin round trip' -Tag 'Integration' -Skip:(-not $OnWindows) {

    BeforeEach {
        $env:LOCALAPPDATA   = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:PackagesDir = Join-Path $env:LOCALAPPDATA 'Packages'
        $script:WorkDir     = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $PackagesDir, $WorkDir -Force | Out-Null

        # Recycle a test folder with the real remover.
        $script:Name = 'RoundTrip.App_abc123def4567'
        $script:Dir  = New-PackageFolder -Name $Name
        $csv = Join-Path $WorkDir 'scan.csv'
        [pscustomobject]@{ Delete = 'Yes'; FolderName = $Name; FullPath = $Dir } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
        $script:Log = Join-Path $WorkDir 'WinPkgScan-DeleteLog-20261008-100000.csv'
        & $WinPkgScan delete -CsvPath $csv -LogPath $Log -Force -NoPause -ExcludeFile $EmptyExclude -AdminChecks Off -NoHistory 6>&1 | Out-Null
    }

    AfterEach {
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    It 'recycles the folder first' {
        $Dir | Should -Not -Exist
        (Import-Csv -LiteralPath $Log).Action | Should -Be 'Recycled'
    }

    It 'restores nothing with -WhatIf' {
        $r = Invoke-Restore @{ LogPath = $Log; WhatIf = $true }
        $r.ExitCode | Should -Be 0
        $Dir | Should -Not -Exist
        Invoke-Restore @{ LogPath = $Log } | Out-Null
    }

    It 'puts the folder and its files back, and records it in the history' {
        $r = Invoke-Restore @{ LogPath = $Log; NoHistory = $false }
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'Restored: 1'
        Join-Path $Dir 'LocalState\settings.dat' | Should -Exist
        $h = Get-Content -LiteralPath (Join-Path (Join-Path $env:LOCALAPPDATA 'WinPkgScan') 'history.json') -Raw | ConvertFrom-Json
        @($h.Restores).Count | Should -Be 1
        @($h.Restores)[0].Folders | Should -Be 1
    }

    It 'skips a folder when something already exists at the path' {
        New-Item -ItemType Directory -Path $Dir | Out-Null
        $r = Invoke-Restore @{ LogPath = $Log }
        $r.Output | Should -Match 'already exists'
        Remove-Item -LiteralPath $Dir -Recurse -Force
        Invoke-Restore @{ LogPath = $Log } | Out-Null
    }
}

Describe 'WinPkgScan commands' {

    It 'rejects an unknown command with exit code 2' {
        & $WinPkgScan bogus 6>&1 | Out-Null
        $LASTEXITCODE | Should -Be 2
    }

    It 'prints its version with "version"' {
        (& $WinPkgScan version | Out-String) | Should -Match 'WinPkgScan \d+\.\d+\.\d+'
    }

    It 'reads options the way WinPkgScan.exe passes them' {
        # PS2EXE runs the script in its own runspace and passes each switch
        # as a parameter with no value, which arrives as "-Csv", $true.
        $saved = $env:LOCALAPPDATA
        $rs = [runspacefactory]::CreateRunspace()
        try {
            $env:LOCALAPPDATA = Join-Path $TestDrive 'exe-style'
            New-Item -ItemType Directory -Path (Join-Path $env:LOCALAPPDATA 'Packages/Contoso.Old_abc123def4567') -Force | Out-Null
            $exclude = Join-Path $TestDrive 'exe-style-exclude.txt'
            Set-Content -LiteralPath $exclude -Value '# none'
            $report = Join-Path $TestDrive 'exe-style.txt'
            $rs.Open()
            $ps = [powershell]::Create()
            $ps.Runspace = $rs
            [void]$ps.AddScript('function global:Get-AppxPackage { param($PackageTypeFilter) [pscustomobject]@{ PackageFamilyName = ''Microsoft.WindowsStore_8wekyb3d8bbwe'' } }')
            [void]$ps.Invoke()
            $ps.Commands.Clear()
            [void]$ps.AddScript((Get-Content -LiteralPath $WinPkgScan -Raw)).AddArgument('scan')
            foreach ($name in 'Csv', 'Html', 'NoPause', 'NoHistory') { [void]$ps.AddParameter($name) }
            [void]$ps.AddParameter('ExcludeFile', $exclude).AddParameter('ReportPath', $report)
            [void]$ps.Invoke()
            @($ps.Streams.Error) | Should -BeNullOrEmpty
            [System.IO.Path]::ChangeExtension($report, '.csv') | Should -Exist
            [System.IO.Path]::ChangeExtension($report, '.html') | Should -Exist
            @(Import-Csv -LiteralPath ([System.IO.Path]::ChangeExtension($report, '.csv'))).FolderName | Should -Contain 'Contoso.Old_abc123def4567'
        }
        finally {
            $rs.Dispose()
            $env:LOCALAPPDATA = $saved
        }
    }

    It 'lists the commands with "help"' {
        $help = & $WinPkgScan help | Out-String
        foreach ($name in 'scan', 'delete', 'restore', 'schedule', 'install', 'uninstall', 'help', 'version') {
            $help | Should -Match "(?m)^\s+$name\s"
        }
    }
}

Describe 'WinPkgScan.exe' -Tag 'Integration' -Skip:(-not $HasExe) {

    BeforeAll {
        $script:Exe = Join-Path (Split-Path -Parent $PSScriptRoot) 'out/WinPkgScan.exe'
    }

    It 'rejects an unknown command with exit code 2' {
        & $Exe bogus | Out-Null
        $LASTEXITCODE | Should -Be 2
    }

    It 'prints the same version as the script' {
        $version = [regex]::Match((& $WinPkgScan version | Out-String), '\d+\.\d+\.\d+').Value
        (& $Exe version | Out-String) | Should -Match ([regex]::Escape("WinPkgScan $version"))
    }

    It 'scans with "scan"' {
        $report = Join-Path $TestDrive 'exe-scan.txt'
        & $Exe scan -Csv -Html -NoPause -NoHistory -ReportPath $report | Out-Null
        $LASTEXITCODE | Should -Be 0
        [System.IO.Path]::ChangeExtension($report, '.csv') | Should -Exist
        [System.IO.Path]::ChangeExtension($report, '.html') | Should -Exist
    }
}
