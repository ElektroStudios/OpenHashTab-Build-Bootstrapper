<#PSScriptInfo
.VERSION 1.2
#>

# Copyright 2026 ElektroStudios

# SPDX-License-Identifier: MIT

#Requires -Version 5.1

<#
.SYNOPSIS
    Acquires, builds and packages OpenHashTab for Windows.
.DESCRIPTION
    Select an architecture and confirm the configuration with Y before setup.
    Type N to cancel without cloning, installing or building. When placed in the
    OpenHashTab repository root, it builds that checkout without changing its
    revision. Otherwise, it clones the official master branch into an OpenHashTab
    subdirectory beside this script, or reuses a previously cloned copy.
    Use -UpdateSource to fast-forward an existing standalone clone explicitly.
    The current working directory does not affect source selection.
    Standalone builds publish to OpenHashTab-build beside the checkout.
    In-tree builds retain the original build\installer output path.
    The official build_all.ps1 is adapted in a temporary file for Windows PowerShell 5.1.
    Missing prerequisites may be installed, including user-level WiX extensions.
    WiX and its extensions are provisioned using a temporary NuGet.Config
    with the official NuGet.org feed; existing NuGet settings are not edited.
    Existing tools are reused when
    compatible, and PATH changes are confined to this process and its children.
    An official x64 or ARM64 MSI also requires the x86 shell extension.
    LLVM and WiX installation versions are read from the local CI workflow.
    CMake's minimum version and supported presets are read from the checkout.
    The Windows SDK is selected by its actual files, not a pinned SDK version.
    If required, a stable SDK component is resolved from the selected VS catalog.
    Unsupported upstream formats fail before compiler/toolchain provisioning.
    Standalone mode reuses Git or downloads verified MinGit to acquire the source.
.PARAMETER VisualStudioPath
    Select a particular registered Visual Studio 2022 or newer instance.
.PARAMETER AllowPrerelease
    Permit modifying a prerelease instance if no stable instance is suitable.
    A complete prerelease toolchain can be reused without modification.
.PARAMETER NoVisualStudioChanges
    Do not install or modify any Visual Studio instance.
.PARAMETER NoInstall
    Do not install any missing prerequisites, including WiX extensions.
.PARAMETER UpdateSource
    In standalone mode, fetch the official master branch and fast-forward an
    existing clean clone. Never switch branches, reset, or discard local changes.
    Not applicable when the script is placed in the OpenHashTab repository root.
.PARAMETER NoPause
    Do not pause after a successful build or an error. Both prompts remain
    interactive. Option 0 and a negative confirmation exit immediately.
.NOTES
    Supported host: 64-bit Windows on x64, Windows PowerShell 5.1.
    WinGet is needed only for missing WinGet-managed tools. If unavailable,
    the script tries App Installer registration, then bootstraps the stable
    client with Microsoft's Microsoft.WinGet.Client module from PSGallery.
    This may install the NuGet provider and the module for the current user.
    Windows must support WinGet and AppX/MSIX deployment. Store access is
    not required, but policies and network restrictions must allow setup.
    Visual Studio setup requires an elevated console. Network access is needed
    for missing prerequisites and uncached CMake dependencies.
    A repository path without whitespace is required by the current upstream
    NASM build rules. The script never forces a Visual Studio repair or closes running applications.
#>
[CmdletBinding()]
param(
    [string] $VisualStudioPath = '',
    [switch] $AllowPrerelease,
    [switch] $NoVisualStudioChanges,
    [switch] $NoInstall,
    [switch] $NoPause,
    [switch] $UpdateSource
)

$script:CurrentBuildStep = 'Initial checks'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Native exit codes are checked explicitly; avoid double handling under PS 7.
$PSNativeCommandUseErrorActionPreference = $false
$exitCode = 1
$skipPause = $false
$cacheLock = $null
$sourceLock = $null
$originalPath = $env:Path
$originalInclude = [Environment]::GetEnvironmentVariable('INCLUDE', 'Process')
$originalVcTools = [Environment]::GetEnvironmentVariable('OPENHASHTAB_VCTOOLS', 'Process')
$originalSdkRoot = [Environment]::GetEnvironmentVariable('OPENHASHTAB_SDKROOT', 'Process')
$originalSdkVersion = [Environment]::GetEnvironmentVariable('OPENHASHTAB_SDKVERSION', 'Process')
$originalSecurityProtocol = [Net.ServicePointManager]::SecurityProtocol

# Read a complete line so users can edit the choice before pressing Enter.
function Assert-WindowsFilePath([string] $FilePath, [switch] $Directory) {
    # Count UTF-16 code units before legacy APIs try to normalize the path.
    $parentLength = [Math]::Max($FilePath.LastIndexOf('/'),$FilePath.LastIndexOf('\'))
    if ($Directory) { $parentLength = $FilePath.TrimEnd([char[]]'\/').Length }
    if ($FilePath.Length -ge 260 -or $parentLength -ge 248) {
        throw "Windows path too long for legacy tools ($($FilePath.Length.ToString('N0')) characters, directory $($parentLength.ToString('N0'))). Use a shorter workspace. Path: $FilePath"
    }
}

# The short key names the file only. Callers must verify the complete published digest.
function Get-CompactCacheFile([string] $Directory, [string] $Digest, [string] $Suffix, [string] $Prefix = '') {
    if ($Digest -notmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64}|[a-f0-9]{128})$') { throw 'Invalid cache digest.' }
    $short = [IO.Path]::Combine($Directory,($Prefix + $Digest.Substring(0,16) + $Suffix))
    $old = [IO.Path]::Combine($Directory,($Prefix + $Digest + $Suffix))
    if (-not [IO.File]::Exists($short) -and $old.Length -lt 260 -and [IO.File]::Exists($old)) { return $old }
    return $short
}

function New-StagingPath(
    [string] $Parent,
    [ValidatePattern('^\.[a-z]+(?:-[a-z]+)*-$|^\.f$')][string] $Prefix,
    [ValidateRange(8,12)][int] $TokenLength = 12
) {
    # Keep a short random suffix and reject collisions before creating anything.
    $token = [guid]::NewGuid().ToString('N').Substring(0,$TokenLength)
    $candidate = [IO.Path]::Combine($Parent,($Prefix + $token))
    Assert-WindowsFilePath $candidate -Directory
    if (Test-Path -LiteralPath $candidate) { throw "Staging path already exists: $candidate" }
    return $candidate
}

function New-DownloadStagingPath([string]$FinalPath) {
    # Keep the digest in the verified cache filename, not in the temporary name.
    # Windows curl can misreport long output paths as 'bad output glob' (exit 3).
    if ($FinalPath.Length -ge 260) { throw 'Download cache path is too long for legacy Windows tools. Use a shorter toolchain path; existing cache files are preserved.' }
    $directory = [IO.Path]::GetDirectoryName($FinalPath)
    if ([string]::IsNullOrWhiteSpace($directory)) { throw 'Expected an absolute download cache path.' }
    $temporary = [IO.Path]::Combine($directory,('.dl-' + [Guid]::NewGuid().ToString('N').Substring(0,12) + '.part'))
    if ($temporary.Length -ge 260) { throw 'Download staging path is too long. Use a shorter toolchain path.' }
    if ([IO.File]::Exists($temporary) -or [IO.Directory]::Exists($temporary)) { throw 'Download staging path already exists; preserved.' }
    $temporary
}

# Only pass private paths created by this run. Never descend into links or junctions.
function Remove-OwnedTree([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $pending = [Collections.Generic.Stack[string]]::new()
    $directories = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count) {
        $current = $pending.Pop()
        $attributes = [IO.File]::GetAttributes($current)
        $directory = $attributes -band [IO.FileAttributes]::Directory
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($directory) { [IO.Directory]::Delete($current,$false) }
            else { [IO.File]::Delete($current) }
            continue
        }
        if ($attributes -band [IO.FileAttributes]::ReadOnly) {
            [IO.File]::SetAttributes($current,($attributes -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
        if ($directory) {
            $directories.Push($current)
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($current)) { $pending.Push($child) }
        } else { [IO.File]::Delete($current) }
    }
    while ($directories.Count) { [IO.Directory]::Delete($directories.Pop(),$false) }
}

function Clear-BuildTemporaryPath([string] $Path) {
    if (-not $Path) { return }
    try { Remove-OwnedTree $Path }
    catch { Write-Warning "Could not remove temporary path '$Path'. $($_.Exception.Message)" }
}

function Acquire-Lock([string] $Path) {
    if (Test-Path -LiteralPath $Path) { if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe lock file: $Path" } }
    try { return [IO.File]::Open($Path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
    catch { throw "Could not acquire exclusive lock: $Path. Another build may be running. $($_.Exception.Message)" }
}

function Get-SourceLock([string] $Source, [string] $Project) {
    $directory = Join-Path $env:LOCALAPPDATA "$Project\locks"
    Assert-PortableDirectory $directory
    [void][IO.Directory]::CreateDirectory($directory)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source.TrimEnd('\').ToUpperInvariant())
        $key = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')
    } finally { $sha.Dispose() }
    return Acquire-Lock (Join-Path $directory "$key.lock")
}

function Update-StandaloneCheckout([string] $Git, [string] $Directory, [string] $Branch) {
    if (Capture $Git @('-C',$Directory,'status','--porcelain','--untracked-files=normal')) {
        throw "Cannot update a checkout with local changes. Commit or move them first. Source: $Directory"
    }
    Step 'Updating the official checkout'
    Run $Git @('-C',$Directory,'fetch','--tags','origin',$Branch)
    Run $Git @('-C',$Directory,'merge-base','--is-ancestor','HEAD','FETCH_HEAD')
    Run $Git @('-C',$Directory,'merge','--ff-only','FETCH_HEAD')
    Run $Git @('-C',$Directory,'submodule','update','--init','--recursive')
}

function New-StandaloneCheckout([string] $Git, [string] $Destination, [string] $Url, [string] $Branch, [scriptblock] $Validate) {
    Step "Cloning official sources ($Branch)"
    $stage = New-StagingPath ([IO.Path]::GetDirectoryName($Destination)) '.clone-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        Run $Git @('clone','--branch',$Branch,'--recurse-submodules','--',$Url,$stage)
        & $Validate $Git $stage
        [IO.Directory]::Move($stage,$Destination)
        $stage = ''
    } finally { Clear-BuildTemporaryPath $stage }
}

# Local publication time. Division slash (U+2215) and ratio sign (U+2236) are literal filename characters.
function Get-BuildOutputPath([string] $Root, [datetime] $Time = [datetime]::Now) {
    $label = $Time.ToString('yyyy∕MM∕dd HH∶mm∶ss', [Globalization.CultureInfo]::InvariantCulture)
    $path = Join-Path $Root $label
    $index = 1
    while (Test-Path -LiteralPath $path) {
        $index++
        $path = Join-Path $Root ('{0} ({1})' -f $label,$index)
    }
    return $path
}

function Write-BuildFailure([System.Management.Automation.ErrorRecord] $Failure) {
    Write-Host "`n[ERROR] [$script:CurrentBuildStep] $($Failure.Exception.Message)" -ForegroundColor Red
    if ($Failure.ScriptStackTrace) { Write-Host $Failure.ScriptStackTrace -ForegroundColor DarkGray }
}

function Wait-BuildExit([bool] $Skip) {
    if ($Skip -or [Console]::IsInputRedirected) { return }
    try { [void](Read-Host 'Press Enter to exit') }
    catch { Write-Verbose 'Interactive pause unavailable.' }
}

function Read-BuildSelection([string[]] $Options) {
    Write-Host "`nSelect build target:`n" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ('  [{0}] {1}' -f ($i + 1),$Options[$i])
    }
    Write-Host "`n  [0] Exit`n"
    return (Read-MenuChoice "Select an option [0-$($Options.Count)]" ([string[]](0..$Options.Count)))
}

function Read-MenuChoice([string] $Prompt, [string[]] $Allowed) {
    while ($true) {
        $line = Read-Host $Prompt
        if ($null -eq $line) { throw 'Input ended before a choice was submitted.' }
        $choice = $line.Trim()
        Write-Host ''
        if ($choice -in $Allowed) {
            $script:MenuGapWritten = $true
            return $choice
        }
        Write-Host ("Enter one of the following options: {0}." -f ($Allowed -join ', ')) -ForegroundColor Yellow
    }
}

function Step([string] $Message) {
    $script:CurrentBuildStep = $Message
    # The prompt already printed the separator before the next stage.
    if (-not (Get-Variable -Name MenuGapWritten -Scope Script -ValueOnly -ErrorAction Ignore)) { Write-Host '' }
    $script:MenuGapWritten = $false
    Write-Host "=== $Message ===" -ForegroundColor Cyan
}

function Select-BuildPlatforms {
    if ([Console]::IsInputRedirected) { throw 'An interactive console is required for architecture selection.' }
    switch (Read-BuildSelection @('x64','x86','ARM64','x64 + x86','All architectures')) {
        '0' { return }
        '1' { return @('x64') }
        '2' { return @('x86') }
        '3' { return @('ARM64') }
        '4' { return @('x86','x64') }
        '5' { return @('x86','x64','ARM64') }
    }
}

# Build and packaging targets differ because Package.wxs binds the x86 DLL version
# and embeds that DLL in each official MSI.
function Get-RequiredBuildPlatforms([string[]] $Platforms) {
    foreach ($platform in @('x86','x64','ARM64')) {
        if ($Platforms -contains $platform -or ($platform -eq 'x86' -and ($Platforms -contains 'x64' -or $Platforms -contains 'ARM64'))) {
            $platform
        }
    }
}

function Confirm-Build([string] $Repository, [bool] $StandaloneMode) {
    Step 'OpenHashTab - Build configuration'
    $mode = if ($StandaloneMode) { 'Standalone' } else { 'Existing checkout' }
    $instance = if ($VisualStudioPath) { $VisualStudioPath } else { 'Automatic selection' }
    Write-Host "Source        : $Repository"
    Write-Host "Source mode   : $mode"
    Write-Host "Toolchain     : $(Join-Path (Split-Path -Parent $Repository) 'OpenHashTab-toolchain')"
    Write-Host "Output        : $(Get-InstallerRoot $Repository $StandaloneMode)"
    Write-Host "Build targets : $($script:BuildPlatforms -join ', ')"
    Write-Host "MSI targets   : $($script:InstallerPlatforms -join ', ')"
    if ($script:InstallerPlatforms -contains 'x64' -or $script:InstallerPlatforms -contains 'ARM64') { Write-Host 'Official x64 and ARM64 installers also require the x86 support DLL.' }
    Write-Host "Visual Studio : $instance"
    Write-Host "VS changes    : $(-not ($NoInstall -or $NoVisualStudioChanges))"
    if (-not ($NoInstall -or $NoVisualStudioChanges) -and (Test-MissingX86PowerShell)) {
        Write-Host 'VC++ runtimes : Before VS setup, update missing or outdated x86/x64 runtimes system-wide (PowerShell x86 absent).'
    }
    Write-Host "Update        : $UpdateSource"
    Write-Host "Install       : $(-not $NoInstall)"
    if (-not $NoInstall) { Write-Host 'Fallback      : WinGet if portable tools are unavailable (includes WinGet setup if needed).' }
    return ((Read-MenuChoice 'Continue? [Y/N]' @('Y','N')) -ieq 'Y')
}

function Get-RequiredVcComponents {
    if ($script:BuildPlatforms -contains 'x86' -or $script:BuildPlatforms -contains 'x64') {
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
        'Microsoft.VisualStudio.Component.VC.ATL'
    }
    if ($script:BuildPlatforms -contains 'ARM64') {
        'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
        'Microsoft.VisualStudio.Component.VC.ATL.ARM64'
    }
}

# Parse the literal commands used by the current upstream workflow. Do not
# execute YAML, expand workflow expressions, or guess a version on failure.
function Get-UniqueRequirement([string] $Text, [string] $Pattern, [string] $Description) {
    $values = @([regex]::Matches($Text, $Pattern) | ForEach-Object { $_.Groups['value'].Value } | Select-Object -Unique)
    if ($values.Count -ne 1) {
        throw "Cannot determine $Description unambiguously from the local checkout. Review the upstream requirements (found $($values.Count) distinct values)."
    }
    return [string]$values[0]
}

function Read-RepositoryRequirements([string] $RepositoryPath) {
    Step 'Reading requirements from the local repository'
    $workflowPath = Join-Path $RepositoryPath '.github\workflows\ci.yml'
    if (-not (Test-Path -LiteralPath $workflowPath -PathType Leaf)) {
        throw "Missing upstream CI workflow: $workflowPath"
    }
    $workflow = Get-Content -LiteralPath $workflowPath -Raw
    $cmakeSource = Get-Content -LiteralPath (Join-Path $RepositoryPath 'CMakeLists.txt') -Raw
    $upstream = Get-Content -LiteralPath (Join-Path $RepositoryPath 'build_all.ps1') -Raw
    $presets = Get-Content -LiteralPath (Join-Path $RepositoryPath 'CMakePresets.json') -Raw | ConvertFrom-Json

    $script:LlvmVersion = Get-UniqueRequirement $workflow '(?im)^[ \t]*choco[ \t]+install[ \t]+llvm[ \t]+[^\r\n]*?--version(?:=|[ \t]+)["\x27]?(?<value>\d+\.\d+\.\d+)["\x27]?(?=[ \t\r\n]|$)' 'the LLVM CI version'
    $script:WixVersion = Get-UniqueRequirement $workflow '(?im)^[ \t]*dotnet[ \t]+tool[ \t]+install[ \t]+--global[ \t]+wix[ \t]+[^\r\n]*?--version(?:=|[ \t]+)["\x27]?(?<value>\d+\.\d+\.\d+)["\x27]?(?=[ \t\r\n]|$)' 'the WiX CI version'
    $script:CMakeMinimum = [version](Get-UniqueRequirement $cmakeSource '(?im)^[ \t]*cmake_minimum_required[ \t]*\([ \t]*VERSION[ \t]+(?<value>\d+\.\d+(?:\.\d+)?)(?=[ \t)]|\.\.\.)' 'the CMake minimum version')
    $script:UpstreamPowerShellVersion = Get-UniqueRequirement $upstream '(?im)^[ \t]*#Requires[ \t]+-Version[ \t]+(?<value>\d+\.\d+(?:\.\d+)?)[ \t]*(?=\r?$)' 'the upstream PowerShell requirement'
    # The current compatibility adapter has been written for this requirement.
    # A future minimum may reflect additional incompatible PowerShell features.
    if ($script:UpstreamPowerShellVersion -ne '7.4') {
        throw "Upstream requires PowerShell $script:UpstreamPowerShellVersion; the 5.1 compatibility adapter must be reviewed before proceeding."
    }
    $script:LlvmVersionPattern = '\bclang version ' + [regex]::Escape($script:LlvmVersion) + '(?=\s|$|\+|-)'
    $script:LldVersionPattern = '\bLLD ' + [regex]::Escape($script:LlvmVersion) + '(?=\s|$|\+|-)'
    $script:WixVersionPattern = '^' + [regex]::Escape($script:WixVersion) + '(?=\s|$|\+|-)'

    $extensionLines = @([regex]::Matches($workflow, '(?im)^[ \t]*wix[ \t]+extension[ \t]+add[ \t]+--global[ \t]+(?<value>[^\r\n]+)') | ForEach-Object { $_.Groups['value'].Value.Trim() })
    if ($extensionLines.Count -eq 0) { throw 'No literal WiX extension installation commands were found in the CI workflow.' }
    $script:WixExtensions = @{}
    foreach ($line in $extensionLines) {
        foreach ($reference in ($line -split '\s+')) {
            if ($reference -notmatch '^(?<id>[A-Za-z0-9_.-]+\.wixext)/(?<version>\d+\.\d+\.\d+)$') {
                throw "Unsupported or unversioned WiX extension reference in the CI workflow: $reference"
            }
            $id = $Matches['id']
            $version = $Matches['version']
            if ($script:WixExtensions.ContainsKey($id) -and $script:WixExtensions[$id] -ne $version) { throw "Conflicting CI versions for WiX extension $id." }
            $script:WixExtensions[$id] = $version
        }
    }
    $requiredExtensions = @([regex]::Matches($upstream, '(?im)^[ \t]*-ext[ \t]+(?<id>[A-Za-z0-9_.-]+\.wixext)(?=[ \t\r\n]|$)') | ForEach-Object { $_.Groups['id'].Value } | Select-Object -Unique)
    if ($requiredExtensions.Count -eq 0) { throw 'No supported WiX extension references were found in build_all.ps1.' }
    foreach ($id in $requiredExtensions) {
        if (-not $script:WixExtensions.ContainsKey($id)) { throw "The CI workflow does not pin the required WiX extension $id." }
    }
    $script:RequiredWixExtensions = $requiredExtensions
    foreach ($platform in $script:BuildPlatforms) {
        if (@($presets.configurePresets | Where-Object { $_.name -ceq $platform }).Count -ne 1 -or @($presets.buildPresets | Where-Object { $_.name -ceq $platform -and $_.configurePreset -ceq $platform }).Count -ne 1) {
            throw "Missing or ambiguous configure/build preset: $platform. Review CMakePresets.json and the architecture menu."
        }
    }
    Write-Host "LLVM (CI): $script:LlvmVersion"
    Write-Host "WiX (CI): $script:WixVersion"
    Write-Host "CMake minimum: $script:CMakeMinimum"
    Write-Host "Upstream PowerShell: $script:UpstreamPowerShellVersion (temporary 5.1 adapter)"
    foreach ($id in $script:RequiredWixExtensions) { Write-Host "WiX extension: $id/$($script:WixExtensions[$id])" }
}

function Run([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Exe @Arguments | Out-Host
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
}

# Use only the official public NuGet feed for build-tool provisioning.
# Newer .NET SDKs support --source, which also replaces source mapping.
# Older SDKs receive an explicit, standalone config without source mapping.
# WiX loads NuGet settings from its working directory instead.
function Run-NuGetProvisioning {
    param(
        [Parameter(Mandatory = $true)] [string] $Exe,
        [Parameter(Mandatory = $true)] [string[]] $Arguments,
        [switch] $UseConfigFile
    )

    if ($NoInstall) { throw 'NuGet provisioning is disabled by -NoInstall.' }
    $source = 'https://api.nuget.org/v3/index.json'
    $directory = Join-Path ([IO.Path]::GetTempPath()) ('OpenHashTab-nuget-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $directory -ErrorAction Stop | Out-Null
    try {
        $config = Join-Path $directory 'NuGet.Config'
        $content = @'
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" protocolVersion="3" />
  </packageSources>
  <disabledPackageSources>
    <clear />
  </disabledPackageSources>
</configuration>
'@
        # The explicit CLI config contains no mapping. The working-directory
        # config additionally clears inherited mappings for clients that load
        # settings from the normal NuGet configuration hierarchy.
        $workingContent = $content.Replace('</configuration>', "  <packageSourceMapping>`r`n    <clear />`r`n  </packageSourceMapping>`r`n</configuration>")
        $encoding = [System.Text.UTF8Encoding]::new($false)
        [IO.File]::WriteAllText($config, $workingContent, $encoding)
        Write-Host 'Using the official NuGet.org source for build-tool provisioning.'
        Push-Location -LiteralPath $directory
        try {
            if ($UseConfigFile) {
                $helpText = Capture $Exe @('tool','install','--help')
                if ($helpText -match '(?m)^\s*(?:-\w,\s*)?--source(?:\s|=|<|$)') {
                    $Arguments += @('--source', $source)
                    Write-Host 'Using the explicit .NET tool source (no inherited package source mapping).'
                } else {
                    $explicitConfig = Join-Path $directory 'ToolInstall.NuGet.Config'
                    [IO.File]::WriteAllText($explicitConfig, $content, $encoding)
                    $Arguments += @('--configfile', $explicitConfig)
                    Write-Host 'Using an isolated .NET tool configuration without package source mapping.'
                }
            }
            Run $Exe $Arguments
        } finally {
            Pop-Location
        }
    } finally {
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Stop
    }
}

function Capture([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @Arguments 2>$null)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
    return ($output -join "`n").Trim()
}

# WiX 6 returns 2 from extension list when no matching extensions exist.
# Only this read-only operation accepts an empty result with that exit code.
# Installation, compilation and validation must still succeed normally.
function Get-WixExtensions([string] $Wix) {
    Write-Host "> $Wix extension list --global" -ForegroundColor DarkGray
    $output = @(& $Wix extension list --global)
    $code = $LASTEXITCODE
    $result = $output -join "`n"
    if ($code -eq 2 -and [string]::IsNullOrWhiteSpace($result)) {
        return ''
    }
    if ($code -ne 0) {
        throw "WiX extension list failed with exit code $code. Output: $result"
    }
    return $result
}

# An unusable candidate is not a failed build; report it and try the next one.
function Probe-Version([string] $Exe) {
    try { return (Capture $Exe @('--version')) }
    catch {
        Write-Warning "Cannot run $Exe as a tool candidate: $($_.Exception.Message)"
        return ''
    }
}

# Check side-by-side versions even when the first PATH hit is incompatible.
function Find-ToolCandidates([string] $Name) {
    Get-Command -Name $Name -CommandType Application -All -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Source } | Select-Object -Unique
}

function Find-Exe([string] $Name) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

# Never persist PATH changes to the user or machine environment.
function Add-ToolPath([string] $Directory) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "Missing tool directory: $Directory"
    }
    $entries = @($env:Path -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ne $Directory.TrimEnd('\') })
    $env:Path = (@($Directory) + $entries) -join ';'
}

function Refresh-FallbackPath {
    $entries = @($env:Path -split ';') + @([Environment]::GetEnvironmentVariable('Path','Machine') -split ';') + @([Environment]::GetEnvironmentVariable('Path','User') -split ';')
    $env:Path = (($entries | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) } | Select-Object -Unique) -join ';')
}

# A command alias may exist without a working App Installer registration.
# Probe the actual executable and also check the standard per-user alias path
# when the current console inherited an old PATH.
function Find-WorkingWinGet {
    $candidates = @(Get-Command 'winget.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if ($localAppData) {
        $aliasPath = Join-Path $localAppData 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path -LiteralPath $aliasPath -PathType Leaf) { $candidates += $aliasPath }
    }
    foreach ($candidate in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        try { $version = & $candidate --version 2>$null; if ($LASTEXITCODE -ne 0) { continue } } catch { continue }
        if ($version -match '(?m)^v?\d+\.\d+') { return $candidate }
    }
    return $null
}

# Register an existing/provisioned App Installer without downloading an update.
# This is a recovery probe, not a mandatory prerequisite: a clean Windows image
# may have no package to register yet.
function Register-ExistingAppInstaller {
    $command = Get-Command 'Add-AppxPackage' -ErrorAction SilentlyContinue
    if ($null -eq $command -or -not $command.Parameters.ContainsKey('RegisterByFamilyName')) { return }
    try {
        Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' -ErrorAction Stop | Out-Null
    } catch {
        Write-Warning "App Installer registration did not succeed: $($_.Exception.Message)"
    }
}

# Microsoft's documented bootstrap mechanism also works on Windows Sandbox:
# https://learn.microsoft.com/windows/package-manager/winget/#install-winget-on-windows-sandbox
# Do not install PowerShell 7 or require WinGet to install itself.
function Quote-NativeArgument([string]$Value) {
    # Windows CommandLineToArgvW/CRT-compatible quoting, including trailing backslashes.
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') { return $Value }
    $b = [System.Text.StringBuilder]::new()
    [void]$b.Append('"'); $slashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $slashes++; continue }
        if ($ch -eq '"') { [void]$b.Append(('\' * (2 * $slashes + 1))); [void]$b.Append('"') }
        else { [void]$b.Append(('\' * $slashes)); [void]$b.Append($ch) }
        $slashes = 0
    }
    [void]$b.Append(('\' * (2 * $slashes))); [void]$b.Append('"'); $b.ToString()
}
function Join-NativeArguments([string[]]$Arguments) { (($Arguments | ForEach-Object { Quote-NativeArgument $_ }) -join ' ') }
function Get-DownloadCurl {
    # Prefer the Windows-provided executable. Never resolve PowerShell's curl alias.
    $systemCurl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if ([IO.File]::Exists($systemCurl)) { return $systemCurl }
    # An elevated bootstrapper must not execute a user-controlled PATH binary.
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return $null }
    } finally { $identity.Dispose() }
    $command = Get-Command -Name 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command) { return $command.Source }
    return $null
}
function Invoke-CurlDownload([string]$Curl,[string]$Uri,[string]$Path) {
    # Ignore .curlrc. Use the directory and leaf separately to avoid Windows output glob errors.
    $arguments = @('--disable','--globoff','--fail','--location','--proto','=https','--proto-redir','=https',
        '--connect-timeout','30','--speed-limit','1','--speed-time','120','--retry','2')
    $arguments += @('--output',[IO.Path]::GetFileName($Path),'--url',$Uri)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Curl
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($Path)
    $info.Arguments = Join-NativeArguments $arguments
    $info.UseShellExecute = $false
    # Inherit stdout/stderr so the native meter is visible and never enters a PS pipeline.
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $info
    $started = $false
    try {
        if (-not $process.Start()) { throw 'Unable to start curl.exe.' }
        $started = $true
        while (-not $process.WaitForExit(250)) { }
        if ($process.ExitCode -ne 0) { throw "curl.exe download failed (exit $($process.ExitCode))." }
    } finally {
        # Cancel only this operation's own process, never other curl sessions.
        if ($started -and -not $process.HasExited) {
            try { $process.Kill(); $process.WaitForExit() } catch { if (-not $process.HasExited) { throw } }
        }
        $process.Dispose()
    }
}
function Invoke-BitsDownload([string]$Uri,[string]$Path) {
    $job = $null
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        $job = Start-BitsTransfer -Source $Uri -Destination $Path -Priority Foreground -Asynchronous -DisplayName ('Bootstrapper-download-'+[Guid]::NewGuid().ToString('N')) -ErrorAction Stop
        $lastBytes = [uint64]0; $idle = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { $state = Get-BitsTransfer -JobId $job.JobId -ErrorAction Stop }
            catch {
                if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { throw [OperationCanceledException]::new('BITS job no longer exists.') }
                throw
            }
            if ($null -eq $state) { throw [OperationCanceledException]::new('BITS job no longer exists.') }
            $job = $state
            switch ([string]$job.JobState) {
                'Transferred' { Complete-BitsTransfer -BitsJob $job -ErrorAction Stop | Out-Null; $job = $null; return }
                'Error' { throw "BITS transfer failed: $($job.ErrorDescription)" }
                'TransientError' { throw "BITS transient transfer error: $($job.ErrorDescription)" }
                { $_ -in @('Cancelled','Canceled') } { throw [OperationCanceledException]::new('BITS transfer was cancelled.') }
                'Suspended' { throw [OperationCanceledException]::new('BITS transfer was suspended.') }
                'Acknowledged' { throw 'BITS transfer ended unexpectedly.' }
            }
            $received = [uint64]$job.BytesTransferred
            if ($received -ne $lastBytes) { $lastBytes = $received; $idle.Restart() }
            if ($idle.Elapsed.TotalSeconds -ge 120) { throw 'BITS transfer made no progress for 120 seconds.' }
            if ($job.BytesTotal -gt 0 -and $job.BytesTotal -ne [uint64]::MaxValue) {
                Write-Host ('  BITS: {0:N1} / {1:N1} MiB ({2:N1}%)' -f ($received/1MB),($job.BytesTotal/1MB),(100.0*$received/$job.BytesTotal))
            } else { Write-Host ('  BITS: {0:N1} MiB received' -f ($received/1MB)) }
            Start-Sleep -Seconds 5
        } while ($true)
    } finally {
        if ($null -ne $job) { Remove-BitsTransfer -BitsJob $job -Confirm:$false -ErrorAction SilentlyContinue }
    }
}
# Public HTTPS files only. The caller owns staging, verification, promotion and cleanup.
function Receive-DownloadFile([string]$Uri,[string]$Path,[int]$TimeoutSec=900) {
    if (-not [IO.Path]::IsPathRooted($Path) -or $Path.Length -ge 260) { throw 'Use a shorter, absolute download path.' }
    if (-not ([uri]$Uri).IsAbsoluteUri -or ([uri]$Uri).Scheme -ne 'https') { throw 'Only HTTPS downloads are supported.' }
    if (Test-Path -LiteralPath $Path) { throw 'Download destination already exists; refusing to overwrite it.' }
    $curl = Get-DownloadCurl
    if ($curl) {
        Write-Host 'Download transport: curl.exe'
        try { Invoke-CurlDownload $curl $Uri $Path }
        catch {
            if ($_.Exception.Message -notmatch '^curl\.exe download failed \(exit (5|6|7|16|18|22|28|52|55|56|92)\)\.$') { throw }
            Write-Warning "$($_.Exception.Message) Trying another HTTPS transport."
            if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            $curl = $null
        }
    }
    if (-not $curl) {
        $completed = $false
        if (Get-Command -Name Start-BitsTransfer -ErrorAction SilentlyContinue) {
            Write-Host 'Download transport: BITS (foreground)'
            try { Invoke-BitsDownload $Uri $Path; $completed = $true }
            catch {
                if ($_.Exception -is [System.Management.Automation.PipelineStoppedException] -or $_.Exception -is [OperationCanceledException]) { throw }
                Write-Warning "BITS failed: $($_.Exception.Message). Falling back to Invoke-WebRequest."
                if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            }
        }
        if (-not $completed) {
            Write-Host 'Download transport: Invoke-WebRequest (console progress disabled)'
            # Local preference only: avoid the Windows PowerShell 5.1 rendering bottleneck.
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec $TimeoutSec -OutFile $Path -ErrorAction Stop
        }
    }
    if (-not [IO.File]::Exists($Path) -or (Get-Item -LiteralPath $Path -Force).Length -le 0) { throw 'Download did not produce a nonempty file.' }
}

function Install-WinGetClient {
    if ($NoInstall) { throw 'WinGet setup disabled by -NoInstall.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if ([Environment]::OSVersion.Version.Build -lt 17763) {
        throw 'WinGet requires Windows 10 version 1809 (build 17763) or a newer supported Windows release.'
    }
    Step 'Bootstrapping WinGet using Microsoft.WinGet.Client'
    try {
        $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        if ($null -eq $module) {
            # Older Windows PowerShell installations may lack the NuGet provider.
            # TLS 1.2 has already been enabled by the main script.
            $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' } | Select-Object -First 1
            if ($null -eq $provider) {
                Write-Host 'Installing NuGet package provider (current user)...'
                Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Scope CurrentUser -Force -ErrorAction Stop | Out-Null
            }
            $gallery = Get-PSRepository -Name PSGallery -ErrorAction Stop
            if ($gallery.SourceLocation.TrimEnd('/') -notin @('https://www.powershellgallery.com/api/v2','https://powershellgallery.com/api/v2')) {
                throw "PSGallery does not point to the official PowerShell Gallery: $($gallery.SourceLocation)"
            }
            Write-Host 'Installing Microsoft.WinGet.Client from PSGallery (current user)...'
            Install-Module -Name Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force -Confirm:$false -ErrorAction Stop
            $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        }
        if ($null -eq $module) { throw 'Microsoft.WinGet.Client could not be located after installation.' }
        Import-Module -Name $module.Path -ErrorAction Stop
        $repair = Get-Command 'Microsoft.WinGet.Client\Repair-WinGetPackageManager' -ErrorAction Stop
        if (-not $repair.Parameters.ContainsKey('Latest')) { throw 'The installed Microsoft.WinGet.Client module does not support -Latest. Update the module before retrying.' }
        Write-Host 'Installing or repairing the stable WinGet client for the current user...'
        # Do not use -Force: it can terminate a running WinGet client.
        & $repair -Latest -ErrorAction Stop | Out-Host
    } catch {
        throw "WinGet bootstrap failed: $($_.Exception.Message). AppX deployment, PowerShell Gallery and GitHub release downloads must be available. See https://learn.microsoft.com/windows/package-manager/winget/ for supported setup methods."
    }
}

function Ensure-WinGet {
    $ProgressPreference = 'SilentlyContinue'
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }
    if ($NoInstall) { throw 'WinGet is unavailable; installation disabled by -NoInstall.' }

    Step 'Checking App Installer registration'
    Register-ExistingAppInstaller
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }

    Install-WinGetClient

    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if (-not $winget) {
        Register-ExistingAppInstaller
        Refresh-FallbackPath
        $winget = Find-WorkingWinGet
    }
    if (-not $winget) {
        throw 'WinGet bootstrap completed but winget.exe is still unavailable or cannot run. Check the App Installer execution alias, AppX deployment logs and applicable Windows policies, then rerun the script.'
    }
    Write-Host "WinGet available: $winget" -ForegroundColor Green
    return $winget
}

function Install-FallbackPackage([string] $Id, [string] $Version = '', [switch] $AutoArchitecture) {
    if ($NoInstall) { throw "Missing prerequisite: $Id. Installation disabled by -NoInstall." }
    $winget = Ensure-WinGet
    Step "Installing $Id"
    $arguments = @('install','--id',$Id,'--exact','--source','winget','--silent','--disable-interactivity','--accept-package-agreements','--accept-source-agreements')
    if (-not $AutoArchitecture) { $arguments += @('--architecture','x64') }
    if ($Version) { $arguments += @('--version',$Version) }
    # Never force an upgrade or downgrade of a developer's existing tools.
    $arguments += '--no-upgrade'
    # PACKAGE_ALREADY_INSTALLED is acceptable only if the subsequent tool check succeeds.
    # WinGet emits UTF-8 and redraws its progress in the native console.
    # Do not route its stdout through the PowerShell object pipeline.
    $previousEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        Write-Host "> $winget $($arguments -join ' ')" -ForegroundColor DarkGray
        # The arguments above are whitespace-free switches, package IDs and versions.
        $process = Start-Process -FilePath $winget -ArgumentList $arguments -NoNewWindow -Wait -PassThru
        $code = $process.ExitCode
        if (@(0,-1978335135) -notcontains $code) {
            throw "$winget failed with exit code $code (0x$('{0:X8}' -f $code))."
        }
    } finally {
        [Console]::OutputEncoding = $previousEncoding
    }
    Refresh-FallbackPath
}

function Resolve-Tool([string] $Name, [string] $Package, [string] $PreferredDirectory) {
    if (Test-Path -LiteralPath (Join-Path $PreferredDirectory $Name) -PathType Leaf) {
        Add-ToolPath $PreferredDirectory
    }
    if (-not (Find-Exe $Name)) { Install-FallbackPackage $Package }
    if (Test-Path -LiteralPath (Join-Path $PreferredDirectory $Name) -PathType Leaf) {
        Add-ToolPath $PreferredDirectory
    }
    $exe = Find-Exe $Name
    if (-not $exe) { throw "Tool is unavailable after installation: $Name" }
    Add-ToolPath (Split-Path -LiteralPath $exe)
    return $exe
}

# Resolve source relative to the script, never to the caller's working directory.
# Require all build entry points before accepting a local checkout.
function Expand-ToolZip([string] $Archive, [string] $Stage, [string] $FinalRoot = '') {
    $ProgressPreference = 'Continue'
    $activity = 'Extracting ' + [IO.Path]::GetFileName($Archive)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    $stream = [IO.File]::OpenRead($Archive)
    $zip = $null
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read,$true)
        $total = $zip.Entries.Count
        if (-not $total) { throw "Empty ZIP: $Archive" }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $paths = [Collections.Generic.List[string]]::new($total)
        $separator = [IO.Path]::DirectorySeparatorChar
        $prefix = [IO.Path]::GetFullPath($Stage) + $separator
        $longestPrefix = $prefix
        if ($FinalRoot) {
            $published = [IO.Path]::GetFullPath($FinalRoot) + $separator
            if ($published.Length -gt $prefix.Length) { $longestPrefix = $published }
        }
        $attributesAvailable = $null -ne $zip.Entries[0].PSObject.Properties['ExternalAttributes']
        Write-Progress -Id 31 -Activity $activity -Status ('Checking {0:N0} entries' -f $total) -PercentComplete 0
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('\','/')
            $directory = $name.EndsWith('/')
            if ($name -match '(^/|//|[\x00-\x1f:<>|?*"]|[ .](/|$)|(^|/)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|/|$))' -or
                -not $name -or ($directory -and $entry.Length) -or
                ($attributesAvailable -and (($entry.ExternalAttributes -band 0x400) -or
                    (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000))) {
                throw "Unsafe ZIP entry: $name"
            }
            # Check the deeper tree before writing anything or trying either extractor.
            if ($longestPrefix.Length + $name.Length -ge 248) {
                Assert-WindowsFilePath ($longestPrefix + $name) -Directory:$directory
            }
            $path = [IO.Path]::GetFullPath($prefix + $name.Replace([char]'/',$separator))
            if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
                -not $seen.Add($path.TrimEnd($separator))) { throw "Unsafe or duplicate ZIP entry: $name" }
            $paths.Add($path)
        }
        New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
        try {
            Expand-ZipEntries $zip $paths $activity
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [OperationCanceledException] -or $cause -is [Management.Automation.PipelineStoppedException] -or
                $cause -is [IO.InvalidDataException] -or $cause -is [UnauthorizedAccessException] -or
                $cause -is [Security.SecurityException] -or $cause -is [IO.PathTooLongException] -or
                ($cause.HResult -band 65535) -in @(39,112)) { throw }
            Write-Warning ".NET extraction failed: $($cause.Message). Retrying with Expand-Archive."
            [IO.Directory]::Delete($Stage,$true)
            New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
            Write-Progress -Id 31 -Activity $activity -Status 'Retrying with Expand-Archive' -PercentComplete -1
            & {
                $ProgressPreference = 'SilentlyContinue'
                Expand-Archive -LiteralPath $Archive -DestinationPath $Stage -ErrorAction Stop
            }
            # Older module versions can skip entries. Check the complete retry.
            for ($i = 0; $i -lt $total; $i++) {
                $path = $paths[$i]
                if ($path.EndsWith([string]$separator)) {
                    [void][IO.Directory]::CreateDirectory($path)
                } elseif (-not [IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -ne $zip.Entries[$i].Length) {
                    throw "Incomplete Expand-Archive output: $path"
                }
            }
        }
        Write-Host ('Extracted {0:N0} entries in {1:N1} s.' -f $total,$clock.Elapsed.TotalSeconds)
    } finally {
        if ($null -ne $zip) { $zip.Dispose() }
        $stream.Dispose()
        Write-Progress -Id 31 -Activity $activity -Completed
    }
}

function Expand-ZipEntries($Zip, $Paths, [string] $Activity) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $total = $Zip.Entries.Count
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $parents = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $done = 0
    foreach ($entry in $Zip.Entries) {
        $path = $Paths[$done]
        if ($path.EndsWith([string][IO.Path]::DirectorySeparatorChar)) {
            [void][IO.Directory]::CreateDirectory($path)
        } else {
            $parent = [IO.Path]::GetDirectoryName($path)
            if ($parents.Add($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$path,$false)
        }
        $done++
        if ($timer.ElapsedMilliseconds -ge 500 -or $done -eq $total) {
            $percent = [Math]::Floor(100.0 * $done / $total)
            Write-Progress -Id 31 -Activity $Activity -Status ('{0}% ({1:N0} / {2:N0} entries)' -f $percent,$done,$total) -PercentComplete $percent
            $timer.Restart()
        }
    }
}

function Assert-PortableDirectory([string] $Directory) {
    $item = [IO.DirectoryInfo]::new($Directory)
    while ($null -ne $item) {
        if ((Test-Path -LiteralPath $item.FullName) -and
            (-not $item.Exists -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw "Unsafe tool directory: $($item.FullName)"
        }
        $item = $item.Parent
    }
}

function Test-PortableTool([string] $Exe, [string] $VersionPattern) {
    if (-not [IO.File]::Exists($Exe)) { return $false }
    Assert-PortableDirectory ([IO.Path]::GetDirectoryName($Exe))
    if ([IO.File]::GetAttributes($Exe) -band [IO.FileAttributes]::ReparsePoint) { throw "Linked executable: $Exe" }
    return ((Capture $Exe @('--version')) -match $VersionPattern)
}

function Test-ToolUnavailable([Exception] $Failure) {
    # Only availability failures may switch providers or start an installer.
    while ($null -ne $Failure) {
        if ($Failure -is [OperationCanceledException] -or $Failure -is [System.Management.Automation.PipelineStoppedException]) { return $false }
        if ($Failure -is [Net.WebException]) {
            return ($Failure.Status.ToString() -in @('NameResolutionFailure','ProxyNameResolutionFailure','ConnectFailure','ConnectionClosed','ProtocolError','Timeout','ReceiveFailure','SendFailure','KeepAliveFailure'))
        }
        if ($Failure -is [TimeoutException] -or $Failure -is [Net.Sockets.SocketException] -or
            $Failure.GetType().Name -eq 'HttpResponseException' -or $Failure.Data['MissingReleaseAsset']) { return $true }
        $Failure = $Failure.InnerException
    }
    return $false
}

function Stop-MissingAsset([string] $Name) {
    $failure = [InvalidOperationException]::new("No compatible portable release for $Name.")
    $failure.Data['MissingReleaseAsset'] = $true
    throw $failure
}

function Get-PortableTool([string] $Root, [string] $Name, [string] $Repository,
                          [string] $AssetPattern, [string] $RelativeExe, [string] $VersionPattern) {
    $destination = Join-Path $Root $Name
    $exe = Join-Path $destination $RelativeExe
    Assert-PortableDirectory $destination
    if (Test-Path -LiteralPath $destination) {
        if (Test-PortableTool $exe $VersionPattern) { return $exe }
        throw "Incomplete $Name cache. Inspect or move it aside: $destination"
    }
    if ($NoInstall) { throw "$Name unavailable (-NoInstall)." }
    Step "Resolving portable $Name for Windows x64"
    $ProgressPreference = 'SilentlyContinue'
    try { $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/releases/latest" -UseBasicParsing -TimeoutSec 60 -Headers @{ 'User-Agent' = 'Windows-Build-Bootstrapper' } }
    catch {
        if ($Name -ne 'MinGit' -or -not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning 'GitHub release API unavailable. Checking MinGit metadata from Scoop Main.'
        $manifest = Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/ScoopInstaller/Main/master/bucket/mingit.json' -UseBasicParsing -TimeoutSec 60
        $entry = $manifest.architecture.'64bit'
        if ($entry.url -cnotmatch '^https://github\.com/git-for-windows/git/releases/download/(v[0-9.]+windows\.[0-9]+)/(MinGit-[0-9.]+-64-bit\.zip)$') { throw 'Unexpected MinGit manifest URL.' }
        $release = [pscustomobject]@{tag_name=$Matches[1];draft=$false;prerelease=$false;assets=@(
            [pscustomobject]@{name=$Matches[2];browser_download_url=$entry.url;digest="sha256:$($entry.hash)"}
        )}
    }
    $assets = @($release.assets | Where-Object { $_.name -cmatch $AssetPattern })
    if (-not $release.draft -and -not $release.prerelease -and $assets.Count -eq 0) { Stop-MissingAsset $Name }
    if ($release.draft -or $release.prerelease -or $assets.Count -ne 1) { throw "Expected one stable $Name x64 ZIP." }
    $asset = $assets[0]
    $tag = $release.tag_name
    $url = "https://github.com/$Repository/releases/download/$tag/$($asset.name)"
    if ($tag -cnotmatch '^v?[0-9][0-9A-Za-z.-]*$' -or $asset.browser_download_url -cne $url -or
        -not $asset.PSObject.Properties['digest'] -or $asset.digest -notmatch '^sha256:([a-f0-9]{64})$') {
        throw "Missing or invalid official $Name release URL or SHA-256."
    }
    $hash = $Matches[1]
    $downloads = Join-Path $Root 'downloads'
    Assert-PortableDirectory $downloads
    $archive = Get-CompactCacheFile $downloads $hash '.zip' "$Name-"
    Assert-WindowsFilePath $archive
    [void][IO.Directory]::CreateDirectory($downloads)
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = New-DownloadStagingPath $archive
        try {
            Write-Host "Downloading: $url"
            Receive-DownloadFile -Uri $url -Path $partial
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ine $hash) { throw "$Name SHA-256 mismatch." }
            [IO.File]::Move($partial,$archive)
        } finally {
            if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        }
    } elseif (([IO.File]::GetAttributes($archive) -band [IO.FileAttributes]::ReparsePoint) -or
              (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $hash) {
        throw "Unsafe or corrupt cached ZIP: $archive"
    }
    $stage = New-StagingPath $Root '.kit-'
    try {
        Expand-ToolZip $archive $stage -FinalRoot $destination
        if (-not (Test-PortableTool (Join-Path $stage $RelativeExe) $VersionPattern)) { throw "Invalid portable $Name executable." }
        [IO.Directory]::Move($stage,$destination)
    } finally {
        Clear-BuildTemporaryPath $stage
    }
    if (-not (Test-PortableTool $exe $VersionPattern)) { throw "$Name failed validation at $exe" }
    return $exe
}

function Find-Git {
    $candidates = @(Get-Command 'git.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($root in @($env:ProgramFiles,$env:LOCALAPPDATA)) {
        if ($root) { $candidates += Join-Path $root 'Git/cmd/git.exe'; $candidates += Join-Path $root 'Programs/Git/cmd/git.exe' }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ([IO.File]::Exists($candidate)) {
            try { if ((Capture $candidate @('--version')) -match '^git version \d+\.') { return $candidate } }
            catch { Write-Verbose $_.Exception.Message }
        }
    }
    return ''
}

function Ensure-Git([string] $Root) {
    $exe = Find-Git
    if (-not $exe) {
        try { $exe = Get-PortableTool $Root 'MinGit' 'git-for-windows/git' '^MinGit-[0-9]+(?:\.[0-9]+)+-64-bit\.zip$' 'cmd/git.exe' '^git version \d+\.' }
        catch {
            if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
            Write-Warning $_.Exception.Message
            Install-FallbackPackage 'Git.Git'
            $exe = Find-Git
            if (-not $exe) { throw 'Git unavailable after WinGet installation.' }
        }
    }
    # Expose Git to subprocesses only. The outer finally restores PATH.
    $env:Path = [IO.Path]::GetDirectoryName($exe) + [IO.Path]::PathSeparator + $env:Path
    Write-Host "Git: $exe"
    return $exe
}

function Get-VerifiedToolArchive([string] $Root,[string] $Leaf,[string] $Url,[string] $Hash) {
    if ($NoInstall) { throw "Tool provisioning is disabled by -NoInstall: $Leaf" }
    if ($Hash -notmatch '^[a-f0-9]{64}$') { throw "Missing SHA-256 for $Leaf" }
    $downloads = Join-Path $Root 'downloads'
    Assert-PortableDirectory $downloads
    $archive = Join-Path $downloads $Leaf
    Assert-WindowsFilePath $archive
    [void][IO.Directory]::CreateDirectory($downloads)
    if (Test-Path -LiteralPath $archive) {
        if (([IO.File]::GetAttributes($archive) -band [IO.FileAttributes]::ReparsePoint) -or
            (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $Hash) { throw "Unsafe or corrupt archive: $archive" }
        Write-Host "Reusing verified $archive"
    } else {
        $partial = New-DownloadStagingPath $archive
        try {
            Write-Host "Downloading: $Url"
            Receive-DownloadFile -Uri $Url -Path $partial
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ine $Hash) { throw "SHA-256 mismatch: $Leaf" }
            [IO.File]::Move($partial,$archive)
        } finally { if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) } }
    }
    return $archive
}

function Test-LlvmBin([string] $Bin) {
    foreach ($name in @('clang-cl.exe','lld-link.exe','llvm-rc.exe','llvm-readobj.exe')) {
        if (-not [IO.File]::Exists((Join-Path $Bin $name))) { return $false }
    }
    return ((Probe-Version (Join-Path $Bin 'clang-cl.exe')) -match $script:LlvmVersionPattern -and
            (Probe-Version (Join-Path $Bin 'lld-link.exe')) -match $script:LldVersionPattern)
}

function Expand-LlvmKit([string] $CMake,[string] $Archive,[string] $Stage,[string] $Folder) {
    # Extract the Windows compiler, linker, resource tools and Clang resource directory.
    $files = @('clang-cl','clang','lld-link','llvm-rc','llvm-readobj','llvm-lib','llvm-ar','llvm-mt',
               'llvm-cvtres','llvm-ranlib','llvm-dlltool','llvm-objcopy','llvm-objdump','llvm-nm','llvm-strip','clang-scan-deps')
    $members = @($files | ForEach-Object { "$Folder/bin/$_.exe" }) + @("$Folder/lib/clang")
    Write-Progress -Id 31 -Activity 'Extracting portable LLVM' -Status 'CMake is extracting the Windows toolchain' -PercentComplete -1
    try {
        Push-Location -LiteralPath $Stage
        try { Run $CMake (@('-E','tar','xf',$Archive,'--') + $members) }
        finally { Pop-Location }
    } finally { Write-Progress -Id 31 -Activity 'Extracting portable LLVM' -Completed }
}

function Get-PortableLlvm([string] $Root,[string] $CMake) {
    $version = $script:LlvmVersion
    $destination = Join-Path $Root "LLVM-$version"
    $bin = Join-Path $destination 'bin'
    Assert-PortableDirectory $bin
    if (Test-Path -LiteralPath $destination) {
        if (Test-LlvmBin $bin) { return $bin }
        throw "Invalid LLVM cache. Inspect or move it aside: $destination"
    }
    if ($NoInstall) { throw "LLVM $version missing (-NoInstall)." }
    $ProgressPreference = 'SilentlyContinue'
    $tag = "llvmorg-$version"
    $folder = "clang+llvm-$version-x86_64-pc-windows-msvc"
    $name = "$folder.tar.xz"
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/llvm/llvm-project/releases/tags/$tag" -UseBasicParsing -TimeoutSec 60 -Headers @{'User-Agent'='OpenHashTab-Build-Bootstrapper'}
    $assets = @($release.assets | Where-Object { $_.name -ceq $name })
    if ($release.tag_name -ceq $tag -and -not $release.draft -and -not $release.prerelease -and $assets.Count -eq 0) { Stop-MissingAsset 'LLVM' }
    if ($release.tag_name -cne $tag -or $release.draft -or $release.prerelease -or $assets.Count -ne 1 -or
        -not $assets[0].PSObject.Properties['digest'] -or $assets[0].digest -notmatch '^sha256:[a-f0-9]{64}$') {
        throw "No unambiguous SHA-256 verified Windows x64 LLVM archive for $tag."
    }
    $url = "https://github.com/llvm/llvm-project/releases/download/$tag/" + $name.Replace('+','%2B')
    if ($assets[0].browser_download_url -cnotin @($url,$url.Replace('%2B','+'))) { throw 'Unexpected LLVM release URL.' }
    $archive = Get-VerifiedToolArchive $Root "LLVM-$version.tar.xz" $url $assets[0].digest.Substring(7)
    $stage = New-StagingPath $Root '.kit-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        $ProgressPreference = 'Continue'
        Expand-LlvmKit $CMake $archive $stage $folder
        $kit = Join-Path $stage $folder
        if (-not (Test-LlvmBin (Join-Path $kit 'bin'))) { throw "Extracted LLVM failed validation: $kit" }
        [IO.Directory]::Move($kit,$destination)
    } finally { Clear-BuildTemporaryPath $stage }
    if (-not (Test-LlvmBin $bin)) { throw "LLVM relocation failed: $bin" }
    return $bin
}

function Resolve-Nasm([string] $Root) {
    $destination = Join-Path $Root 'NASM'
    $exe = Join-Path $destination 'nasm.exe'
    $candidates = @(Find-ToolCandidates 'nasm.exe') + @((Join-Path $env:ProgramFiles 'NASM/nasm.exe'),$exe)
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ($candidate -eq $exe) { Assert-PortableDirectory $destination }
        if ([IO.File]::Exists($candidate) -and (Probe-Version $candidate) -match '^NASM version \d+\.\d+') { return $candidate }
    }
    if (Test-Path -LiteralPath $destination) { throw "Invalid NASM cache: $destination" }
    if ($NoInstall) { throw 'NASM missing (-NoInstall).' }
    # Upstream declares no NASM pin. Read only the checksum and version from Scoop Main.
    $ProgressPreference = 'SilentlyContinue'
    $metadata = Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/ScoopInstaller/Main/master/bucket/nasm.json' -UseBasicParsing -TimeoutSec 60
    $version = $metadata.version
    if ($version -notmatch '^\d+\.\d+(?:\.\d+)?$') { throw 'Invalid NASM release version.' }
    $name = "nasm-$version-win64.zip"
    $url = "https://www.nasm.us/pub/nasm/releasebuilds/$version/win64/$name"
    $asset = $metadata.architecture.'64bit'
    if ($asset.url -cne $url) { throw 'Unexpected NASM archive URL.' }
    $archive = Get-VerifiedToolArchive $Root $name $url $asset.hash
    $stage = New-StagingPath $Root '.kit-'
    $pattern = '^NASM version ' + [regex]::Escape($version) + '(?=\s|$)'
    try {
        Expand-ToolZip $archive $stage
        $kit = Join-Path $stage "nasm-$version"
        if (-not (Test-PortableTool (Join-Path $kit 'nasm.exe') $pattern)) { throw 'NASM version mismatch.' }
        [IO.Directory]::Move($kit,$destination)
    } finally { Clear-BuildTemporaryPath $stage }
    if (-not (Test-PortableTool $exe $pattern)) { throw 'NASM relocation failed.' }
    return $exe
}

function Test-OpenHashTabSource([string] $Path) {
    foreach ($relative in @('build_all.ps1','CMakeLists.txt','CMakePresets.json','Setup\Package.wxs','.github\workflows\ci.yml')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path $relative) -PathType Leaf)) { return $false }
    }
    return $true
}

function Assert-OpenHashTabSource([string] $Path) {
    if (-not (Test-OpenHashTabSource $Path)) {
        throw "The directory is not a complete OpenHashTab source checkout: $Path"
    }
}

# Validate a standalone clone before using or updating it. Do not follow a
# different origin, switch branches, overwrite files, or delete directories.
function Assert-StandaloneCheckout([string] $Git, [string] $Path) {
    Assert-OpenHashTabSource $Path
    $top = (Capture $Git @('-C',$Path,'rev-parse','--show-toplevel')).Trim()
    if ([IO.Path]::GetFullPath($top) -ne [IO.Path]::GetFullPath($Path)) {
        throw "The standalone source directory is not a Git repository root: $Path"
    }
    $origin = (Capture $Git @('-C',$Path,'remote','get-url','origin')).Trim()
    if ($origin -notmatch '^https://github\.com/namazso/OpenHashTab(?:\.git)?/?$') {
        throw "The standalone checkout does not use the official OpenHashTab HTTPS origin: $origin. Move it elsewhere or run the script inside the desired checkout."
    }
    $branch = (Capture $Git @('-C',$Path,'symbolic-ref','--short','HEAD')).Trim()
    if ($branch -cne 'master') {
        throw "The standalone checkout is on '$branch', not master. No branch was switched. Run the script inside the desired checkout to build another branch."
    }
}

function Initialize-StandaloneSource([string] $Git, [string] $Path) {
    Step 'Preparing OpenHashTab source'
    $sourceUrl = 'https://github.com/namazso/OpenHashTab.git'
    if (-not (Test-Path -LiteralPath $Path)) {
        # Keep full history and tags for upstream Git-based version generation.
        New-StandaloneCheckout $git $Path $sourceUrl 'master' { param($g,$checkout) Assert-StandaloneCheckout $g $checkout }
    } else {
        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            throw "The standalone clone destination is not a directory: $Path"
        }
        Assert-StandaloneCheckout $Git $Path
        if ($UpdateSource) {
            Update-StandaloneCheckout $git $Path 'master'
            Assert-StandaloneCheckout $Git $Path
        } else {
            Write-Host "Reusing checkout: $Path"
            Write-Host 'Use -UpdateSource to fetch and fast-forward to the latest official master revision.'
        }
    }
}

# Preserve setup diagnostics without masking the original installer exit code.
function Write-VsInstallerDiagnostics([datetime] $Started) {
    try {
        $tempRoot = [IO.Path]::GetTempPath()
        $logs = @(Get-ChildItem -LiteralPath $tempRoot -Filter 'dd_*.log' -File -ErrorAction Stop |
            Where-Object { $_.LastWriteTime -ge $Started.AddMinutes(-1) } |
            Sort-Object -Property LastWriteTime -Descending)
        if ($logs.Count -eq 0) {
            Write-Warning "No recent Visual Studio setup logs found in $tempRoot."
            return
        }
        Write-Host 'Visual Studio setup logs from this attempt:' -ForegroundColor Yellow
        foreach ($log in $logs) { Write-Host "  $($log.FullName)" }
        $archive = Join-Path $tempRoot ('OpenHashTab-VSSetup-' + [guid]::NewGuid().ToString('N') + '.zip')
        Compress-Archive -LiteralPath @($logs | ForEach-Object { $_.FullName }) -DestinationPath $archive -ErrorAction Stop
        Write-Host "Diagnostic archive: $archive" -ForegroundColor Yellow
        Write-Host 'Review the archive for personal information before sharing it.'
    } catch {
        Write-Warning "Unable to collect setup logs automatically: $($_.Exception.Message)"
    }
}

function Get-VcRuntimeVersion([string] $Arch) {
    $view = if ($Arch -eq 'x86') { 'Registry32' } else { 'Registry64' }
    $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view)
    try {
        $key = $hive.OpenSubKey("SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$Arch")
        if ($null -eq $key) { return }
        try {
            if ($key.GetValue('Installed',0) -eq 1) {
                return [version]::new([int]$key.GetValue('Major'),[int]$key.GetValue('Minor'),[int]$key.GetValue('Bld'))
            }
        } finally { $key.Dispose() }
    } finally { $hive.Dispose() }
}

function Test-MissingX86PowerShell {
    return -not [IO.File]::Exists((Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'))
}

function Get-SetupRuntimePlan($Manifest,[string[]] $Architectures) {
    $id = 'Microsoft.VisualCpp.Redist.14.Latest'
    $packages = @($Manifest.packages | Where-Object { $_.id -eq $id })
    foreach ($arch in $Architectures) {
        $items = @($packages | Where-Object { $_.chip -eq $arch })
        if ($items.Count -ne 1 -or $items[0].version -notmatch '^14\.\d+\.\d+(?:\.\d+)?$') {
            throw "Ambiguous Visual C++ runtime metadata for $arch."
        }
        $package = $items[0]
        $version = [version]$package.version
        $target = [version]::new($version.Major,$version.Minor,$version.Build)
        $current = Get-VcRuntimeVersion $arch
        Write-Host "VC++ $arch runtime: installed [$current], setup requires $target"
        if ($current -and $current -ge $target) { continue }
        $name = "VC_redist.$arch.exe"
        $files = @($package.payloads | Where-Object { $_.fileName -ieq $name })
        if ($files.Count -ne 1 -or $files[0].sha256 -notmatch '^[a-f0-9]{64}$') {
            throw "Missing or ambiguous SHA-256 for $name in Visual Studio catalog."
        }
        $url = if ($files[0].PSObject.Properties['url']) { [string]$files[0].url } else { '' }
        [pscustomobject]@{
            Arch=$arch; Target=$target; Name=$name; Url=$url; Hash=$files[0].sha256
            Relative="$id,version=$version,chip=$arch\$name"
        }
    }
}

function Get-SetupRuntimeFile($Package,[string] $Stage) {
    $file = Join-Path $Stage $Package.Name
    $cache = Join-Path $env:ProgramData 'Microsoft\VisualStudio\Packages'
    $layout = Join-Path $Stage 'layout'
    foreach ($dir in @($cache,$layout)) {
        $source = Join-Path $dir $Package.Relative
        if ([IO.File]::Exists($source)) {
            Write-Host "Reusing $source"
            [IO.File]::Copy($source,$file,$false)
            break
        }
    }
    if (-not [IO.File]::Exists($file)) {
        if ($Package.Url -notmatch ('^https://download\.visualstudio\.microsoft\.com/download/pr/[-a-z0-9/]+/' + [regex]::Escape($Package.Name) + '$')) {
            throw "No official download URL for $($Package.Name)."
        }
        Receive-DownloadFile -Uri $Package.Url -Path $file
    }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ine $Package.Hash) { throw "Runtime SHA-256 mismatch: $file" }
    $signature = Get-AuthenticodeSignature -LiteralPath $file
    if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
        $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw "Invalid Microsoft signature for $file." }
    return $file
}

function Install-SetupRuntime($Package,[string] $File) {
    $arch = $Package.Arch
    $current = Get-VcRuntimeVersion $arch
    if ($current -and $current -ge $Package.Target) { return }
    Write-Host "Installing Visual C++ $arch runtime $($Package.Target) directly."
    $process = Start-Process -FilePath $File -ArgumentList '/install /passive /norestart' -WorkingDirectory (Split-Path -Parent $File) -Wait -PassThru
    if ($process.ExitCode -in @(1641,3010)) { throw "Visual C++ $arch requires a restart. Restart Windows and rerun." }
    if ($process.ExitCode -notin @(0,1638)) { throw "Visual C++ $arch setup failed ($($process.ExitCode))." }
    $installed = Get-VcRuntimeVersion $arch
    if (-not $installed -or $installed -lt $Package.Target) { throw "Visual C++ $arch failed post-install verification." }
    Write-Host "Verified Visual C++ $arch runtime $installed."
}

function Get-SetupRuntimeArchitectures($Manifest,[string[]] $SetupArgs) {
    # Walk required edges only. An unqualified runtime targets the x64 host.
    $queue = [Collections.Generic.Queue[string]]::new()
    for ($i=0; $i -lt $SetupArgs.Count-1; $i++) {
        if ($SetupArgs[$i] -eq '--add') { $queue.Enqueue($SetupArgs[$i+1]) }
    }
    $seen = @{}
    $index = @{}
    $redist = 'Microsoft.VisualCpp.Redist.14.Latest'
    foreach ($pkg in $Manifest.packages) {
        $key = $pkg.id
        if ($key -eq $redist) { $key += '/' + $pkg.chip }
        if ($pkg.PSObject.Properties['dependencies']) { $index[$key] += @($pkg.dependencies) }
    }
    while ($queue.Count) {
        $id = $queue.Dequeue()
        if ($seen[$id]) { continue }
        $seen[$id] = $true
        foreach ($deps in $index[$id]) {
            if ($null -eq $deps) { continue }
            foreach ($entry in $deps.PSObject.Properties) {
                $rule = $entry.Value
                if ($null -ne $rule -and $rule.PSObject.Properties['type'] -and $rule.type -in @('Optional','Recommended')) { continue }
                $next = $entry.Name
                if ($next -eq $redist) {
                    $chip = if ($null -ne $rule -and $rule.PSObject.Properties['chip']) { $rule.chip } else { 'x64' }
                    $next += '/' + $chip
                }
                $queue.Enqueue($next)
            }
        }
    }
    foreach ($arch in 'x86','x64') { if ($seen["$redist/$arch"]) { $arch } }
}

function Initialize-VcRuntimes([string] $Bootstrapper,[string] $InstanceRoot,[string[]] $SetupArgs) {
    if ($NoInstall -or $NoVisualStudioChanges -or -not (Test-MissingX86PowerShell)) { return }
    Step 'Windows PowerShell x86 missing - checking Visual C++ runtimes before VS setup'
    $stage = New-StagingPath ([IO.Path]::GetTempPath()) '.kit-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        if ($InstanceRoot) {
            $manifest = Get-VsCatalog $InstanceRoot
        } else {
            # Ask the already authenticated bootstrapper to resolve its own channel.
            # Layout mode downloads files only. Do not execute VCRedistInstall.ps1.
            $layout = Join-Path $stage 'layout'
            $argsText = '--layout "' + $layout + '" --add Microsoft.VisualStudio.Component.VC.Redist.14.Latest --lang en-US --passive --wait --norestart'
            $proc = Start-Process -FilePath $Bootstrapper -ArgumentList $argsText -WorkingDirectory $stage -PassThru -Wait
            if ($proc.ExitCode -ne 0) { throw "Visual Studio runtime layout failed ($($proc.ExitCode))." }
            $manifest = [IO.File]::ReadAllText((Join-Path $layout 'Catalog.json')) | ConvertFrom-Json
        }
        $required = @(Get-SetupRuntimeArchitectures $manifest $SetupArgs)
        if (-not $required.Count) { return }
        $plan = @(Get-SetupRuntimePlan $manifest $required)
        $files = @{}
        foreach ($item in $plan) { $files[$item.Arch] = Get-SetupRuntimeFile $item $stage }
        foreach ($item in $plan) { Install-SetupRuntime $item $files[$item.Arch] }
    } finally { Clear-BuildTemporaryPath $stage }
}

function Run-VsInstaller([string] $Exe, [string[]] $Arguments, [string] $InstanceRoot = '') {
    if ($NoInstall -or $NoVisualStudioChanges) { throw 'Visual Studio installation or modification is disabled.' }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Visual Studio setup requires elevation. Rerun this script from an administrator console, or install the listed components manually.'
    }
    Initialize-VcRuntimes $Exe $InstanceRoot $Arguments
    Write-Host "> $Exe $($Arguments -join ' ')" -ForegroundColor DarkGray
    $started = Get-Date
    $process = Start-Process -FilePath $Exe -ArgumentList $Arguments -WorkingDirectory ([IO.Path]::GetTempPath()) -Wait -PassThru
    if ($process.ExitCode -ne 0) { Write-VsInstallerDiagnostics $started }
    if ($process.ExitCode -in @(1641,3010)) {
        throw 'Visual Studio requires a restart. Restart Windows and rerun this script.'
    }
    if ($process.ExitCode -eq 8006) {
        throw 'Visual Studio Installer detected blocking processes (8006). Close related applications or restart Windows if the processes remain. No process was forcibly terminated.'
    }
    if ($process.ExitCode -eq 1603) {
        throw 'Visual Studio Installer failed (1603). This is a generic setup failure; inspect the setup logs listed above to identify its cause. No automatic retry or repair was attempted.'
    }
    if ($process.ExitCode -ne 0) { throw "Visual Studio Installer failed: $($process.ExitCode). Check the setup logs listed above or in TEMP." }
}

function Get-VisualStudioRoots([switch] $IncludePrerelease, [switch] $IncludeIncomplete) {
    if (-not (Test-Path -LiteralPath $script:VsWhere -PathType Leaf)) { return }
    $arguments = @('-products','*','-version','[17.0,)','-format','json')
    if ($IncludePrerelease) { $arguments += '-prerelease' }
    if ($IncludeIncomplete) { $arguments += '-all' }
    $json = Capture $script:VsWhere $arguments
    $instances = ConvertFrom-Json -InputObject $json
    foreach ($instance in $instances) {
        if ($null -ne $instance -and $instance.installationPath -and (Test-Path -LiteralPath $instance.installationPath -PathType Container)) {
            [string]$instance.installationPath
        }
    }
}

function Get-ToolsetInventory([string] $Root) {
    $toolsetRoot = Join-Path $Root 'VC\Tools\MSVC'
    $toolsets = @()
    if (Test-Path -LiteralPath $toolsetRoot -PathType Container) {
        $toolsets = @(Get-ChildItem -LiteralPath $toolsetRoot -Directory -ErrorAction Stop | Where-Object { $_.Name -match '^\d+(\.\d+)+$' })
    }
    if ($toolsets.Count -eq 0) {
        $required = @(Get-RequiredVcComponents)
        [pscustomobject]@{ Root = $Root; Toolset = ''; Version = [version]'0.0'; Missing = $required; Score = $required.Count }
        return
    }
    foreach ($toolset in $toolsets) {
        $missing = @()
        foreach ($platform in $script:BuildPlatforms) {
            $arch = $platform.ToLowerInvariant()
            $vcId = if ($arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
            $atlId = if ($arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.ATL.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.ATL' }
            if (-not (Test-Path -LiteralPath (Join-Path $toolset.FullName 'include\vcruntime.h') -PathType Leaf)) { $missing += $vcId }
            foreach ($lib in @('msvcrtd.lib','oldnames.lib','libcmt.lib','libcmtd.lib','msvcprt.lib','libcpmt.lib')) {
                if (-not (Test-Path -LiteralPath (Join-Path $toolset.FullName "lib\$arch\$lib") -PathType Leaf)) { $missing += $vcId; break }
            }
            if (-not (Test-Path -LiteralPath (Join-Path $toolset.FullName "atlmfc\lib\$arch\atls.lib") -PathType Leaf) -or -not (Test-Path -LiteralPath (Join-Path $toolset.FullName 'atlmfc\include\atlbase.h') -PathType Leaf)) { $missing += $atlId }
        }
        $missing = @($missing | Select-Object -Unique)
        [pscustomobject]@{ Root = $Root; Toolset = $toolset.FullName; Version = [version]$toolset.Name; Missing = $missing; Score = $missing.Count }
    }
}

function Get-BestToolset([string[]] $Roots) {
    $inventory = @(foreach ($root in $Roots) { Get-ToolsetInventory $root })
    $inventory | Sort-Object -Property @{Expression={$_.Score};Descending=$false},@{Expression={$_.Version};Descending=$true} | Select-Object -First 1
}

function Get-CompleteSdk {
    $root = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10'
    $registry = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots' -Name KitsRoot10 -ErrorAction SilentlyContinue
    if ($null -ne $registry -and $registry.PSObject.Properties['KitsRoot10'] -and $registry.KitsRoot10) { $root = $registry.KitsRoot10 }
    $versions = @(Get-ChildItem -Path (Join-Path $root 'Lib\*') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d+(\.\d+)+$' } | Sort-Object -Property @{Expression={[version]$_.Name};Descending=$true})
    foreach ($version in $versions) {
        $complete = $true
        foreach ($platform in $script:BuildPlatforms) {
            $arch = $platform.ToLowerInvariant()
            foreach ($relative in @("um\$arch\kernel32.lib","um\$arch\user32.lib","ucrt\$arch\ucrt.lib","ucrt\$arch\ucrtd.lib")) {
                if (-not (Test-Path -LiteralPath (Join-Path $version.FullName $relative) -PathType Leaf)) { $complete = $false }
            }
        }
        foreach ($relative in @('um\Windows.h','ucrt\stdio.h','shared\sdkddkver.h')) {
            if (-not (Test-Path -LiteralPath (Join-Path $root "Include\$($version.Name)\$relative") -PathType Leaf)) { $complete = $false }
        }
        if ($complete) { return [pscustomobject]@{ Root=$root; Version=$version.Name } }
    }
}

# Only called when no installed SDK satisfies the selected architectures.
# Use the selected VS instance's local catalog, not another instance's channel.
function Get-VsCatalog([string] $Root) {
    $instances = Capture $script:VsWhere @('-all','-products','*','-prerelease','-format','json') | ConvertFrom-Json
    $matching = @($instances | Where-Object { $_.installationPath.TrimEnd('\') -eq $Root.TrimEnd('\') })
    if ($matching.Count -ne 1 -or $matching[0].instanceId -notmatch '^[A-Za-z0-9_-]+$') {
        throw "Cannot locate the selected Visual Studio instance catalog: $Root"
    }
    $catalog = Join-Path $env:ProgramData "Microsoft\VisualStudio\Packages\_Instances\$($matching[0].instanceId)\catalog.json"
    if (-not (Test-Path -LiteralPath $catalog -PathType Leaf)) { throw "Visual Studio SDK component catalog not found: $catalog. Install a complete Windows SDK using Visual Studio Installer." }
    return (Get-Content -LiteralPath $catalog -Raw | ConvertFrom-Json)
}
function Resolve-SdkComponent([string] $Root) {
    $manifest = Get-VsCatalog $Root
    $choices = @(foreach ($package in $manifest.packages) {
        if ($package.id -match '^Microsoft\.VisualStudio\.Component\.Windows(?:10|11)SDK\.(?<build>\d+)$') {
            [pscustomobject]@{ Id = [string]$package.id; Build = [int]$Matches['build'] }
        }
    })
    if ($choices.Count -eq 0) { throw "No versioned Windows SDK components were found in $Root. Install a complete SDK manually." }
    $selected = $choices | Sort-Object -Property @{Expression={$_.Build};Descending=$true},Id | Select-Object -First 1
    Write-Host "SDK component resolved from the selected Visual Studio catalog: $($selected.Id)"
    return $selected.Id
}

# Choose once. Never switch instances after modifying an installation.
function Get-ExistingVisualStudio {
    # The installer registration state is not a test of a native toolchain.
    # -all also returns instances left incomplete by a cancelled modification.
    $stable = @(Get-VisualStudioRoots -IncludeIncomplete)
    $all = @(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete)
    $normal = @(Get-VisualStudioRoots -IncludePrerelease)
    if ($all.Count -eq 0) {
        if ($VisualStudioPath) { throw "Requested Visual Studio instance was not found: $VisualStudioPath" }
        return
    }

    $candidates = @(foreach ($root in $all) {
        $toolset = Get-BestToolset @($root)
        $isStable = $stable -contains $root
        $isNormal = $normal -contains $root
        $channel = if ($isStable) { 'stable' } else { 'prerelease' }
        $state = if ($isNormal) { 'normal' } else { 'reported only by vswhere -all' }
        $toolsetPath = if ($toolset.Toolset) { $toolset.Toolset } else { '<not found>' }
        Write-Host "Instance: $root ($channel; $state)"
        Write-Host "  MSVC: $toolsetPath"
        if ($toolset.Score -eq 0) {
            Write-Host '  Required MSVC/ATL files found.' -ForegroundColor Green
        } else {
            Write-Host "  Missing components: $($toolset.Missing -join ', ')" -ForegroundColor Yellow
        }
        [pscustomobject]@{
            Root = $root; Stable = $isStable; Normal = $isNormal
            Score = $toolset.Score; Version = $toolset.Version
        }
    })

    if ($VisualStudioPath) {
        $requested = [IO.Path]::GetFullPath($VisualStudioPath).TrimEnd('\')
        $match = @($candidates | Where-Object { $_.Root.TrimEnd('\') -eq $requested })
        if ($match.Count -ne 1) { throw "Requested Visual Studio instance is not registered: $requested" }
        return $match[0].Root
    }

    # Prefer an already complete toolchain over modifying any installation.
    # Stable wins ties; a usable prerelease can be reused without modifying it.
    $complete = @($candidates | Where-Object { $_.Score -eq 0 })
    if ($complete.Count -gt 0) {
        $best = $complete | Sort-Object -Property @{Expression={$_.Stable};Descending=$true},@{Expression={$_.Normal};Descending=$true},@{Expression={$_.Version};Descending=$true},Root | Select-Object -First 1
        return $best.Root
    }
    $eligible = @($candidates | Where-Object { $_.Stable -or $AllowPrerelease })
    if ($eligible.Count -eq 0) {
        throw 'No existing toolchain has all required files. Specify -VisualStudioPath or -AllowPrerelease to authorize modifying a prerelease instance.'
    }
    $best = $eligible | Sort-Object -Property @{Expression={$_.Stable};Descending=$true},@{Expression={$_.Score};Descending=$false},@{Expression={$_.Normal};Descending=$true},@{Expression={$_.Version};Descending=$true},Root | Select-Object -First 1
    return $best.Root
}

function Ensure-ArchitectureDependencies([string] $Root) {
    Step "Checking physical MSVC, ATL and Windows SDK libraries for $($script:BuildPlatforms -join ', ')"
    $requestedComponents = @()
    while ($true) {
        $best = Get-BestToolset @($Root)
        if ($null -eq $best) { throw "No MSVC inventory available for $Root" }
        $sdk = Get-CompleteSdk
        $missing = @($best.Missing)
        if ($null -eq $sdk) {
            if ($NoInstall -or $NoVisualStudioChanges) { throw "No complete Windows SDK found for $($script:BuildPlatforms -join ', '); installation is disabled." }
            $missing += (Resolve-SdkComponent $Root)
        }
        Write-Host "Selected instance: $Root"
        Write-Host "Selected toolset: $($best.Toolset)"
        if ($missing.Count -eq 0) { break }
        # If a component was requested already but its files are still absent,
        # stop rather than repeatedly modifying the same installation.
        $newMissing = @($missing | Where-Object { $requestedComponents -notcontains $_ })
        if ($newMissing.Count -eq 0) { throw "Required libraries are still missing in $Root after installation: $($missing -join ', '). Check this instance in Visual Studio Installer." }
        Write-Host 'Missing components (only these will be requested):' -ForegroundColor Yellow
        foreach ($component in $newMissing) { Write-Host "  $component" }
        if ($NoInstall -or $NoVisualStudioChanges) { throw "Visual Studio changes disabled; missing components in ${Root}: $($missing -join ', ')" }
        if (-not $VisualStudioPath -and -not $AllowPrerelease -and @(Get-VisualStudioRoots -IncludeIncomplete) -notcontains $Root) {
            throw 'The selected prerelease toolchain requires changes. Specify -VisualStudioPath or -AllowPrerelease to authorize them.'
        }
        if (@(Get-VisualStudioRoots -IncludePrerelease) -notcontains $Root) {
            Write-Warning 'This instance is not returned by the normal vswhere query. Its setup state may be incomplete. The installer will check whether modification is possible.'
        }
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        if (-not (Test-Path -LiteralPath $setup -PathType Leaf)) { throw "Visual Studio Installer not found: $setup" }
        $arguments = @('modify','--installPath',('"' + $Root + '"'),'--passive','--norestart')
        foreach ($component in $newMissing) { $arguments += @('--add',$component) }
        Run-VsInstaller $setup $arguments -InstanceRoot $Root
        $requestedComponents += $newMissing
    }
    Write-Host "MSVC toolset: $($best.Toolset)" -ForegroundColor Green
    Write-Host "Windows SDK: $($sdk.Root) ($($sdk.Version))" -ForegroundColor Green
    $env:OPENHASHTAB_VCTOOLS = $best.Toolset
    $env:OPENHASHTAB_SDKROOT = $sdk.Root
    $env:OPENHASHTAB_SDKVERSION = $sdk.Version
    $sdkInclude = Join-Path $sdk.Root "Include\$($sdk.Version)"
    $env:INCLUDE = (@((Join-Path $best.Toolset 'include'), (Join-Path $best.Toolset 'atlmfc\include')) + @(foreach ($dir in @('ucrt','shared','um','winrt','cppwinrt')) { $candidate = Join-Path $sdkInclude $dir; if (Test-Path -LiteralPath $candidate -PathType Container) { $candidate } })) -join ';'
    return $Root
}

function Ensure-VisualStudio {
    Step 'Checking existing Visual Studio installations'
    $script:VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $existing = Get-ExistingVisualStudio
    if ($existing) {
        Write-Host "Selected Visual Studio instance: $existing"
        return $existing
    }
    # Never install a second instance when a registered instance needs attention.
    if (Test-Path -LiteralPath $script:VsWhere -PathType Leaf) {
        $registered = Capture $script:VsWhere @('-all','-products','*','-prerelease','-format','json')
        if (@($registered | ConvertFrom-Json | Where-Object { $_ }).Count -gt 0) {
            throw 'Visual Studio is registered but no usable VS 2022 or newer instance was found. Check Visual Studio Installer; no changes were made.'
        }
    }
    if ($NoInstall -or $NoVisualStudioChanges) { throw 'No Visual Studio instance found; installation is disabled.' }
    $components = @(Get-RequiredVcComponents) + @(
        'Microsoft.VisualStudio.Component.VC.CMake.Project'
    )
    $add = @()
    foreach ($component in $components) { $add += @('--add', $component) }
    $bootstrapper = Join-Path $env:TEMP ('vs_buildtools_' + [guid]::NewGuid().ToString('N') + '.exe')
    if (Test-Path -LiteralPath $bootstrapper) { throw 'Unexpected installer staging collision.' }
    try {
        $url = 'https://aka.ms/vs/stable/vs_buildtools.exe'
        Receive-DownloadFile -Uri $url -Path $bootstrapper
        $signature = Get-AuthenticodeSignature -LiteralPath $bootstrapper
        $signer = if ($null -ne $signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '<none>' }
        if ($signature.Status -ne 'Valid' -or $signer -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
            throw "Visual Studio bootstrapper signature verification failed. URL: $url; Status: $($signature.Status); Detail: $($signature.StatusMessage); Signer: $signer"
        }
        Run-VsInstaller $bootstrapper (@('--passive','--wait','--norestart','--add','Microsoft.VisualStudio.Workload.VCTools') + $add)
    } finally {
        if (Test-Path -LiteralPath $bootstrapper) { Remove-Item -LiteralPath $bootstrapper -Force }
    }
    $path = Get-ExistingVisualStudio
    if (-not $path) { throw 'Visual Studio Build Tools were not detected after installation.' }
    return $path
}

function Get-InstallerRoot([string] $Repository, [bool] $StandaloneMode) {
    if (-not $StandaloneMode) { return (Join-Path $Repository 'build\installer') }
    $parent = [IO.Directory]::GetParent($Repository)
    if ($null -eq $parent) { throw 'The source checkout must have a parent directory for installer output.' }
    $root = Join-Path $parent.FullName 'OpenHashTab-build'
    if ($root -ieq $Repository) { throw 'Installer output cannot be the source directory.' }
    if (Test-Path -LiteralPath $root) {
        $item = Get-Item -LiteralPath $root -Force
        if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected an ordinary output directory: $root"
        }
    }
    return $root
}

function Get-InstallerResults([string] $Directory) {
    foreach ($platform in $script:InstallerPlatforms) {
        foreach ($scope in @('User','Machine')) {
            $name = "OpenHashTab_${scope}_${platform}.msi"
            $msi = Join-Path $Directory $name
            if (-not (Test-Path -LiteralPath $msi -PathType Leaf)) { throw "Missing installer: $msi" }
            $file = Get-Item -LiteralPath $msi -Force
            if (-not $file.Length -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Invalid installer: $msi"
            }
            $hash = (Get-FileHash -LiteralPath $msi -Algorithm SHA256 -ErrorAction Stop).Hash
            [pscustomobject]@{ Name = $name; Bytes = $file.Length; Hash = $hash }
        }
    }
}

function Publish-Installers([string] $Repository, [bool] $StandaloneMode) {
    $root = Get-InstallerRoot $Repository $StandaloneMode
    if (-not $StandaloneMode) {
        # Leave the upstream MSI assignment and all in-tree files in place.
        Invoke-UpstreamBuildPS51 $Repository
        Step 'Checking installers'
        $results = @(Get-InstallerResults $root)
        $final = $root
    } else {
        [void][IO.Directory]::CreateDirectory($root)
        $stage = New-StagingPath $root '.staging-'
        New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
        try {
            Invoke-UpstreamBuildPS51 $Repository $stage
            Step 'Checking installers'
            $results = @(Get-InstallerResults $stage)
            $ready = Join-Path $stage 'ready'
            New-Item -ItemType Directory -Path $ready -ErrorAction Stop | Out-Null
            foreach ($result in $results) {
                [IO.File]::Move((Join-Path $stage $result.Name),(Join-Path $ready $result.Name))
            }
            $final = Get-BuildOutputPath $root
            [IO.Directory]::Move($ready,$final)
        } finally {
            Clear-BuildTemporaryPath $stage
        }
    }
    Step 'Build completed'
    Write-Host "Output: $final" -ForegroundColor Green
    foreach ($result in $results) {
        Write-Host ('{0} ({1:N0} bytes)' -f (Join-Path $final $result.Name),$result.Bytes) -ForegroundColor Green
        Write-Host "  SHA256: $($result.Hash)"
    }
}

# Convert the upstream script without modifying the repository.
function Invoke-UpstreamBuildPS51([string] $RepositoryPath, [string] $InstallerStage) {
    $upstream = Join-Path $RepositoryPath 'build_all.ps1'
    $source = Get-Content -LiteralPath $upstream -Raw
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput(
        $source, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -ne 0) {
        throw "The upstream build script cannot be parsed by PowerShell 5.1: $($parseErrors[0].Message)"
    }

    # Fail closed if upstream introduces commands that have not been reviewed.
    $knownCommands = @('Resolve-Path', 'Push-Location', 'Pop-Location', 'Add-Signature', 'cmake', 'wix')
    $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($command in $commands) {
        $name = $command.GetCommandName()
        if ($knownCommands -contains $name) { continue }
        if ($command.Extent.Text -ceq '& $Env:AUTHENTICODE_SIGN $File.Path') { continue }
        throw "Unrecognized upstream command; compatibility adapter requires review: $($command.Extent.Text)"
    }

    $nativeWrapper = @'
# CMake can omit quotes around paths with parentheses when there are no spaces.
# Handle both standard rules and custom COMMAND entries after every configure.
function Protect-NinjaToolPaths([string] $Platform) {
    if ($Platform -notin @('x86','x64','ARM64')) { throw "Unexpected preset: $Platform" }
    $utf8 = [Text.UTF8Encoding]::new($false,$true)
    foreach ($relative in @('CMakeFiles/rules.ninja','build.ninja')) {
        $path = (Get-Location).ProviderPath
        foreach ($part in (@('build',$Platform) + ($relative -split '/'))) {
            $path = Join-Path $path $part
            if (-not (Test-Path -LiteralPath $path)) { break }
            if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing to edit linked Ninja output: $path"
            }
        }
        if (-not [IO.File]::Exists($path)) { continue }
        $original = $utf8.GetString([IO.File]::ReadAllBytes($path))
        if ($original -notmatch '(?m)^# CMAKE generated file: DO NOT EDIT!') { continue }
        $updated = [regex]::Replace($original, '(?im)^[ \t]*command[ \t]*=[^\r\n]*', [Text.RegularExpressions.MatchEvaluator]{
            param($line)
            $command = $line.Value
            if (-not $command.Contains('(') -and -not $command.Contains(')')) { return $command }
            # The outer cmd /C quotes delimit the command, not the individual paths.
            $shell = [regex]::Match($command,'(?i)^(.*?\bcmd(?:\.exe)?"?\s+(?:/\w+\s+)*/c\s+")(.+)("[ \t]*)$')
            if ($shell.Success) { $command = $shell.Groups[2].Value }
            # Skip quoted strings. Preserve /out:, @, other switch prefixes and Ninja's escaped drive colon.
            $token = '(?i)"[^"]*"|(?<!\S)(?<prefix>@|[-/][a-z0-9_-]+[:=]|-I|-L)?(?<file>[a-z]\$?:[\\/][^\s"<>|&]*[()][^\s"<>|&]*)(?=\s|$)'
            $result = [regex]::Replace($command,$token,[Text.RegularExpressions.MatchEvaluator]{
                param($item)
                if (-not $item.Groups['file'].Success) { return $item.Value }
                return $item.Groups['prefix'].Value + '"' + $item.Groups['file'].Value + '"'
            })
            if ($shell.Success) { return $shell.Groups[1].Value + $result + $shell.Groups[3].Value }
            return $result
        })
        if ($updated -ceq $original) { continue }
        $temp = Join-Path ([IO.Path]::GetDirectoryName($path)) ('.n-' + [guid]::NewGuid().ToString('N').Substring(0,12) + '.tmp')
        try {
            [IO.File]::WriteAllText($temp,$updated,$utf8)
            [IO.File]::Replace($temp,$path,[System.Management.Automation.Language.NullString]::Value)
            Write-Host "Quoted paths containing parentheses in $path"
        } finally {
            if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
        }
    }
}

# Windows PowerShell 5.1 does not stop automatically on a native exit code.
function Invoke-CheckedNative {
    $executable = [string]$args[0]
    $nativeArguments = @($args | Select-Object -Skip 1)
    # Pin the selected MSVC and SDK for every architecture, including existing caches.
    if ($executable -eq 'cmake' -and $nativeArguments.Count -eq 2 -and $nativeArguments[0] -eq '--preset') {
        $platform = $nativeArguments[1]
        $vc = $env:OPENHASHTAB_VCTOOLS.Replace('\','/')
        $sdk = $env:OPENHASHTAB_SDKROOT.Replace('\','/')
        $version = $env:OPENHASHTAB_SDKVERSION
        $compileFlags = '/vctoolsdir "' + $vc + '" /winsdkdir "' + $sdk + '" /winsdkversion ' + $version
        $linkFlags = '/vctoolsdir:"' + $vc + '" /winsdkdir:"' + $sdk + '" /winsdkversion:' + $version
        $cache = Join-Path ([IO.Path]::GetTempPath()) ('OpenHashTab-cache-' + [guid]::NewGuid().ToString('N') + '.cmake')
        try {
            # Keep CMake's existing/default flags and replace only our own previous suffix.
            # CMake loads the existing cache before processing -C.
            $lines = @(
                'function(oht_append_flags name extra)'
                '  set(marker "OHT_EXTRA_${name}")'
                '  if(DEFINED CACHE{${name}})'
                '    set(base "$CACHE{${name}}")'
                '    if(DEFINED CACHE{${marker}})'
                '      string(REPLACE "$CACHE{${marker}}" "" base "${base}")'
                '    else()'
                '      # Remove flags produced by the previous compatibility script, if present.'
                '      string(REGEX REPLACE [=[/vctoolsdir(:| )[ ]*"[^"]*"[ ]*/winsdkdir(:| )[ ]*"[^"]*"[ ]*/winsdkversion(:| )[ ]*[0-9.]+]=] "" base "${base}")'
                '    endif()'
                '    string(STRIP "${base}" base)'
                '    string(STRIP "${base} ${extra}" base)'
                '    set(${name} "${base}" CACHE STRING "Compiler or linker flags" FORCE)'
                '  else()'
                '    set(${name}_INIT "${${name}_INIT} ${extra}" CACHE STRING "Initial compiler or linker flags" FORCE)'
                '  endif()'
                '  set(${marker} "${extra}" CACHE INTERNAL "OpenHashTab adapter flags" FORCE)'
                'endfunction()'
            )
            foreach ($name in @('CMAKE_C_FLAGS','CMAKE_CXX_FLAGS','CMAKE_ASM_FLAGS')) { $lines += "oht_append_flags($name [==[$compileFlags]==])" }
            foreach ($name in @('CMAKE_EXE_LINKER_FLAGS','CMAKE_SHARED_LINKER_FLAGS','CMAKE_MODULE_LINKER_FLAGS')) { $lines += "oht_append_flags($name [==[$linkFlags]==])" }
            [IO.File]::WriteAllLines($cache, [string[]]$lines, [Text.UTF8Encoding]::new($false))
            Write-Host "Configuring $platform with Windows SDK $version and MSVC $vc"
            & $executable @nativeArguments -C $cache
            $nativeExitCode = $LASTEXITCODE
            if ($nativeExitCode -eq 0) { Protect-NinjaToolPaths $platform }
        } finally { Remove-Item -LiteralPath $cache -Force }
    } else {
        & $executable @nativeArguments
        $nativeExitCode = $LASTEXITCODE
    }
    if ($nativeExitCode -ne 0) {
        throw "Native command failed: $executable (exit code $nativeExitCode)"
    }
}
'@

    # Require exactly the expected upstream constructs before adapting them.
    $versionPattern = '(?im)^[ \t]*#Requires[ \t]+-Version[ \t]+' + [regex]::Escape($script:UpstreamPowerShellVersion) + '[ \t]*(?=\r?$)'
    $preferencePattern = '(?m)^[ \t]*\$PSNativeCommandUseErrorActionPreference[ \t]*=[ \t]*\$true[ \t]*(?=\r?$)'
    $rootPattern = '(?m)^[ \t]*Push-Location[ \t]+\$PSScriptRoot[ \t]*(?=\r?$)'
    $cmakePattern = '(?m)^([ \t]*)cmake(?=[ \t])'
    $wixPattern = '(?m)^([ \t]*)wix(?=[ \t])'
    $signPattern = '(?m)^([ \t]*)&[ \t]+\$Env:AUTHENTICODE_SIGN(?=[ \t])'
    $platformPattern = '(?m)^[ \t]*\$Platforms[ \t]*=[ \t]*"x86"[ \t]*,[ \t]*"x64"[ \t]*,[ \t]*"ARM64"[ \t]*(?=\r?$)'
    $msiPattern = '(?m)^[ \t]*\$Msi[ \t]*=[ \t]*' + [regex]::Escape('"build\installer\OpenHashTab_${Scope}_$Platform.msi"') + '[ \t]*(?=\r?$)'
    $checks = @(
        @{ Pattern = $msiPattern; Count = 1; Name = 'MSI output path' }
        @{ Pattern = $platformPattern; Count = 1; Name = 'platform declaration' }
        @{ Pattern = $versionPattern; Count = 1; Name = 'PowerShell version requirement' }
        @{ Pattern = $preferencePattern; Count = 1; Name = 'native error preference' }
        @{ Pattern = $rootPattern; Count = 1; Name = 'repository location' }
        @{ Pattern = $cmakePattern; Count = 2; Name = 'CMake commands' }
        @{ Pattern = $wixPattern; Count = 2; Name = 'WiX commands' }
        @{ Pattern = $signPattern; Count = 1; Name = 'signing command' }
    )
    foreach ($check in $checks) {
        if ([regex]::Matches($source, $check.Pattern).Count -ne $check.Count) {
            throw "Unexpected upstream script structure: $($check.Name). No build was started."
        }
    }
    if ($InstallerStage) {
        # Redirect the single assignment shared by WiX, validation and signing.
        $stageLiteral = "'" + $InstallerStage.Replace("'", "''") + "'"
        $assignment = '            $Msi = Join-Path -Path ' + $stageLiteral + ' -ChildPath "OpenHashTab_${Scope}_$Platform.msi"'
        $source = [regex]::Replace($source, $msiPattern, $assignment.Replace('$', '$$'))
    }
    $buildLiteral = ($script:BuildPlatforms | ForEach-Object { "'$_'" }) -join ', '
    $installerLiteral = ($script:InstallerPlatforms | ForEach-Object { "'$_'" }) -join ', '
    $platformDeclaration = '$Platforms = @(' + $buildLiteral + ')' + "`r`n" + '$InstallerPlatforms = @(' + $installerLiteral + ')'
    $source = [regex]::Replace($source, $platformPattern, $platformDeclaration.Replace('$', '$$'))
    $source = [regex]::Replace($source, $versionPattern, '#Requires -Version 5.1')
    $source = [regex]::Replace($source, $preferencePattern, $nativeWrapper.Replace('$', '$$'))
    # The temporary file lives outside the repository. Preserve the original working directory.
    $rootLiteral = "'" + $RepositoryPath.Replace("'", "''") + "'"
    $source = [regex]::Replace($source, $rootPattern, (("Push-Location -LiteralPath $rootLiteral").Replace('$', '$$')))
    $source = [regex]::Replace($source, $cmakePattern, '$1Invoke-CheckedNative cmake')
    $source = [regex]::Replace($source, $wixPattern, '$1Invoke-CheckedNative wix')
    foreach ($extension in $script:RequiredWixExtensions) {
        $pattern = '(?im)(^[ \t]*-ext[ \t]+)' + [regex]::Escape($extension) + '(?=[ \t\r\n]|$)'
        $reference = "$extension/$($script:WixExtensions[$extension])"
        if ([regex]::Matches($source, $pattern).Count -lt 1) { throw "Missing WiX extension reference in the temporary build: $extension" }
        $source = [regex]::Replace($source, $pattern, ('${1}' + $reference))
    }
    $source = [regex]::Replace($source, $signPattern, '$1Invoke-CheckedNative $$Env:AUTHENTICODE_SIGN')
    $loopPattern = '(?m)^([ \t]*)foreach \(\$Platform in \$Platforms\) \{[ \t]*(?=\r?$)'
    $loops = [regex]::Matches($source, $loopPattern)
    if ($loops.Count -ne 2) { throw 'Unexpected platform loop structure in upstream script.' }
    # The second loop packages only the selected MSI targets.
    $packagingLoop = $loops[1]
    $source = $source.Remove($packagingLoop.Index, $packagingLoop.Length).Insert($packagingLoop.Index, $packagingLoop.Value.Replace('$Platforms', '$InstallerPlatforms'))
    $loop = [regex]::Match($source, $loopPattern)
    $preflight = '    # Verify all target toolchains before starting the first build.' + "`r`n" + '    foreach ($PreflightPlatform in $Platforms) {' + "`r`n" + '        Invoke-CheckedNative cmake --preset $PreflightPlatform' + "`r`n" + '    }' + "`r`n"
    $source = $source.Insert($loop.Index, $preflight)

    # Parse the adapted script again before writing or executing it.
    $tokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseInput(
        $source, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -ne 0) {
        throw "Adapted script has syntax errors: $($parseErrors[0].Message)"
    }

    $tempScript = Join-Path ([IO.Path]::GetTempPath()) ('OpenHashTab-build-' + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        Set-Content -LiteralPath $tempScript -Value $source -Encoding UTF8
        Write-Host "Temporary compatibility script: $tempScript"
        $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Run $windowsPowerShell @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$tempScript)
    } finally {
        if (Test-Path -LiteralPath $tempScript -PathType Leaf) {
            Remove-Item -LiteralPath $tempScript -Force
        }
    }
}

try {
    if ($PSVersionTable.PSVersion -lt [version]'5.1') { throw 'PowerShell 5.1 or later is required.' }
    if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Run this script in 64-bit PowerShell on x64 Windows.' }
    $scriptDirectory = [IO.Path]::GetFullPath($PSScriptRoot)
    $standalone = -not (Test-OpenHashTabSource $scriptDirectory)
    if ($standalone) {
        # A partial in-tree checkout must not silently become a nested clone.
        if ((Test-Path -LiteralPath (Join-Path $scriptDirectory 'build_all.ps1')) -or
            (Test-Path -LiteralPath (Join-Path $scriptDirectory 'Setup\Package.wxs')) -or
            (Test-Path -LiteralPath (Join-Path $scriptDirectory 'CMakePresets.json'))) {
            Assert-OpenHashTabSource $scriptDirectory
        }
        $repo = Join-Path $scriptDirectory 'OpenHashTab'
    } else {
        $repo = $scriptDirectory
        if ($UpdateSource) { throw '-UpdateSource is available only in standalone mode; update your local checkout manually.' }
    }
    if ($repo -match '\s') { throw "The current upstream NASM rules require a repository path without whitespace: $repo" }
    $installerRoot = Get-InstallerRoot $repo $standalone
    if ($standalone -and (Test-Path -LiteralPath $repo)) { Assert-OpenHashTabSource $repo }
    $tools = Join-Path (Split-Path -Parent $repo) 'OpenHashTab-toolchain'
    if ($tools -ieq $repo) { throw 'The toolchain directory cannot be the source directory.' }
    Assert-PortableDirectory $tools
    $script:InstallerPlatforms = @(Select-BuildPlatforms)
    if ($script:InstallerPlatforms.Count -eq 0) {
        $skipPause = $true
        $exitCode = 0
        exit 0
    }
    $script:BuildPlatforms = @(Get-RequiredBuildPlatforms $script:InstallerPlatforms)
    foreach ($platform in $script:InstallerPlatforms) {
        $leaf = "OpenHashTab_Machine_$platform.msi"
        if ($standalone) {
            # Include the longest temporary path, including the ready directory.
            Assert-WindowsFilePath "$installerRoot\.staging-$('x' * 12)\ready\$leaf"
        } else { Assert-WindowsFilePath "$installerRoot\$leaf" }
    }

    if (-not (Confirm-Build $repo $standalone)) {
        $skipPause = $true
        $exitCode = 0
        Write-Host 'Build cancelled.'
        exit 0
    }

    Step 'Checking prerequisites'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Upstream derives version information from Git tags when metadata exists.
    $git = ''
    if (-not $NoInstall -or [IO.Directory]::Exists($tools)) {
        [void][IO.Directory]::CreateDirectory($tools)
        $cacheLock = Acquire-Lock (Join-Path $tools '.bootstrapper.lock')
    }
    $sourceLock = Get-SourceLock $repo 'OpenHashTab-Build-Bootstrapper'
    if ($standalone -or (Test-Path -LiteralPath (Join-Path $repo '.git'))) {
        $git = Ensure-Git $tools
    }
    if ($standalone) { Initialize-StandaloneSource $git $repo }
    Assert-OpenHashTabSource $repo
    Read-RepositoryRequirements $repo
    $vs = Ensure-VisualStudio
    $vs = Ensure-ArchitectureDependencies $vs
    Write-Host "Visual Studio: $vs"

    $cmakeCandidates = @()
    $ninjaDirectories = @()
    foreach ($root in (@($vs) + @(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete) | Select-Object -Unique)) {
        $candidate = Join-Path $root 'Common7\IDE\CommonExtensions\Microsoft\CMake'
        $cmakeCandidates += (Join-Path $candidate 'CMake\bin\cmake.exe')
        $ninjaDirectories += (Join-Path $candidate 'Ninja')
    }
    $cmakeCandidates += @(Find-ToolCandidates 'cmake.exe')
    $cmakeCandidates += (Join-Path $env:ProgramFiles 'CMake\bin\cmake.exe')
    $cmake = $null
    foreach ($candidate in ($cmakeCandidates | Where-Object { $_ } | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $versionText = Probe-Version $candidate
            if ($versionText -match 'cmake version (\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge $script:CMakeMinimum) { $cmake = $candidate; break }
        }
    }
    if (-not $cmake) {
        Install-FallbackPackage 'Kitware.CMake'
        $cmake = Resolve-Tool 'cmake.exe' 'Kitware.CMake' (Join-Path $env:ProgramFiles 'CMake\bin')
    }
    Add-ToolPath (Split-Path -LiteralPath $cmake)
    foreach ($dir in $ninjaDirectories) {
        if (Test-Path -LiteralPath (Join-Path $dir 'ninja.exe') -PathType Leaf) { Add-ToolPath $dir; break }
    }
    $ninja = Resolve-Tool 'ninja.exe' 'Ninja-build.Ninja' (Join-Path $env:ProgramFiles 'Ninja')
    Write-Host "CMake executable: $cmake"
    Write-Host "Ninja executable: $ninja"
    $cmakeVersion = Capture $cmake @('--version')
    if ($cmakeVersion -notmatch 'cmake version (\d+\.\d+\.\d+)') { throw 'Cannot determine CMake version.' }
    if ([version]$Matches[1] -lt $script:CMakeMinimum) { throw "CMake $script:CMakeMinimum or newer is required." }
    Write-Host $cmakeVersion

    Step "Checking LLVM $script:LlvmVersion"
    $llvmDir = $null
    $standardLlvm = Join-Path $env:ProgramFiles 'LLVM\bin'
    $llvmCandidates = @($standardLlvm)
    $llvmCandidates += @(Find-ToolCandidates 'clang-cl.exe' | ForEach-Object { [IO.Path]::GetDirectoryName($_) })
    foreach ($candidate in ($llvmCandidates | Select-Object -Unique)) {
        if (Test-LlvmBin $candidate) { $llvmDir = $candidate; break }
    }
    if (-not $llvmDir) {
        try { $llvmDir = Get-PortableLlvm $tools $cmake }
        catch {
            if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
            Write-Warning $_.Exception.Message
            Install-FallbackPackage 'LLVM.LLVM' $script:LlvmVersion
            foreach ($candidate in (@($standardLlvm) + @(Find-ToolCandidates 'clang-cl.exe' | ForEach-Object { [IO.Path]::GetDirectoryName($_) }))) {
                if (Test-LlvmBin $candidate) { $llvmDir = $candidate; break }
            }
            if (-not $llvmDir) { throw "Required LLVM $script:LlvmVersion unavailable after WinGet installation." }
        }
    }
    Add-ToolPath $llvmDir
    foreach ($name in @('clang-cl.exe','lld-link.exe','llvm-rc.exe','llvm-readobj.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $llvmDir $name) -PathType Leaf)) { throw "Missing LLVM executable: $name in $llvmDir" }
    }
    $clangVersion = Capture (Join-Path $llvmDir 'clang-cl.exe') @('--version')
    $lldVersion = Capture (Join-Path $llvmDir 'lld-link.exe') @('--version')
    if ($clangVersion -notmatch $script:LlvmVersionPattern -or $lldVersion -notmatch $script:LldVersionPattern) { throw "LLVM $script:LlvmVersion is required by the local CI pin. Install that version side-by-side or make it available on PATH; existing installations are not forcibly replaced." }
    Write-Host $clangVersion
    Write-Host $lldVersion

    try { $nasm = Resolve-Nasm $tools }
    catch {
        if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning $_.Exception.Message
        Install-FallbackPackage 'NASM.NASM'
        $nasm = $null
        foreach ($candidate in (@(Find-ToolCandidates 'nasm.exe') + @((Join-Path $env:ProgramFiles 'NASM/nasm.exe'),(Join-Path $env:LOCALAPPDATA 'bin/NASM/nasm.exe')))) {
            if ([IO.File]::Exists($candidate) -and (Probe-Version $candidate) -match '^NASM version \d+\.\d+') { $nasm = $candidate; break }
        }
        if (-not $nasm) { throw 'NASM unavailable after WinGet installation.' }
    }
    Add-ToolPath (Split-Path -LiteralPath $nasm)
    Run $nasm @('--version')
    Run $ninja @('--version')

    Step 'Checking .NET SDK and WiX'
    # Reuse an existing compatible WiX before installing a private copy.
    $wix = $null
    $globalWix = Join-Path $env:USERPROFILE '.dotnet\tools\wix.exe'
    $wixDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "OpenHashTab\build-tools\wix-$script:WixVersion"
    $privateWix = Join-Path $wixDir 'wix.exe'
    $candidates = @(Find-ToolCandidates 'wix.exe') + @($globalWix, $privateWix)
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            if ((Probe-Version $candidate) -match $script:WixVersionPattern) {
                $wix = $candidate
                break
            }
        }
    }
    if (-not $wix) {
        if ($NoInstall) { throw "WiX $script:WixVersion is unavailable; installation disabled by -NoInstall." }
        $dotnet = Resolve-Tool 'dotnet.exe' 'Microsoft.DotNet.SDK.10' "$env:ProgramFiles\dotnet"
        $sdks = Capture $dotnet @('--list-sdks')
        $runtimes = Capture $dotnet @('--list-runtimes')
        $hasSdk6To8 = $sdks -match '(?m)^[6-8]\.'
        $hasSdk9Plus = $sdks -match '(?m)^(9|[1-9][0-9]+)\.'
        $hasRuntime6 = $runtimes -match '(?m)^Microsoft\.NETCore\.App 6\.'
        if (-not $hasSdk9Plus -and -not ($hasSdk6To8 -and $hasRuntime6)) {
            Install-FallbackPackage 'Microsoft.DotNet.SDK.10'
            $sdks = Capture $dotnet @('--list-sdks')
            $hasSdk9Plus = $sdks -match '(?m)^(9|[1-9][0-9]+)\.'
            if (-not $hasSdk9Plus) { throw 'Install .NET SDK 9 or newer to provision WiX with runtime roll-forward.' }
        }
        New-Item -ItemType Directory -Path $wixDir -Force | Out-Null
        $wix = $privateWix
        if (Test-Path -LiteralPath $wix -PathType Leaf) {
            throw "A private WiX installation exists but could not be used: $wix. Repair or remove that private installation before retrying."
        } else {
            $arguments = @('tool','install','wix','--tool-path',$wixDir,'--version',$script:WixVersion)
            if ($hasSdk9Plus) { $arguments += '--allow-roll-forward' }
            Run-NuGetProvisioning -Exe $dotnet -Arguments $arguments -UseConfigFile
        }
    }
    Add-ToolPath (Split-Path -LiteralPath $wix)
    $wixVersion = Capture $wix @('--version')
    if ($wixVersion -notmatch $script:WixVersionPattern) { throw "Unexpected WiX version: $wixVersion" }
    $extensions = Get-WixExtensions $wix
    foreach ($extension in $script:RequiredWixExtensions) {
        $extensionVersion = $script:WixExtensions[$extension]
        $reference = "$extension/$extensionVersion"
        # Match a complete, healthy extension entry; do not accept '(damaged)'.
        $pattern = '(?im)^[ \t]*' + [regex]::Escape($extension) + '[ \t]+' + [regex]::Escape($extensionVersion) + '[ \t]*\r?$'
        if ($extensions -notmatch $pattern) {
            if ($NoInstall) { throw "Missing WiX extension: $reference. Installation disabled by -NoInstall." }
            Run-NuGetProvisioning -Exe $wix -Arguments @('extension','add','--global',$reference)
            $extensions = Get-WixExtensions $wix
            if ($extensions -notmatch $pattern) { throw "WiX extension was not detected after installation: $reference" }
        }
    }
    Run $wix @('extension','list','--global')

    Step 'Building current repository checkout'
    Push-Location -LiteralPath $repo
    try {
        if ($git -and (Test-Path -LiteralPath '.git')) {
            Run $git @('log','-1','--oneline')
            Run $git @('status','--short','--untracked-files=no')
        }
        Step "Building $($script:BuildPlatforms -join ", ") using a temporary PowerShell 5.1 adaptation"
        Publish-Installers $repo $standalone
    } finally { Pop-Location }
    $exitCode = 0

} catch {
    Write-BuildFailure $_
} finally {
    # Restore process environment even when invoked from an existing shell.
    if ($null -ne $sourceLock) { $sourceLock.Dispose() }
    if ($null -ne $cacheLock) { $cacheLock.Dispose() }
    $env:Path = $originalPath
    [Environment]::SetEnvironmentVariable('INCLUDE', $originalInclude, 'Process')
    [Environment]::SetEnvironmentVariable('OPENHASHTAB_VCTOOLS', $originalVcTools, 'Process')
    [Environment]::SetEnvironmentVariable('OPENHASHTAB_SDKROOT', $originalSdkRoot, 'Process')
    [Environment]::SetEnvironmentVariable('OPENHASHTAB_SDKVERSION', $originalSdkVersion, 'Process')
    [Net.ServicePointManager]::SecurityProtocol = $originalSecurityProtocol
    Wait-BuildExit ($NoPause -or $skipPause)
}
exit $exitCode
