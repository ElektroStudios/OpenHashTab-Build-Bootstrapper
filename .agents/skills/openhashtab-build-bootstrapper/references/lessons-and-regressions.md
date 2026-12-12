# Lessons and regression safeguards

These safeguards are derived from the supplied script and README. Some represent code-supported defensive measures, not independently reproduced historical failures. Inspect current code before modifying them.

- WinGet may have an execution alias but no working App Installer registration. Probe real version; attempt supported registration/recovery only when allowed, then official Microsoft.WinGet.Client path. Retain native console progress/UTF-8 and restore encoding. Do not treat package-already-installed as proof of compatibility or accept all installer exit codes.
- Multiple VS stable/prerelease installations: inspect real files instead of trusting registration; incomplete instances may be visible only with `vswhere -all`. Reuse complete installations and avoid unnecessary second installs or unauthorized prerelease modifications. Collect installer diagnostics; stop if previously requested components remain absent. Do not confuse reboot-required exit with successful complete toolchain.
- SDK/ATL: validate all needed architecture libraries, including x86 support for x64/ARM64 MSI. Resolve SDK from actual installed files or selected instance catalog, not fixed SDK build or another VS channel. Preserve compiler/linker pinning and existing CMake cache flags across repeat builds.
- NuGet source mapping and disabled sources can block otherwise correct WiX provisioning. Isolate temporary official-source configuration, never rewrite global NuGet settings. Preserve CLI option detection, exact healthy extension checks and narrow empty-list exit-code handling.
- Upstream build uses PowerShell 7.4 native error behavior. A temporary 5.1 adapter must validate source and transformed syntax and fail on unreviewed commands/structure; explicit native exit checks prevent failed builds from being accepted. Preserve versioned extension arguments, signing and separate build/installer loops.
- Incompatible upstream declarations must be surfaced, not silently replaced with constants. A parser fix requires evidence from the selected local revision. The source tree cannot contain whitespace under current NASM rules. Keep Server Core unsupported. Missing x86 PowerShell has a targeted VC++ workaround. Missing AppX or other components can still block provisioning.
- Standalone mode must not overwrite arbitrary folders, switch branches or discard changes. Preserve original in-tree usage and no-fetch default reuse. A failed direct clone may leave an incomplete folder requiring explicit user action; do not claim automatic recovery.

## Windows path regression checks

Shorten the temporary installer directory and check the selected MSI paths before provisioning. Keep the upstream installer directory for in-tree builds. Use a short checkout path without whitespace for the upstream NASM rules. Leave room for intermediate CMake files as well as MSI packages. Exercise `tests/Test-Layout.ps1` at the 259/260 file and 247/248 directory boundaries. Keep staging under the selected parent and use a 12-digit random hexadecimal suffix with collision checks.

## Compact paths and cache reuse

New cache names for MinGit archives use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names. Run `tests/Test-Layout.ps1` for legacy cache reuse and path limits. 
