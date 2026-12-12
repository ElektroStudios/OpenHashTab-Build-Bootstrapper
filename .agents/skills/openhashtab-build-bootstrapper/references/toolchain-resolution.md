# Dynamic requirements and dependency resolution

## Authoritative extraction (implemented)

`Read-RepositoryRequirements` runs on the resolved local checkout after source acquisition and before compiler/toolchain provisioning. Keep this dependency order. Git or MinGit may be needed earlier to acquire the source. Never replace dynamic extraction with hardcoded values or infer a requirement from tool availability.

| Requirement | Authoritative input | Semantics |
| --- | --- | --- |
| LLVM | `.github/workflows/ci.yml`, literal `choco install llvm ... --version` | Exact CI version of clang-cl and lld-link; confirm llvm-rc and llvm-readobj exist in the same kit |
| WiX | CI, literal `dotnet tool install --global wix ... --version` | Exact CI version |
| WiX extensions | `build_all.ps1` literal `-ext` identifiers and CI `wix extension add --global` versioned references | Every required extension must map to one exact version; reject conflicts/unpinned references |
| CMake | `CMakeLists.txt`, `cmake_minimum_required(VERSION ...)` | Minimum version, not exact pin; handle supported range syntax without ignoring the lower bound |
| Build presets | `CMakePresets.json` | Exactly one configure and matching build preset for each required compilation architecture |
| Upstream PowerShell | `build_all.ps1`, literal `#Requires -Version` | Adapter compatibility boundary (currently upstream 7.4); review adapter if changed |
| Windows SDK | Actual installed headers/libs; selected VS instance catalog when none complete | Select complete SDK for all targets, not a fixed version number |
| MSVC/ATL | Physical toolset inventory, target architectures, selected instance | Complete compatible toolset; do not infer availability solely from component IDs |

Use `Get-UniqueRequirement` or an equally strict parser: require exactly one distinct supported literal value, reject ambiguous/missing declarations and include source path and requirement in errors. Do not execute workflow YAML, evaluate expressions, expand unknown variables, or apply guessed defaults. Parse JSON structurally. Treat CI pins as pins for this pipeline, not general universal upstream minimums. If upstream changes syntax, inspect and adapt parser with fixtures for old and new supported forms; fail closed for unreviewed shapes. Preserve exact extension ID/version relationships and case-sensitive preset matching. Avoid unrelated pin changes to fix a parser failure. Add new dynamic requirements only when upstream actually declares them; do not invent NASM, Ninja, .NET or GCC constraints.

## Selection order and real validation

1. Resolve the specific requirement and its exact/minimum/compatibility semantics. Inventory known trusted locations, PATH and registered tools, including existing versioned managed caches where applicable. Use bounded discovery, deterministic selection and explicit paths. Probe executable versions and required companion tools; a directory name, installer registration or PATH alias is not proof of compatibility.
2. Reuse an existing compatible tool; only install if no candidate qualifies. Honor user-selected VS instance, architecture and flags. Revalidate after installation; a package-manager success or already-installed result is not sufficient. Do not force upgrades/downgrades of shared installs.
3. Use current official provisioning channels and exact pins where required. `-NoInstall` must stop missing dependency provisioning before mutations, including WinGet registration/repair, VS installers, NuGet tools/extensions and any future downloader. Report the missing requirement. `-NoVisualStudioChanges` specifically guards VS operations.

## Visual Studio and SDK

- Use `vswhere` for VS 2022+ instances, including `-all` for incomplete registration and prerelease inventory. `Get-ToolsetInventory` verifies `vcruntime.h`, target-specific MSVC CRT/C++ libraries, ATL headers and `atls.lib`. Choose complete existing toolset before modifying any instance; stable wins complete ties, then normal registration, numeric version and stable path ordering. If none complete, prefer eligible stable/explicitly authorized prerelease; request only missing components. Once selected, never silently switch instances after modification.
- `Get-CompleteSdk` reads installed SDK root (registry or standard Windows Kits path), enumerates numeric versions and checks headers and UM/UCRT libraries for **all** required build architectures, not only the requested MSI target. Choose highest complete installed version. If none exists, `Resolve-SdkComponent` reads the selected VS instance's `catalog.json` and resolves versioned Windows 10/11 SDK IDs; no fixed SDK version or unrelated channel. Review catalog shape before selecting. A requested component that remains missing after installation must fail, not cause an endless installer loop.
- Install Build Tools only when no registered instance requires attention and policy permits. Use Microsoft's stable bootstrapper URL, validate Authenticode status and Microsoft Corporation signer before executing. Preserve installer diagnostic collection, accepted exit codes and reboot warnings. Never force repair, close user processes, use `--force`, or silently install an extra instance.
- Set selected toolset/SDK process environment and `INCLUDE`; adapter pins the same paths for compiler and linker on all targets. Restore environment on exit.

## Other tools and WiX

- Verify clang-cl and lld-link versions and require llvm-rc and llvm-readobj in the same kit. Keep compatible installations intact.
- CMake: consider bundled VS CMake and existing PATH/standard installations; verify minimum using numeric version comparisons. Ninja: reuse bundled VS or existing working Ninja. NASM: reuse compatible executable; retain upstream path constraints. Prefer actual compatible versions, not new installs for convenience.
- WiX: inspect working PATH, global .NET tool and `%LOCALAPPDATA%/OpenHashTab/build-tools/wix-<resolved-version>/wix.exe`; use exact CI version. Install private pinned tool only as needed. Do not silently overwrite an unusable private installation. .NET SDK/runtime discovery must satisfy the tool's requirements and supported roll-forward rules; existing implementation uses SDK 9+ roll-forward or appropriate SDK 6–8 with runtime 6. Treat those as current implementation constraints, not future universal pins. The package ID for fallback SDK provisioning is implementation-specific; verify before changing it.
- Provision WiX from official NuGet.org with operation-owned temporary NuGet config, clearing inherited disabled sources/mappings as supported. Preserve user NuGet settings and restore working directory. Probe CLI support for explicit source/config options. Check exact healthy extension entries; damaged or wrong versions are not acceptable. `wix extension list --global` exit 2 with empty output is the narrow accepted no-extensions result; other errors are fatal. Keep exact versioned references in adapted build.

## Future direct download/cache policy (not a new feature)

If a new dependency genuinely requires direct artifact acquisition, first verify official release source, supported version, architecture and package identity. For GitHub assets use official release metadata (asset `digest` when SHA-256 is present, or an authoritative checksum tied to the exact asset); validate syntax and hash before extraction/execution. A locally computed hash alone is not verification. If trusted required integrity evidence is unavailable, fail or require an explicitly reviewed supported verification method; never fall back to an arbitrary mirror. Check signatures when required, reject archive traversal/reparse escapes, validate actual executable versions/architecture and companion files, and publish staged files only after all checks. Use cache names derived from canonical tool identity, version, architecture and relevant variant; avoid hardcoded transient version folder names, collisions and unverified partial caches. Revalidate on reuse, retain prior versions and protect concurrency; do not indiscriminately purge caches. Current private WiX cache already derives its name from the resolved CI version; no general archive cache manager exists.

GCC/Binutils/WinLibs/UPX are not used in this MSVC/LLVM pipeline. Do not add a WinLibs resolver, GCC/Binutils requirements, or compressor solely because another bootstrapper uses them. If a future upstream change explicitly requires any such tool, establish compatibility and provenance, derive real requirements when available, validate real versions after extraction, and apply all `-NoInstall`/integrity/cache rules (including optional UPX). Document the feature only after implementation and testing.

## Portable dependency regression checks

Reuse an existing Git executable or a validated MinGit cache. Download the official Git for Windows x64 MinGit ZIP only when needed. Require the full release or Scoop Main SHA-256 before extraction and restore the process PATH on exit. Keep Git available for version metadata in Git checkouts. Skip it for local source archives. Retain WinGet for other prerequisites. Run `tests/Test-PortableGit.ps1` offline.

## Portable LLVM and NASM

LLVM and NASM share the `OpenHashTab-toolchain/` directory beside the source. Compatible tools and extracted caches are reused first. When needed, CMake extracts selected Windows tools and Clang resources from the official LLVM x64 `.tar.xz` matching the upstream CI version. The first download can approach 1 GB. GitHub release metadata supplies its SHA-256.

Upstream does not pin NASM. The script reads the x64 version and SHA-256 from the [Scoop Main manifest](https://github.com/ScoopInstaller/Main/blob/master/bucket/nasm.json) and accepts only the matching official [NASM](https://www.nasm.us/) ZIP. Scoop is never installed or executed. Both tools use the current process PATH. If verification fails, the script stops. You can also supply compatible tools on PATH.

## Visual Studio runtime dependencies

When Windows PowerShell x86 is missing, the bootstrapper checks the required Visual C++ redistributables before an authorized Visual Studio installation or modification. It reads the selected instance's catalog. For a new installation, the signed Build Tools bootstrapper downloads a temporary runtime layout for its channel. This can transfer files even when the installed versions are sufficient.

The selected components determine the runtime architectures. The x64 package can require x86 as a dependency. Each installed version is checked separately. Only missing or older runtimes are installed system-wide, using the Visual Studio cache or a verified Microsoft download. The script checks SHA-256, Microsoft Authenticode and the installed version. Both `-NoInstall` and `-NoVisualStudioChanges` disable this workaround. Other missing Windows components can still prevent setup.
