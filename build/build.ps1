<#
.SYNOPSIS
    Lint, tests, the WinPkgScan.exe build and the release package. Used
    locally and by CI.

.PARAMETER Task
    All (default: Lint + Test), Lint, Test, Exe or Package.
    - Exe builds out/WinPkgScan.exe from src/WinPkgScan.ps1 (Windows, needs
      the ps2exe module).
    - Package builds the release zip, its checksum, the release notes and
      the PowerShell Gallery module. It includes WinPkgScan.exe when it can
      be built, and fails without it when -RequireExe is given.

.PARAMETER Tag
    Package only. The release tag, e.g. v2.0.0. The build fails if it does
    not match the version in src/WinPkgScan.ps1.

.PARAMETER RequireExe
    Package only. Fail if WinPkgScan.exe cannot be built. Used by the
    Release workflow.

.EXAMPLE
    ./build/build.ps1

.EXAMPLE
    ./build/build.ps1 -Task Package -Tag v2.0.0

.NOTES
    Install the tools once:
    Install-Module PSScriptAnalyzer, Pester, ps2exe -Scope CurrentUser -Force -SkipPublisherCheck
#>

[CmdletBinding()]
param(
    [ValidateSet('All', 'Lint', 'Test', 'Exe', 'Package')]
    [string]$Task = 'All',

    [string]$Tag,

    [switch]$RequireExe
)

$ErrorActionPreference = 'Stop'
$Root      = Split-Path -Parent $PSScriptRoot
$OutDir    = Join-Path $Root 'out'
$Script    = Join-Path $Root 'src/WinPkgScan.ps1'
$Icon      = Join-Path $Root 'assets/WinPkgScan.ico'
$ModuleDir = Join-Path $Root 'module'
$Failed    = $false

# Files in the release zip: published name = source path.
$ReleaseFiles = [ordered]@{
    'WinPkgScan.ps1' = 'src/WinPkgScan.ps1'
    'WinPkgScan.ico' = 'assets/WinPkgScan.ico'
    'README.md'      = 'README.md'
    'LICENSE'        = 'LICENSE'
}

# PowerShell files must keep CRLF line endings for Windows PowerShell.
$CrlfFiles = @(
    'src/WinPkgScan.ps1'
    'src/web-install.ps1'
    'module/WinPkgScan.psd1'
    'module/WinPkgScan.psm1'
    'build/build.ps1'
)

$LintFiles = @(
    'src/WinPkgScan.ps1'
    'src/web-install.ps1'
    'module/WinPkgScan.psm1'
    'module/WinPkgScan.psd1'
    'build/build.ps1'
)

function Invoke-Lint {
    Write-Host ""
    Write-Host "== Lint (PSScriptAnalyzer)" -ForegroundColor Cyan
    Import-Module PSScriptAnalyzer -ErrorAction Stop
    $settings = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
    $findings = @(foreach ($file in $LintFiles) {
        Invoke-ScriptAnalyzer -Path (Join-Path $Root $file) -Settings $settings
    })
    if ($findings.Count -gt 0) {
        $findings |
            Format-Table @{ Name = 'File'; Expression = { Split-Path $_.ScriptPath -Leaf } }, Line, Severity, RuleName, Message -AutoSize -Wrap |
            Out-String -Width 250 |
            Write-Host
        Write-Host "Lint failed: $($findings.Count) finding(s)." -ForegroundColor Red
        return $false
    }
    Write-Host "Lint passed: no findings." -ForegroundColor Green
    return $true
}

function Invoke-Test {
    Write-Host ""
    Write-Host "== Tests (Pester)" -ForegroundColor Cyan
    Import-Module Pester -MinimumVersion 5.5.0 -ErrorAction Stop
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

    $config = New-PesterConfiguration
    $config.Run.Path                = Join-Path $Root 'tests'
    $config.Run.PassThru            = $true
    $config.Output.Verbosity        = 'Detailed'
    $config.TestResult.Enabled      = $true
    $config.TestResult.OutputFormat = 'NUnitXml'
    $config.TestResult.OutputPath   = Join-Path $OutDir 'testResults.xml'
    $result = Invoke-Pester -Configuration $config

    # On GitHub Actions, show each failure as an annotation on the pull request.
    if ($env:GITHUB_ACTIONS -eq 'true') {
        foreach ($test in @($result.Failed)) {
            $message = ($test.ErrorRecord | ForEach-Object { $_.Exception.Message }) -join ' | '
            if ($message.Length -gt 900) { $message = $message.Substring(0, 900) + '...' }
            $title   = ($test.ExpandedPath -replace '[:,]', ' ')
            $message = $message.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
            Write-Host "::error title=$title::$message"
        }
    }
    if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') {
        Write-Host "Tests failed." -ForegroundColor Red
        return $false
    }
    Write-Host "Tests passed." -ForegroundColor Green
    return $true
}

function Get-ScriptVersion {
    $match = [regex]::Match((Get-Content -LiteralPath $Script -Raw), '\$ScriptVersion\s*=\s*"(\d+\.\d+\.\d+)"')
    if (-not $match.Success) { throw 'Could not find $ScriptVersion in src/WinPkgScan.ps1.' }
    return $match.Groups[1].Value
}

function Get-ReleaseNote {
    param([string]$Version)
    $lines   = @(Get-Content -LiteralPath (Join-Path $Root 'CHANGELOG.md'))
    $heading = '## [' + $Version + ']'
    $start   = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].StartsWith($heading)) { $start = $i + 1; break }
    }
    if ($start -lt 0) { throw "CHANGELOG.md has no section for $Version. Add '## [$Version] - <date>' before releasing." }
    $end = $lines.Count
    for ($i = $start; $i -lt $lines.Count; $i++) {
        if ($lines[$i].StartsWith('## [')) { $end = $i; break }
    }
    $body = if ($end -gt $start) { ($lines[$start..($end - 1)] -join "`n").Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($body)) { throw "The CHANGELOG.md section for $Version is empty." }
    return $body
}

function Test-CrlfLineEnding {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 10 -and ($i -eq 0 -or $bytes[$i - 1] -ne 13)) { return $false }
    }
    return $true
}

function Invoke-ExeBuild {
    # Builds out/WinPkgScan.exe with ps2exe. Returns its path, or $null.
    param([string]$Version)
    Write-Host ""
    Write-Host "== WinPkgScan.exe (ps2exe)" -ForegroundColor Cyan
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        Write-Host "Skipped: WinPkgScan.exe can only be built on Windows." -ForegroundColor Yellow
        return $null
    }
    if (-not (Get-Module -ListAvailable -Name ps2exe)) {
        Write-Host "Skipped: the ps2exe module is not installed (Install-Module ps2exe -Scope CurrentUser)." -ForegroundColor Yellow
        return $null
    }
    Import-Module ps2exe -ErrorAction Stop
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $exe = Join-Path $OutDir 'WinPkgScan.exe'
    Remove-Item -LiteralPath $exe -ErrorAction SilentlyContinue
    Invoke-ps2exe -inputFile $Script -outputFile $exe -iconFile $Icon -STA `
        -title 'WinPkgScan' -description 'Finds and safely removes leftover app folders' `
        -product 'WinPkgScan' -copyright '(c) 2026 Louis Yvan Alcayde. MIT License.' `
        -version "$Version.0" | Out-Null
    if (-not (Test-Path -LiteralPath $exe)) { throw 'ps2exe did not create WinPkgScan.exe.' }
    $answer = (& $exe version 2>&1 | Out-String).Trim()
    if ($answer -notmatch [regex]::Escape("WinPkgScan $Version")) { throw "WinPkgScan.exe version answered '$answer'." }
    Write-Host "Built: out/WinPkgScan.exe ($answer)" -ForegroundColor Green
    return $exe
}

function Invoke-ModuleBuild {
    # Assembles the module in out/module/WinPkgScan and checks its manifest.
    param([string]$Version)
    $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $ModuleDir 'WinPkgScan.psd1')
    if ($manifest.ModuleVersion -ne $Version) {
        throw "module/WinPkgScan.psd1 has ModuleVersion $($manifest.ModuleVersion), not $Version."
    }
    $target = Join-Path (Join-Path $OutDir 'module') 'WinPkgScan'
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $sources = @{ 'WinPkgScan.ps1' = $Script; 'WinPkgScan.ico' = $Icon }
    foreach ($name in $manifest.FileList) {
        $from = if ($sources.ContainsKey($name)) { $sources[$name] } else { Join-Path $ModuleDir $name }
        if (-not (Test-Path -LiteralPath $from)) { $from = Join-Path $Root $name }
        if (-not (Test-Path -LiteralPath $from)) { throw "Missing module file: $name" }
        Copy-Item -LiteralPath $from -Destination (Join-Path $target $name)
    }
    $checked = Test-ModuleManifest -Path (Join-Path $target 'WinPkgScan.psd1') -ErrorAction Stop
    if ("$($checked.Version)" -ne $Version) { throw "The module manifest reports version $($checked.Version)." }
    return $target
}

function Invoke-Package {
    param([string]$ReleaseTag, [switch]$NeedExe)
    Write-Host ""
    Write-Host "== Package (release zip)" -ForegroundColor Cyan

    $version = Get-ScriptVersion
    Write-Host "Version: $version"
    if ($ReleaseTag -and $ReleaseTag -ne "v$version") {
        Write-Host "Tag '$ReleaseTag' does not match the version 'v$version' in src/WinPkgScan.ps1." -ForegroundColor Red
        return $false
    }
    $notes = Get-ReleaseNote -Version $version
    foreach ($file in $CrlfFiles) {
        if (-not (Test-CrlfLineEnding -Path (Join-Path $Root $file))) {
            Write-Host "$file does not have CRLF line endings. Check .gitattributes." -ForegroundColor Red
            return $false
        }
    }

    $exe = Invoke-ExeBuild -Version $version
    if (-not $exe -and $NeedExe) {
        Write-Host "WinPkgScan.exe is required but could not be built." -ForegroundColor Red
        return $false
    }

    # Lay the release out in out/release, then zip it.
    $stage = Join-Path $OutDir 'release'
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    foreach ($name in $ReleaseFiles.Keys) {
        Copy-Item -LiteralPath (Join-Path $Root $ReleaseFiles[$name]) -Destination (Join-Path $stage $name)
    }
    if ($exe) { Copy-Item -LiteralPath $exe -Destination (Join-Path $stage 'WinPkgScan.exe') }

    $zipName  = "WinPkgScan-v$version.zip"
    $zipPath  = Join-Path $OutDir $zipName
    $hashPath = "$zipPath.sha256"
    $notePath = Join-Path $OutDir 'release-notes.md'
    Remove-Item -LiteralPath $zipPath, $hashPath, $notePath -ErrorAction SilentlyContinue
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zipPath -CompressionLevel Optimal

    $module = Invoke-ModuleBuild -Version $version
    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText($hashPath, "$hash  $zipName`n")

    $releaseNotes = @(
        $notes
        ''
        '### Download'
        "Download ``$zipName``, right-click it > Properties > Unblock, and extract it. Then double-click ``WinPkgScan.exe``."
        ''
        'To install it with Start menu and desktop shortcuts, run `WinPkgScan.exe install`, or in PowerShell:'
        ''
        '```powershell'
        'irm https://raw.githubusercontent.com/leaurix/WinPkgScan/main/src/web-install.ps1 | iex'
        '```'
        ''
        'PowerShell Gallery: `Install-Module WinPkgScan -Scope CurrentUser`'
        ''
        "SHA256: ``$hash``"
    ) -join "`n"
    [System.IO.File]::WriteAllText($notePath, $releaseNotes + "`n")

    if ($env:GITHUB_OUTPUT) {
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "version=$version"
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "zip=out/$zipName"
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "module=out/module/WinPkgScan"
    }
    Write-Host "Created: out/$zipName ($(@(Get-ChildItem -LiteralPath $stage).Name -join ', '))"
    Write-Host "Created: out/$zipName.sha256"
    Write-Host "Created: out/release-notes.md"
    Write-Host "Created: $($module.Substring($Root.Length + 1))"
    Write-Host "Package passed." -ForegroundColor Green
    return $true
}

try {
    if ($Task -in 'All', 'Lint') { if (-not (Invoke-Lint)) { $Failed = $true } }
    if ($Task -in 'All', 'Test') { if (-not (Invoke-Test)) { $Failed = $true } }
    if ($Task -eq 'Exe') { if (-not (Invoke-ExeBuild -Version (Get-ScriptVersion))) { $Failed = $true } }
    if ($Task -eq 'Package') { if (-not (Invoke-Package -ReleaseTag $Tag -NeedExe:$RequireExe)) { $Failed = $true } }
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    $Failed = $true
}

if ($Failed) { exit 1 }
exit 0
