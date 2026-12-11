# Build and MSI packaging

## Architecture contract

`Select-BuildPlatforms` produces requested installer targets; `Get-RequiredBuildPlatforms` adds x86 for x64 or ARM64 because the official `Setup/Package.wxs` embeds the x86 support DLL and uses its version. Preserve compilation order x86, x64, ARM64, but package only requested targets. Do not change upstream packaging identity, install scope, architecture or signing. Cross-building ARM64 does not imply host ARM64 support.

## PowerShell 5.1 adapter

`Invoke-UpstreamBuildPS51` reads `build_all.ps1` without editing it. Parse the source with the 5.1 AST parser; validate command allowlist and exact expected constructs/counts (platform declaration, #Requires, native error preference, repository location, CMake/WiX/signing calls, two platform loops). The allowlist is a compatibility check, not a sandbox or proof of trust. If unknown commands or structure appear, stop with an actionable diagnostic and review upstream; do not bypass by replacing a version string alone.

Build a temporary adapter with selected compilation/installer arrays, a 5.1 native-command wrapper that checks exit status, literal-safe original root, exact versioned WiX extension references and preserved optional `AUTHENTICODE_SIGN`. Preflight all requested compilation presets before beginning compilation. Parse the transformed script again, write operation-owned temporary UTF-8 script, invoke the explicit Windows PowerShell executable with the intended child-process flags and remove temporary script in finally. Do not edit the upstream `build_all.ps1` or `Package.wxs` on disk.

## Selected compiler and SDK pinning

The adapter generates a temporary CMake initial-cache script per configure call. Pin `/vctoolsdir`, `/winsdkdir`, `/winsdkversion` for compiler and linker (correct respective syntax). Preserve existing/default CMake flags and remove only the adapter's own previous suffix using `OHT_EXTRA_*` marker values; avoid accumulation on repeated builds or dropping user flags. Preserve literal path quoting and handle existing CMake cache. Remove owned temporary cache scripts even on failure. Test changed SDK/MSVC selections and reruns with populated caches. Never let unrelated VS instances or SDKs override selected toolchains silently.

## Output

Retain upstream CMake configure/build, WiX build/validation and optional signing steps; do not substitute a custom installer or skip nonzero native exits. Verify expected per-user/per-machine MSI files for the exact requested installer targets under `build/installer`. Report absolute path, byte size and SHA-256 for each. Existing output locations are upstream-owned; a failed invocation cannot be made successful merely by finding stale MSI files. For future output-freshness checks, prove files came from the current successful build without deleting unrelated outputs. File presence and hash are not proof of installation behavior or Authenticode trust. Real MSI installation/uninstallation tests require isolated target-compatible environments and explicit scope.
