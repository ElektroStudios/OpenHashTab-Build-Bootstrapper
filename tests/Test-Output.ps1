#Requires -Version 5.1
# Load definitions only. No bootstrapper entry point, network, BITS service or installation.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/openhashtab_build_bootstrapper.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($fn in $ast.EndBlock.Statements) {
    if ($fn -is [System.Management.Automation.Language.FunctionDefinitionAst]) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
function Invoke-UpstreamBuildPS51([string] $RepositoryPath, [string] $InstallerStage) {
    if ($InstallerStage -like "$RepositoryPath/*") { throw 'Output is inside source' }
    if (-not $InstallerStage) {
        $InstallerStage = Join-Path $RepositoryPath 'build/installer'
        [void][IO.Directory]::CreateDirectory($InstallerStage)
    }
    foreach ($arch in @('x86','x64','ARM64')) {
        foreach ($scope in @('User','Machine')) {
            if ($fail -and $scope -eq 'Machine') { continue }
            $name = "OpenHashTab_${scope}_${arch}.msi"
            [IO.File]::WriteAllText((Join-Path $InstallerStage $name),$name)
        }
    }
    [IO.File]::WriteAllText((Join-Path $InstallerStage 'extra.wixpdb'),'debug')
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('oht-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $dir 'OpenHashTab'
$old = Join-Path $repo 'build/installer/OpenHashTab_Machine_x64.msi'
try {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($old))
    [IO.File]::WriteAllText($old,'old')
    $root = Get-InstallerRoot $repo $true
    if ($root -ne (Join-Path $dir 'OpenHashTab-build') -or (Test-Path -LiteralPath $root)) { throw 'Unexpected output preview' }
    $script:InstallerPlatforms = @('x64')
    $fail = $false
    Publish-Installers $repo $true
    $first = @(Get-ChildItem -LiteralPath $root -Force)
    if ($first.Count -ne 1 -or $first[0].Name -notmatch '^\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d-\d{3}$') { throw 'Unexpected folder' }
    $files = @(Get-ChildItem -LiteralPath $first[0].FullName -Force)
    if ($files.Count -ne 2 -or $files.Name -notcontains 'OpenHashTab_User_x64.msi' -or
        $files.Name -notcontains 'OpenHashTab_Machine_x64.msi') { throw 'Unexpected MSI set' }
    $fail = $true
    try { Publish-Installers $repo $true; throw 'Missing MSI accepted' }
    catch { if ($_.Exception.Message -notlike 'Missing installer:*') { throw } }
    if (@(Get-ChildItem -LiteralPath $root -Force).Count -ne 1) { throw 'Incomplete output leaked' }
    $fail = $false
    $script:InstallerPlatforms = @('x86','x64','ARM64')
    Publish-Installers $repo $true
    if (@(Get-ChildItem -LiteralPath $root -Recurse -File).Count -ne 8 -or
        [IO.File]::ReadAllText($old) -ne 'old') { throw 'Previous output changed' }
    $local = Join-Path $dir 'LocalCheckout'
    $expected = Join-Path $local 'build/installer'
    if ((Get-InstallerRoot $local $false) -ne $expected) { throw 'Incorrect in-tree preview' }
    Publish-Installers $local $false
    if (@(Get-ChildItem -LiteralPath $expected -Filter '*.msi').Count -ne 6 -or
        @(Get-ChildItem -LiteralPath $root -Force).Count -ne 2) { throw 'Redirected in-tree output' }
    Write-Host 'PASS: isolated MSI output, selection, previous builds and cleanup'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
