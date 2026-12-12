# Repository and contracts

## Scope and actual baseline

The repository owns `src/openhashtab_build_bootstrapper.ps1`, not the upstream OpenHashTab application. It automates source acquisition, prerequisite provisioning, native compilation and official MSI packaging. The supplied script identifies itself as version 1.2; inspect current metadata instead of hardcoding this into future changes. Supported host: conventional x64 Windows Desktop (Windows 10 1809+ or Windows 11), elevated 64-bit Windows PowerShell 5.1. PowerShell 7 is not a prerequisite. Target ARM64 is cross-built on the x64 host; it is not an ARM64 host support claim. Server Core remains unsupported. See toolchain-resolution.md for the limited workaround on hosts without x86 PowerShell.

Upstream: `https://github.com/namazso/OpenHashTab.git`, branch `master` in standalone mode. The authoritative local build inputs are `build_all.ps1`, `CMakeLists.txt`, `CMakePresets.json`, `Setup/Package.wxs` and `.github/workflows/ci.yml`. Read the chosen revision, not a random latest remote file. The bootstrapper must not modify these source files to accommodate itself.

## Public behavior

- Source resolution is relative to `$PSScriptRoot`, not the caller's current location. In-tree mode builds the checkout containing the script; standalone uses a child `OpenHashTab` directory. Preserve both, with no silent fallback from a partial recognized checkout.
- The full source path cannot contain whitespace under current NASM rules. Report this before provisioning.
- Menu: `1` x64, `2` x86, `3` ARM64, `4` x64+x86, `5` all, `0` exit. No implicit default, redirected input unsupported. Compilation order x86, x64, ARM64; include x86 when x64 or ARM64 is requested. MSI targets are the actual menu selection, not the enlarged compilation set.
- Outputs: In-tree mode preserves the upstream MSI assignment and uses `build/installer` directly. Only in standalone mode, redirect the recognized MSI assignment in the temporary adapter to a unique stage under the checkout's sibling `OpenHashTab-build`. Keep WiX validation and optional signing on that path. Publish only requested User and Machine MSI pairs in a new timestamped folder after all checks. Print final paths, sizes and SHA-256. Preserve prior standalone releases. In-tree rebuilds may replace same-name installers. Keep CMake intermediates in the checkout.
- `-VisualStudioPath`: explicit registered instance selection; explicit path may authorize prerelease modifications. `-AllowPrerelease`: allow modifying a prerelease instance if needed. A complete prerelease can already be reused without modification.
- `-NoVisualStudioChanges`: prohibit VS installation/modification; other dependency provisioning may still occur. `-NoInstall`: prohibit prerequisite provisioning (Git, WinGet, VS, SDK components, tools, WiX extensions, future optional tools), not source clone/update using an available Git, nor inherently all build-system dependency fetches. Do not advertise offline mode.
- `-UpdateSource`: standalone only, clean official master, fast-forward only. In-tree use rejects this parameter. `-NoPause`: suppress final pause, not the initial architecture menu; option 0 exits immediately.
- Show the source, output, compilation and MSI targets and provisioning settings before asking `Continue? [Y/N]`. Both prompts require explicit input followed by Enter. Repeat on blank or invalid input. Only Y permits Git acquisition, updates, installation or building. N exits successfully without a pause even when -NoPause is absent. Run tests/Test-Menu.ps1 for confirmation checks.
- `AUTHENTICODE_SIGN`: preserve optional upstream signing behavior. No mandatory signing service or new certificate storage.

## Dependency scope

Actual pipeline: Git, WinGet as needed, Visual Studio 2022 or newer MSVC/ATL, Windows SDK, LLVM (`clang-cl`, `lld-link`, `llvm-rc`), NASM, CMake, Ninja, .NET SDK/runtime as needed for WiX, WiX and its required extensions. The project is not a Qt/MinGW/GCC build. No Python, uv, WinLibs, Binutils or UPX provisioning belongs in the baseline. Do not copy requirements from another repository. The source checkout defines relevant pins, not this skill.

## Output, dependencies and verification

Check every LLVM, CMake and WiX candidate on PATH before installing tools. A mismatched first result no longer hides a compatible installation.

Keep the upstream build/installer directory in existing checkouts and the separate OpenHashTab-build directory in standalone mode. Add offline requirement and tool selection tests.

Use regional grouping for displayed counts and sizes. Keep versions, checksums, identifiers and machine inputs literal. Run the offline scripts in `tests/` individually with `-NoProfile` (`Test-Downloads.ps1`, `Test-Menu.ps1`, `Test-Output.ps1`, `Test-Requirements.ps1`).

## Git working tree

Keep bootstrapper reports, backups and private packaging stages outside the upstream checkout. Never edit upstream Git ignore rules, index or tracked files to hide generated artifacts. Compare Git status before and after a repeated build, including untracked files. Preserve pre-existing changes and recovery files. Keep upstream MSI files under the ignored build/installer directory and temporary adapters outside the checkout. Run `tests/Test-GitStatus.ps1` with Git available.

## Repository layout

Keep `src/openhashtab_build_bootstrapper.ps1` self-contained and keep `tests/` at the repository root. Update README links, test paths and `.sonarcloud.properties` together. Run `tests/Test-Layout.ps1` after layout changes. Anchor standalone paths to the script directory even inside `src/`. Never use the presence of tests or a README to select the parent directory. Preserve explicit overrides and upstream checkout behavior. Preserve the release asset filename.
