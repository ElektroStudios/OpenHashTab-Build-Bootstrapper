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
function Assert-Rejected([scriptblock]$Action,[string]$Pattern) {
    try { & $Action } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected an error matching $Pattern"
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('ci-' + [guid]::NewGuid().ToString('N'))
$path = Join-Path $root '.github/workflows/ci.yml'
try {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $workflow = @'
choco install llvm --version=19.2.3
dotnet tool install --global wix --version 6.0.4
wix extension add --global WixToolset.UI.wixext/6.0.4
'@
    [IO.File]::WriteAllText($path,$workflow)
    [IO.File]::WriteAllText((Join-Path $root 'CMakeLists.txt'),'cmake_minimum_required(VERSION 3.27)')
    [IO.File]::WriteAllText((Join-Path $root 'build_all.ps1'),"#Requires -Version 7.4`n-ext WixToolset.UI.wixext")
    [IO.File]::WriteAllText((Join-Path $root 'CMakePresets.json'),'{"configurePresets":[{"name":"x86"}],"buildPresets":[{"name":"x86","configurePreset":"x86"}]}')
    $script:BuildPlatforms = @('x86')
    Read-RepositoryRequirements $root
    if ($script:LlvmVersion -ne '19.2.3' -or $script:WixVersion -ne '6.0.4' -or $script:CMakeMinimum -ne [version]'3.27') { throw 'Wrong build requirements' }
    [IO.File]::AppendAllText($path,"`nchoco install llvm --version=20.1.0")
    Assert-Rejected { Read-RepositoryRequirements $root } 'unambiguously'
    Write-Host 'PASS: dynamic tool versions and conflicting LLVM requirements'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }

& {
    function Get-Command {
        [CmdletBinding()]
        param($Name,$CommandType,[switch]$All)
        if (-not $All -or $CommandType -ne 'Application') { throw 'Incomplete PATH search' }
        foreach ($dir in 'old','compatible','old') { [pscustomobject]@{Source="$dir/$Name"} }
    }
    if (((Find-ToolCandidates 'wix.exe') -join ',') -ne 'old/wix.exe,compatible/wix.exe') { throw 'Lost side-by-side candidates' }
}
