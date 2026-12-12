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

$VisualStudioPath = ''
$NoInstall = $true
$NoVisualStudioChanges = $false
$UpdateSource = $false
$NoPause = $true
$script:InstallerPlatforms = @('ARM64')
$script:BuildPlatforms = @(Get-RequiredBuildPlatforms $script:InstallerPlatforms)
$repo = Split-Path -Parent $PSScriptRoot
function Read-Host([string] $Prompt) {
    if ($Prompt -ne 'Continue? [Y/N]') { throw "Unexpected prompt: $Prompt" }
    return $script:answers.Dequeue()
}
function Write-Host([string] $Message, $ForegroundColor) { $script:lines.Add($Message) }
foreach ($answer in @('Y','n',' y ','N')) {
    $script:answers = [Collections.Generic.Queue[string]]::new()
    $script:lines = [Collections.Generic.List[string]]::new()
    foreach ($inputLine in @('',' ','yn','1',$answer)) { $script:answers.Enqueue($inputLine) }
    $script:MenuGapWritten = $true
    $result = Confirm-Build $repo $true
    if ($result -isnot [bool] -or $result -ne ($answer.Trim() -ieq 'Y') -or $script:answers.Count) { throw 'Invalid confirmation handling' }
    if ($script:lines -notcontains 'Build targets : x86, ARM64' -or $script:lines -notcontains 'MSI targets   : ARM64' -or
        $script:lines -notcontains 'VS changes    : False' -or $script:lines -notcontains 'Install       : False') { throw 'Incorrect summary' }
    Step 'Next'
    if ($script:lines[0] -ne '=== OpenHashTab - Build configuration ===' -or $script:lines[-2] -ne '' -or $script:lines[-3] -eq '') { throw 'Incorrect spacing' }
}
$script:answers.Enqueue('N')
$script:lines.Clear()
$null = Confirm-Build $repo $false
if ($script:lines -notcontains "Output        : $(Join-Path $repo 'build\installer')") { throw 'Wrong in-tree output' }
Write-Output 'PASS: explicit confirmation, invalid input, target summary and spacing'
