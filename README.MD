![OpenHashTab](./images/banner.png)

# OpenHashTab Build Bootstrapper

## Overview

This repository provides [`src/openhashtab_build_bootstrapper.ps1`](src/openhashtab_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the entire [OpenHashTab](https://github.com/namazso/OpenHashTab) build process, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the selected architectures and generating validated MSI installers.

You can download and run the script on its own: it automatically clones the official OpenHashTab `master` branch if no local source checkout is available beside it. Alternatively, place it in an existing OpenHashTab repository root to build that particular checkout.

It complements the official [`build_all.ps1`](https://github.com/namazso/OpenHashTab/blob/master/build_all.ps1) and builds upon the PowerShell build script originally submitted in [PR #283](https://github.com/namazso/OpenHashTab/pull/283).

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

If portable LLVM or NASM is unavailable, use WinGet and recheck the tools. LLVM must still match the exact upstream CI version.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

## Motivation

I simply wanted to build OpenHashTab from the latest commits without having to wait for another official release, as it had been over a year since the previous one at the time of publication.

Rather than manually setting up the build environment, resolving dependencies, and running the individual build commands every time, I ended up developing this script to automate the entire process.

My goal was a fully automated, hassle-free, **click-and-forget experience**: select the desired architectures, let the script handle everything else, and come back to the generated MSI installers without having to manually install dependencies or intervene throughout the process.

I have tried to make the script as portable, self-contained, and environment-independent as reasonably possible, so that other users and developers can benefit from it rather than having it tailored exclusively to my own development environment.

> [!NOTE]
> **Why this standalone repository exists:** This script was originally submitted as a contribution to OpenHashTab ([PR #283](https://github.com/namazso/OpenHashTab/pull/283)), where it was closed because the upstream project prefers to keep its existing build workflow as-is, expecting non-technical users to use CI builds and developers to already have the required toolchain configured.
>
> However, not every developer works in C/C++ or maintains a local Frankenstein toolchain (LLVM, NASM, Ninja, CMake, ATL, Windows SDK, WiX, etc.) just to build a Windows file properties tab—nor should building a project from source require piecing together manual steps or relying on ad-hoc AI instructions. I maintain this repository independently for anyone who prefers a repeatable, deterministic, click-and-forget local build.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Bootstrapper) for a similar approach to Windows build automation.

## Screenshots

<p align="center">
  <img src="./images/screenshot_01.png" width="48%" alt="01" />
  <img src="./images/screenshot_02.png" width="48%" alt="02" />
</p>

<p align="center">
  <img src="./images/screenshot_03.png" width="48%" alt="03" />
  <img src="./images/screenshot_04.png" width="48%" alt="04" />
</p>

<p align="center">
  <img src="./images/screenshot_05.png" width="48%" alt="05" />
  <img src="./images/screenshot_06.png" width="48%" alt="06" />
</p>

## Features

### Automatic source acquisition

The script supports two modes without requiring a separate configuration step:

- **Standalone mode:** If the script is outside the OpenHashTab repository root, it automatically resolves Git and clones `https://github.com/namazso/OpenHashTab.git` at the `master` branch into an `OpenHashTab` subdirectory alongside the script. The clone retains the full Git history and tags, rather than using a shallow clone, to support upstream version generation. Submodules are initialized recursively if present.
- **Existing checkout mode:** If the script is placed alongside the original `build_all.ps1` and other required OpenHashTab build files, it builds that checkout in place, preserving the selected revision and local changes.

In standalone mode, subsequent runs reuse the existing official `master` checkout. Use `-UpdateSource` to fetch and fast-forward it explicitly. Updates are refused if there are local changes, local commits that would prevent a fast-forward, or a different branch or origin. An incomplete or unrelated destination is never automatically deleted or overwritten.

The script always resolves the source location relative to its own directory, regardless of the console's current working directory.

### Interactive build configuration

The script checks workspace paths before target selection. Type the option number and press **Enter**. Enter **0** to exit. Confirm with **Y** or **N** followed by **Enter**. Empty or invalid input repeats the prompt.

Review the source and output paths, compilation and MSI targets, and installation settings. At `Continue? [Y/N]`, type **Y** to proceed or **N** to cancel and press **Enter**. Blank or invalid input repeats the prompt. Cancellation exits immediately before cloning, updating, installing or building.

| Target | Output |
| --- | --- |
| x64 | x64 per-user and per-machine MSI installers. |
| x86 | x86 per-user and per-machine MSI installers. |
| ARM64 | ARM64 per-user and per-machine MSI installers. |
| x64 + x86 | x64 and x86 per-user and per-machine MSI installers. |
| All architectures | x64, x86 and ARM64 per-user and per-machine MSI installers. |

- Processes only the dependencies and installer targets required by the selected architectures, including the x86 shell extension required by the official x64 and ARM64 MSI installers. The additional x86 compilation does not produce x86 installers unless they are requested.

### Automatic dependency detection and installation

| Dependency | Resolution |
| --- | --- |
| Git | Reuses working Git or caches verified [MinGit](https://github.com/git-for-windows/git/releases) in OpenHashTab-toolchain/ when required. |
| WinGet | Used when missing WinGet-managed prerequisites must be installed. Attempts App Installer registration, then bootstraps the client through Microsoft's `Microsoft.WinGet.Client` PowerShell module. |
| Visual Studio Build Tools | Reuses a suitable Visual Studio 2022 or newer installation or installs the required build tools. |
| MSVC and ATL | Detects and provisions the components required by the selected architectures. |
| Windows SDK | Selects a compatible SDK by validating its actual headers and architecture-specific libraries. Resolves missing SDK components from the selected Visual Studio catalog when necessary. |
| LLVM | Reuses the exact upstream CI version or extracts a verified portable kit with CMake. Checks `clang-cl`, `lld-link`, `llvm-rc` and `llvm-readobj`. |
| NASM | Reuses a working executable or extracts the verified official Windows x64 ZIP. |
| CMake | Reads the minimum required version from `CMakeLists.txt` and reuses a compatible installation, including those bundled with Visual Studio, or installs `Kitware.CMake` through WinGet. |
| Ninja | Reuses a working executable, including those bundled with Visual Studio, or installs `Ninja-build.Ninja` through WinGet. |
| .NET SDK | Reuses a suitable SDK or provisions one when necessary to install the required WiX version. |
| WiX Toolset | Resolves the exact upstream version and reuses a compatible installation or provisions a private versioned copy under `%LOCALAPPDATA%\OpenHashTab\build-tools`. |
| WiX extensions | Resolves required extension names and versions from upstream build files and provisions missing, incompatible or damaged extensions. |

Compatible tools that are already installed are reused whenever possible, avoiding unnecessary downloads, installations, and modifications to the existing development environment.

### Dynamic dependency resolution

Rather than duplicating dependency version constants, the script derives build requirements directly from the current local repository checkout, whether supplied by the user or obtained automatically:

- LLVM and WiX versions from `.github/workflows/ci.yml`.
- WiX extension names from `build_all.ps1` and their versions from the CI workflow.
- Minimum CMake version from `CMakeLists.txt`.
- Available architecture presets from `CMakePresets.json`.
- PowerShell requirements from `build_all.ps1`.

Windows SDK selection is based on the actual installed headers and libraries instead of a hardcoded SDK version.

If an upstream requirement cannot be resolved unambiguously, the script fails with a descriptive error instead of silently selecting an arbitrary version.

### Visual Studio environment detection

The script supports detecting multiple Visual Studio installations, including stable and prerelease instances.

It examines the actual MSVC toolsets, ATL libraries, and Windows SDK files rather than relying exclusively on registered component identifiers.

It prioritizes suitable existing installations, prefers stable instances where applicable, and attempts to install only the missing components required by the selected architectures.

Prerelease installations are not modified without explicit authorization.

### Windows PowerShell compatibility

The script runs using **Windows PowerShell 5.1**, which is built into supported Windows installations.

Unlike the official `build_all.ps1`, it does not require PowerShell 7.4 or later to be installed separately, eliminating an additional prerequisite for users who simply want to build OpenHashTab.

### Automated compilation and application deployment

Once the build environment is ready, the script automatically:

- Configures the selected CMake presets.
- Performs toolchain preflight checks.
- Builds the required architectures.
- Generates per-user and per-machine MSI installers for the requested targets.
- Preserves the original WiX installer definition.
- Preserves optional Authenticode signing through `AUTHENTICODE_SIGN`.
- Validates the generated MSI installers.
- Verifies that the expected installer files exist.
- Reports the generated installer paths, file sizes, and SHA-256 checksums.

### Download progress

The script prefers `curl.exe` for the Microsoft Visual Studio Build Tools bootstrapper. Its progress meter shows transfer speed and, when the total size is known, an estimated time remaining. If curl is unavailable, the script tries foreground BITS and then `Invoke-WebRequest` with its progress display disabled locally. A curl error is reported without restarting the transfer through another tool.

The script still verifies the Microsoft Authenticode signature and publisher before running the installer. WinGet, NuGet and the Visual Studio Installer manage their own transfers.

### Reliability and minimal side effects

The script follows a fail-fast approach and explicitly checks native command exit codes.

It also provides:

- Automatic Visual Studio Installer diagnostic log collection when installation fails.
- Temporary NuGet configuration for WiX provisioning without modifying the user's existing NuGet settings.
- Proper handling of WinGet console encoding and progress reporting.
- Process-scoped PATH changes rather than permanent PATH modifications.
- Cleanup of temporary build scripts and configuration files.
- Detection of unsupported upstream build-script changes.
- Safe standalone cloning and optional fast-forward updates without forced branch switching, resets, or deletion of existing source directories.
- No automatic source update or branch switching when building an existing in-tree checkout.

### Optional command-line parameters

| Parameter&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp; | Description |
| --- | --- |
| `-VisualStudioPath <path>` | Select a specific registered Visual Studio 2022 or newer installation. |
| `-AllowPrerelease` | Permit modifying a prerelease Visual Studio installation when necessary. A complete prerelease installation can be reused without modification. |
| `-NoVisualStudioChanges` | Prevent Visual Studio installation or modification. |
| `-UpdateSource` | Fetch and fast-forward an existing clean official `master` checkout in standalone mode. Not applicable in existing checkout mode. |
| `-NoInstall` | Disable automatic installation of missing prerequisites, including Git and WiX extensions. Source cloning and updating can still occur if Git is available; not an offline guarantee. |
| `-NoPause` | Skip only the final pause. Both prompts still require Enter. |

Architecture selection always requires an interactive console.

## Requirements

- **Supported OS:** Conventional **Windows Desktop** installations (**Windows 10 1809+ / Windows 11**) on x64, with 64-bit Windows PowerShell 5.1.
- **Privileges:** Run from an **elevated** Windows PowerShell console (Administrator).
- **Source directory:** The full path to the OpenHashTab source directory must not contain whitespace because of the current upstream NASM build rules.
- **Network access:** Required for cloning or updating the source, installing missing dependencies, and fetching uncached build dependencies.

> [!IMPORTANT]
> **Windows Server Core** and Windows versions earlier than Windows 10 1809 are **not supported**. Due to hard reliances on `IsWow64Process2` and MSIX/AppX, WinGet cannot officially run on Windows Server Core ([microsoft/winget-cli](https://github.com/microsoft/winget-cli#readme)).

## Usage

### Windows output folders

Each new run under `-build` uses local time, for example `2026∕12∕13 00∶59∶43`. The division slash (U+2215) and ratio sign (U+2236) are part of a single folder name. If that name already exists, the next run uses `2026∕12∕13 00∶59∶43 (2)`. Earlier builds stay intact.

Inside an OpenHashTab checkout, the upstream script still publishes installers directly to `build/installer/`.

### Portable dependencies

The first MinGit download uses the latest stable x64 ZIP and verifies its SHA-256 using the official GitHub release or Scoop Main metadata. Later runs use the local executable without a release lookup. `-NoInstall` allows existing tools only. The cache is a sibling of the source directory. Git supplies revision metadata in a Git checkout. Local source archives without `.git` skip Git acquisition. Other prerequisites can still use WinGet.

LLVM and NASM share the `OpenHashTab-toolchain/` directory beside the source. Compatible tools and extracted caches are reused first. When needed, CMake extracts selected Windows tools and Clang resources from the official LLVM x64 `.tar.xz` matching the upstream CI version. The first download can approach 1 GB. GitHub release metadata supplies its SHA-256.

Upstream does not pin NASM. The script reads the x64 version and SHA-256 from the [Scoop Main manifest](https://github.com/ScoopInstaller/Main/blob/master/bucket/nasm.json) and accepts only the matching official [NASM](https://www.nasm.us/) ZIP. Scoop is never installed or executed. Both tools use the current process PATH. If verification fails, the script stops. You can also supply compatible tools on PATH.

### Visual Studio setup without PowerShell x86

When Windows PowerShell x86 is missing, the bootstrapper checks the required Visual C++ redistributables before an authorized Visual Studio installation or modification. It reads the selected instance's catalog. For a new installation, the signed Build Tools bootstrapper downloads a temporary runtime layout for its channel. This can transfer files even when the installed versions are sufficient.

The selected components determine the runtime architectures. The x64 package can require x86 as a dependency. Each installed version is checked separately. Only missing or older runtimes are installed system-wide, using the Visual Studio cache or a verified Microsoft download. The script checks SHA-256, Microsoft Authenticode and the installed version. Both `-NoInstall` and `-NoVisualStudioChanges` disable this workaround. Other missing Windows components can still prevent setup.

### Windows path length

New cache names for MinGit archives use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names.

Use a short checkout path without whitespace for the upstream NASM rules. If a folder name contains parentheses, the adapter quotes affected paths in both `CMakeFiles/rules.ninja` and `build.ninja` after configuration. Rerun the bootstrapper in place to reuse an existing build tree. Leave room for intermediate CMake files as well as MSI packages. Temporary folders use compact identifiers. Checked paths must stay below 260 characters for files and 248 for directories. External tools can create additional files.

### Tool discovery and installer paths

The bootstrapper checks LLVM, CMake and WiX candidates on `PATH` before installing tools. A mismatched first result no longer hides a compatible installation.

Existing checkouts keep installers in `build/installer/`. Standalone builds use the separate `OpenHashTab-build/` directory.

### Option 1 — Run the standalone script (recommended)

**Full repository** — Clone or extract this repository to a writable path without spaces, such as `C:\OpenHashTab-Build-Bootstrapper`. Open an elevated 64-bit Windows PowerShell console in the repository root and run

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\src\openhashtab_build_bootstrapper.ps1"
```

**Single file** — Download [`openhashtab_build_bootstrapper.ps1`](https://raw.githubusercontent.com/ElektroStudios/OpenHashTab-Build-Bootstrapper/main/src/openhashtab_build_bootstrapper.ps1) and run this command from the folder containing the file

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\openhashtab_build_bootstrapper.ps1"
```

The examples below use the repository layout. For a separate download, omit `src\` from the script path. In standalone mode the script uses its own directory as the base for default paths, regardless of the current working directory. In a full clone or ZIP this is `src/`.

Select the desired architecture and confirm the configuration. The script will reuse Git or prepare portable MinGit, clone the official `master` branch, resolve the remaining dependencies, and generate the MSI installers.

No manual OpenHashTab clone, source archive download, or separate PowerShell 7 installation is required.

The resulting directory structure will be similar to:

```text
OpenHashTab-Build-Bootstrapper/src/
├── openhashtab_build_bootstrapper.ps1
├── OpenHashTab/
│   ├── .git/
│   ├── build_all.ps1
│   ├── CMakeLists.txt
│   └── build/
└── OpenHashTab-build/
    └── 2026∕12∕13 00∶59∶43/
        ├── OpenHashTab_User_x64.msi
        └── OpenHashTab_Machine_x64.msi
```

CMake keeps its build files under the checkout. The temporary PowerShell adapter directs WiX to a fresh staging directory under `OpenHashTab-build`. After validation and optional signing, only the requested MSI pairs are published in a new timestamped folder. Existing installers stay untouched, including older files in `OpenHashTab/build/installer`.

The MSI filenames depend on the selected architectures. The script prints their absolute paths and SHA-256 checksums when the build succeeds.

### Build a newer revision later

By default, the script reuses the existing standalone clone without pulling new commits, allowing the same source revision to be rebuilt. To fetch and build the latest official `master` revision, run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\src\openhashtab_build_bootstrapper.ps1" -UpdateSource
```

The update is fast-forward-only and requires a clean checkout. Existing changes, local branches, and divergent history are not discarded. If the `OpenHashTab` destination exists but is not a suitable checkout, move it elsewhere before retrying.

### Option 2 — Build an existing OpenHashTab checkout

1. Copy [`src/openhashtab_build_bootstrapper.ps1`](src/openhashtab_build_bootstrapper.ps1) as `openhashtab_build_bootstrapper.ps1` in the root of your existing [OpenHashTab](https://github.com/namazso/OpenHashTab) checkout, alongside `build_all.ps1`.
2. Run it from an elevated Windows PowerShell console:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\openhashtab_build_bootstrapper.ps1"
```

Select the desired architecture and confirm the configuration. The script builds the existing checkout as-is; it does not clone, fetch, pull, or switch its branch. WiX writes directly to the checkout's original `build\installer` directory. Rebuilding the same targets can replace their MSI files. Only standalone mode creates `OpenHashTab-build`.

### Build with an existing toolchain

```powershell
.\src\openhashtab_build_bootstrapper.ps1 -NoInstall
```

### Build without modifying Visual Studio

```powershell
.\src\openhashtab_build_bootstrapper.ps1 -NoVisualStudioChanges
```

### Use a specific Visual Studio installation

```powershell
.\src\openhashtab_build_bootstrapper.ps1 -VisualStudioPath 'C:\Program Files\Microsoft Visual Studio\18\Professional'
```

Replace the example path with the root directory of your registered Visual Studio installation. Each of these commands still requires interactive architecture selection and must be run from an elevated Windows PowerShell console.

## Testing & Known Limitations

I have tested the script during development in two different Windows environments:

- **An existing local development environment** with two Visual Studio 2026 installations: Visual Studio Professional and Visual Studio Professional Insiders. This was used to test multiple-instance detection, toolchain selection, and the reuse of existing dependencies.
- **A clean Windows virtual machine** initially lacking Visual Studio, WinGet, Git, and the other required build tools. This was used to test automatic dependency provisioning from scratch.

These environments helped identify and address several edge cases involving dependency discovery, Visual Studio installation, console encoding, NuGet source configuration, and WiX extension management.

**Known limitations:**

- **Windows Server Core:** Not supported. This script relies on WinGet for automatic dependency provisioning, and Microsoft's own documentation explicitly states that WinGet cannot run on Windows Server Core (or Windows versions earlier than Windows 10 1809) due to hard reliances on `IsWow64Process2` and MSIX ([microsoft/winget-cli#readme](https://github.com/microsoft/winget-cli#readme)). Server Core support is tracked upstream as an open feature request ([microsoft/winget-cli#6027](https://github.com/microsoft/winget-cli/issues/6027)).
- **Stripped-down Windows installations** can still fail if setup requires other missing components. See [Visual Studio setup without PowerShell x86](#visual-studio-setup-without-powershell-x86).
- **Upstream changes:** The dynamic requirement parser and PowerShell 5.1 adapter depend on the supported structure of upstream build files. Incompatible changes require a bootstrapper update rather than being silently accepted.

Further testing on different Windows installations and hardware configurations is welcome.

## AI Agent Support

This repository includes project-specific instructions and engineering skills for AI-assisted development and review. They are optional contributor resources and are not required to run the bootstrapper.

- [AGENTS.md](AGENTS.md) — shared project instructions for Codex and compatible agents.
- [CLAUDE.md](CLAUDE.md) — Claude Code entry point.
- [OpenHashTab Build Bootstrapper skill](.agents/skills/openhashtab-build-bootstrapper/SKILL.md) — engineering workflow and technical references, mirrored in [`.claude/skills/`](.claude/skills/openhashtab-build-bootstrapper/SKILL.md).

The guidance emphasizes extracting requirements from the selected upstream checkout, reusing verified compatible tools and caches, preserving Visual Studio and Windows SDK selection, maintaining Windows PowerShell 5.1 compatibility, validating dependency integrity, and preventing regressions in source acquisition and MSI packaging.

The two skill copies must remain synchronized. Future dependency changes must follow the actual upstream requirements rather than introduce arbitrary fixed versions or unrelated toolchains.

## Disclaimer

This is an independent community tool created to provide an optional, convenient way to build OpenHashTab locally. It is not officially affiliated with or maintained by the OpenHashTab project.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.
