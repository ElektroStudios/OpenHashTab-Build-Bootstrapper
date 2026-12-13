![OpenHashTab](./images/banner.png)

# OpenHashTab Build Bootstrapper

## Overview

This repository provides [`src/openhashtab_build_bootstrapper.ps1`](src/openhashtab_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the entire [OpenHashTab](https://github.com/namazso/OpenHashTab) build process, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the selected architectures and generating validated MSI installers.

## Motivation

I simply wanted to build OpenHashTab from the latest commits without having to wait for another official release, as it had been over a year since the previous one at the time of publication.

Rather than manually setting up the build environment, resolving dependencies, and running the individual build commands every time, I ended up developing this script to automate the entire process.

My goal was a fully automated, hassle-free, **click-and-forget experience**: select the desired architectures, let the script handle everything else, and come back to the generated MSI installers without having to manually install dependencies or intervene throughout the process.

I have tried to make the script as portable, self-contained, and environment-independent as reasonably possible, so that other users and developers can benefit from it rather than having it tailored exclusively to my own development environment.

> [!NOTE]
> **Why this standalone repository exists:** This script was originally submitted as a contribution to OpenHashTab ([PR #283](https://github.com/namazso/OpenHashTab/pull/283)), where it was closed because the upstream project prefers to keep its existing build workflow as-is, expecting non-technical users to use CI builds and developers to already have the required toolchain configured.
>
> However, not every developer works in C/C++ or maintains a local Frankenstein toolchain (LLVM, NASM, Ninja, CMake, ATL, Windows SDK, WiX, etc.) just to build a Windows file properties tab—nor should building a project from source require piecing together manual steps or relying on ad-hoc AI instructions. I maintain this repository independently for anyone who prefers a repeatable, deterministic, click-and-forget local build.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Bootstrapper&type=public&sort=name) for a similar approach to Windows build automation.

## Screenshots

_These screenshots may show an earlier version of the script._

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

## Build targets

| # | Architecture | Output |
|---|---|---|
| 1 | `x64` | x64 installers |
| 2 | `x86` | x86 installers |
| 3 | `ARM64` | ARM64 installers |
| 4 | `x64 + x86` | x64 and x86 installers |
| 5 | `All architectures` | x64, x86 and ARM64 installers |

The x64 and ARM64 installers also need the x86 shell extension. Seeing x86 in the build summary is expected even when you request only x64 or ARM64 MSIs.

## Requirements

- **System:** Windows 10 version 1809+ or Windows 11 with the desktop interface (x64) with 64-bit Windows PowerShell 5.1.
- **Workspace:** A short, writable source directory path **without spaces**. This restriction comes from the upstream NASM rules.
- **Network:** Internet access for the first build and any uncached dependencies.
- **Permissions:** Administrator privileges for installing or modifying Visual Studio components.

## Automatic setup

**You do not need to install Visual Studio beforehand.** The script checks for Visual Studio 2022 or newer and adds any missing C++ tools and Windows SDK components. If Visual Studio is absent, it installs Visual Studio Build Tools automatically.

The script also sets up Git, CMake, Ninja, LLVM, NASM, .NET and WiX as needed. It reads the LLVM version from the upstream workflow and tries portable LLVM and NASM packages before installing them.

If 32-bit PowerShell is missing, the script checks the x86 and x64 Visual C++ runtimes before Visual Studio setup and updates missing or outdated runtimes system-wide.

The script reuses compatible tools and cached downloads. It can install WinGet automatically if a package needs it.

## Usage

### Run the standalone script

Save [openhashtab_build_bootstrapper.ps1](https://raw.githubusercontent.com/ElektroStudios/OpenHashTab-Build-Bootstrapper/main/src/openhashtab_build_bootstrapper.ps1) in a writable folder, review it and open PowerShell there. If you cloned this repository, open PowerShell in `src/`.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\openhashtab_build_bootstrapper.ps1"
```

Type a menu number and press **Enter**. Review the configuration, then enter **Y** to start or **N** to cancel. Choose **0** to exit the menu.

The script clones the official `master` branch in standalone mode. For an existing checkout, copy the script beside [build_all.ps1](https://github.com/namazso/OpenHashTab/blob/master/build_all.ps1) and launch it there.

| Folder beside the standalone script | Contents |
| --- | --- |
| `OpenHashTab/` | Reusable source checkout |
| `OpenHashTab-toolchain/` | Build tools and cached downloads |
| `OpenHashTab-build/` | A new dated folder for each successful build |

In an existing checkout, installers go to `build/installer/`. For x64, choose `OpenHashTab_User_x64.msi` for the current user or `OpenHashTab_Machine_x64.msi` for all users.

### Examples

Run these commands from the folder containing the script.

```powershell
# Update the managed checkout before building
.\openhashtab_build_bootstrapper.ps1 -UpdateSource

# Use the available tools without installing missing prerequisites
.\openhashtab_build_bootstrapper.ps1 -NoInstall

# Select an existing Visual Studio instance and prevent changes
.\openhashtab_build_bootstrapper.ps1 -VisualStudioPath 'C:\Program Files\Microsoft Visual Studio\18\Professional' -NoVisualStudioChanges
```

## Command-line options

| Parameter | Description |
| --- | --- |
| `-VisualStudioPath <path>` | Select a registered Visual Studio instance. |
| `-NoVisualStudioChanges` | Prevent Visual Studio installation or modification. |
| `-AllowPrerelease` | Allow changes to a prerelease instance. |
| `-UpdateSource` | Update the managed source by fast-forward only. Local changes block the update. |
| `-NoInstall` | Disable automatic installation of missing prerequisites, including WinGet. |
| `-NoPause` | Skip the final Enter prompt. |

## Known Limitations

- **Windows Server Core:** Not supported. WinGet requires `IsWow64Process2` and MSIX/AppX and cannot run on Server Core.

## AI Agent Support

Contributors can use [AGENTS.md](AGENTS.md) or [CLAUDE.md](CLAUDE.md) for project guidance and [tests/](tests/) for regression checks. These files are optional when running the standalone script.

## Disclaimer

**The script is provided as-is. Use it at your own risk.** Review the script and the selected source revision before granting administrator privileges or allowing changes to Visual Studio.

This independent community project is unaffiliated with the upstream developers. Redistribution of compiled binaries is subject to the applicable upstream and third-party licenses.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.
