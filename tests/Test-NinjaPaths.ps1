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
# Read the helper from the actual temporary adapter template.
$wrapper = $ast.Find({ param($node)
    $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
    $node.Value.Contains('function Protect-NinjaToolPaths(')
},$true)
. ([scriptblock]::Create($wrapper.Value))
$root = Join-Path ([IO.Path]::GetTempPath()) ('build(2)-' + [guid]::NewGuid().ToString('N'))
$dir = Join-Path $root 'build/x86/CMakeFiles'
[void][IO.Directory]::CreateDirectory($dir)
Push-Location -LiteralPath $root
try {
    $file = Join-Path $dir 'rules.ninja'
    $exe = 'C:\Nueva___carpeta(2)\OpenHashTab-toolchain\LLVM-test\bin\llvm-lib.exe'
    $command = '  command = $PRE_LINK && ' + $exe + ' /nologo /machine:X86 /out:$TARGET @$RSP_FILE && $POST_BUILD'
    $header = "# CMAKE generated file: DO NOT EDIT!`r`n"
    $quoted = $command.Replace($exe,('"' + $exe + '"'))
    $plain = $command.Replace('(2)','')
    $other = '  description = cd . && ' + $exe
    $escaped = '  command = C$:/Kit(1)/bin/lld-link.exe $ARGS'
    $before = $header + (@($command,$quoted,$plain,$other,$escaped) -join "`r`n")
    $after = $header + (@($quoted,$quoted,$plain,$other,'  command = "C$:/Kit(1)/bin/lld-link.exe" $ARGS') -join "`r`n")
    [IO.File]::WriteAllText($file,$before)
    Protect-NinjaToolPaths 'x86'
    Protect-NinjaToolPaths 'x86'
    if ([IO.File]::ReadAllText($file) -cne $after) { throw 'Incorrect Ninja tool quoting' }
    [IO.File]::WriteAllText($file,$command)
    Protect-NinjaToolPaths 'x86'
    if ([IO.File]::ReadAllText($file) -cne $command) { throw 'Edited unrelated file' }
    $custom = Join-Path $root 'build/x86/build.ninja'
    $merge = '  COMMAND = C:\Windows\system32\cmd.exe /C "cd /D C:\Kit(2)\Algorithms && C:\Kit(2)\bin\lld-link.exe /lldemit:llvm /dll /out:C:/Kit(2)/x86.bc @C:/Kit(2)/x86.rsp"'
    $expected = '  COMMAND = C:\Windows\system32\cmd.exe /C "cd /D "C:\Kit(2)\Algorithms" && "C:\Kit(2)\bin\lld-link.exe" /lldemit:llvm /dll /out:"C:/Kit(2)/x86.bc" @"C:/Kit(2)/x86.rsp""'
    $untouched = '  COMMAND = "C:\Program Files (x86)\cmake.exe" -E echo "C:\Kit(2)\already quoted"'
    $suffix = "`r`n" + $untouched + "`r`n  DESC = Merging x86 algorithms"
    [IO.File]::WriteAllText($custom,$header+$merge+$suffix)
    Protect-NinjaToolPaths 'x86'
    Protect-NinjaToolPaths 'x86'
    if ([IO.File]::ReadAllText($custom) -cne ($header+$expected+$suffix)) { throw 'Incorrect custom command quoting' }
    Assert-Rejected { Protect-NinjaToolPaths '..' } 'Unexpected preset'
} finally {
    Pop-Location
    [IO.Directory]::Delete($root,$true)
}
Write-Host 'PASS: Ninja tool quoting and idempotence.'
