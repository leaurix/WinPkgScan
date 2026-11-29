#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
    Pester tests for the PowerShell Gallery module (module/WinPkgScan.psd1
    and module/WinPkgScan.psm1).

    The module is assembled in TestDrive the same way build/build.ps1 does
    it: the two module files, plus the FileList in the manifest copied from
    src, assets and the repo root. Runs anywhere.

    Run:  Invoke-Pester ./tests
#>

BeforeAll {
    $script:RepoRoot     = Split-Path -Parent $PSScriptRoot
    $script:ModuleSource = Join-Path $RepoRoot 'module'
    $script:Manifest     = Import-PowerShellDataFile -LiteralPath (Join-Path $ModuleSource 'WinPkgScan.psd1')

    $script:ModuleDir = Join-Path $TestDrive 'WinPkgScan'
    New-Item -ItemType Directory -Path $ModuleDir -Force | Out-Null
    foreach ($name in $Manifest.FileList) {
        foreach ($dir in $ModuleSource, (Join-Path $RepoRoot 'src'), (Join-Path $RepoRoot 'assets'), $RepoRoot) {
            $from = Join-Path $dir $name
            if (Test-Path -LiteralPath $from -PathType Leaf) {
                Copy-Item -LiteralPath $from -Destination (Join-Path $ModuleDir $name)
                break
            }
        }
    }
    $script:ManifestPath = Join-Path $ModuleDir 'WinPkgScan.psd1'
}

AfterAll {
    Remove-Module WinPkgScan -Force -ErrorAction SilentlyContinue
}

Describe 'PowerShell Gallery module' {

    It 'has the same version as WinPkgScan.ps1' {
        $script = [regex]::Match((Get-Content -LiteralPath (Join-Path $RepoRoot 'src/WinPkgScan.ps1') -Raw),
            '\$ScriptVersion\s*=\s*"(\d+\.\d+\.\d+)"').Groups[1].Value
        $Manifest.ModuleVersion | Should -Be $script
    }

    It 'only lists files that exist in the repo' {
        foreach ($name in $Manifest.FileList) { Join-Path $ModuleDir $name | Should -Exist }
    }

    It 'has a valid manifest' {
        $m = Test-ModuleManifest -Path $ManifestPath -ErrorAction Stop
        "$($m.Version)" | Should -Be $Manifest.ModuleVersion
        $Manifest.PrivateData.PSData.ProjectUri | Should -Match '^https://github\.com/'
        $Manifest.Description.Length | Should -BeGreaterThan 40
    }

    Context 'imported' {

        BeforeAll {
            $script:Mod = Import-Module $ManifestPath -Force -PassThru
        }

        AfterAll {
            Remove-Module WinPkgScan -Force -ErrorAction SilentlyContinue
        }

        It 'exports Invoke-WinPkgScan and its alias WinPkgScan, as the manifest lists' {
            @($Mod.ExportedFunctions.Keys) | Should -Be @('Invoke-WinPkgScan')
            @($Mod.ExportedAliases.Keys) | Should -Be @('WinPkgScan')
            (@($Mod.ExportedFunctions.Keys | Sort-Object) -join ',') | Should -Be (@($Manifest.FunctionsToExport | Sort-Object) -join ',')
            (@($Mod.ExportedAliases.Keys | Sort-Object) -join ',') | Should -Be (@($Manifest.AliasesToExport | Sort-Object) -join ',')
        }

        It 'has help' {
            (Get-Help Invoke-WinPkgScan).Synopsis | Should -Match 'Runs WinPkgScan'
        }

        It 'runs the commands of WinPkgScan.ps1' {
            (WinPkgScan version | Out-String) | Should -Match ([regex]::Escape("WinPkgScan $($Manifest.ModuleVersion)"))
            (WinPkgScan help scan | Out-String) | Should -Match 'leftover folders'
        }

        It 'runs the script from the module folder, and its exit code does not end the session' {
            $env:SavedLocal = $env:LOCALAPPDATA
            try {
                $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
                $target = Join-Path $TestDrive 'installed'
                WinPkgScan install -InstallPath $target -NoShortcuts -NoUninstallEntry -NoPause 6>&1 | Out-Null
                $LASTEXITCODE | Should -Be 0
                Join-Path $target 'WinPkgScan.ps1' | Should -Exist
                Join-Path $target 'WinPkgScan.ico' | Should -Exist
                WinPkgScan uninstall -InstallPath (Join-Path $TestDrive 'not-installed') -NoShortcuts -NoUninstallEntry -NoPause 6>&1 | Out-Null
                $LASTEXITCODE | Should -Be 0
                $foreign = Join-Path $TestDrive 'foreign'
                New-Item -ItemType Directory -Path $foreign -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $foreign 'a.txt') -Value 'x'
                Invoke-WinPkgScan uninstall -InstallPath $foreign -NoShortcuts -NoUninstallEntry -NoPause 6>&1 | Out-Null
                $LASTEXITCODE | Should -Be 1
                Join-Path $foreign 'a.txt' | Should -Exist
            }
            finally {
                $env:LOCALAPPDATA = $env:SavedLocal
                Remove-Item Env:\SavedLocal -ErrorAction SilentlyContinue
            }
        }
    }
}
