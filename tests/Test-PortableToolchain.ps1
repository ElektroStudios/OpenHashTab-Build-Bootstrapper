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
$root = Join-Path ([IO.Path]::GetTempPath()) ('portable tools ' + [guid]::NewGuid().ToString('N'))
$env:ProgramFiles = $root
$NoInstall = $true
$script:LlvmVersion='99.0.1'
$script:LlvmVersionPattern='clang version 99\.0\.1'
$script:LldVersionPattern='LLD 99\.0\.1'
function Find-ToolCandidates {}
function Invoke-RestMethod { throw 'Unexpected network' }
function Capture($Exe) {
    switch ([IO.Path]::GetFileName($Exe)) {
        'clang-cl.exe' { 'clang version 99.0.1' }
        'lld-link.exe' { 'LLD 99.0.1' }
        'nasm.exe' { 'NASM version 3.02' }
    }
}
try {
    Assert-Rejected { Get-PortableLlvm $root 'cmake' } 'NoInstall'
    Assert-Rejected { Resolve-Nasm $root } 'NoInstall'
    $bin = Join-Path $root 'LLVM-99.0.1/bin'
    [void][IO.Directory]::CreateDirectory($bin)
    foreach ($name in 'clang-cl','lld-link','llvm-rc') { [IO.File]::WriteAllText((Join-Path $bin "$name.exe"),'test') }
    Assert-Rejected { Get-PortableLlvm $root 'cmake' } 'Invalid LLVM'
    [IO.File]::WriteAllText((Join-Path $bin 'llvm-readobj.exe'),'test')
    if ((Get-PortableLlvm $root 'cmake') -ne $bin) { throw 'LLVM cache miss' }
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'NASM'))
    $exe = Join-Path $root 'NASM/nasm.exe'
    [IO.File]::WriteAllText($exe,'test')
    if ((Resolve-Nasm $root) -ne $exe) { throw 'NASM cache miss' }
    $NoInstall=$false
    function Receive-DownloadFile($Uri,$Path) { [IO.File]::WriteAllText($Path,'invalid') }
    Assert-Rejected { Get-VerifiedToolArchive $root 'test.zip' 'unused' ('a'*64) } 'SHA-256'
    if ((Get-ChildItem -LiteralPath (Join-Path $root 'downloads') -Force | Measure-Object).Count) { throw 'Partial download retained' }
} finally { if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) } }
Write-Host 'PASS: Portable LLVM and NASM validation, cache reuse and integrity.'
