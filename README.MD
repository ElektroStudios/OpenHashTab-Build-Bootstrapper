# OpenHashTab Interactive Build Bootstrapper

## Overview

This repository provides `bootstrap_and_build_interactive.ps1`, a standalone, interactive PowerShell script designed to automate the entire [OpenHashTab](https://github.com/namazso/OpenHashTab) build process, from preparing the build environment and installing missing dependencies to compiling the selected architectures and generating validated MSI installers.

It complements the existing `build_all.ps1` without modifying or replacing it.

> [!IMPORTANT]
> **Requirements & Supported Environments**
> - **Supported OS:** Conventional **Windows Desktop** installations (**Windows 10 1809+ / Windows 11**).
> - **Unsupported OS:** **Windows Server Core** and Windows versions earlier than Windows 10 1809 are **not supported**. Due to hard reliances on `IsWow64Process2` and MSIX/AppX, WinGet cannot officially run on Windows Server Core ([microsoft/winget-cli](https://github.com/microsoft/winget-cli#readme)).
> - **Privileges:** Must be executed from an **elevated** Windows PowerShell console (Administrator).

## Motivation

I simply wanted to build OpenHashTab with the latest commits without having to wait for another official release, as it has been over a year since the previous one.

Rather than manually setting up the build environment, resolving dependencies, and running the individual build commands every time, I ended up developing this script to automate the entire process.

My goal was a fully automated, hassle-free, **click-and-forget experience**: select the desired architectures, let the script handle everything else, and come back to the generated installers without having to manually install dependencies or intervene throughout the process.

This will be useful not only for my immediate needs but also whenever I want to build a newer revision of OpenHashTab in the future.

I have tried to make the script as portable, self-contained, and environment-independent as reasonably possible, so that other users and developers can benefit from it rather than having it tailored exclusively to my own development environment.

> [!NOTE]
> **Why this standalone repository exists:** This script was originally submitted as a contribution to OpenHashTab ([PR #283](https://github.com/namazso/OpenHashTab/pull/283#issuecomment-7561523402)). It was abruptly closed by [@namazso](https://github.com/namazso) with a dismissive response—suggesting users *"can just ask Claude"* and disingenuously citing a failed test run in a Windows Server Core container (an environment where WinGet is officially unsupported by Microsoft) as a cheap gotcha. Rather than accepting that bad-faith attitude or letting a working, repeatable automation tool go to waste, I decided to publish and maintain it here independently for anyone who actually wants to build OpenHashTab locally without hassle, and without having to deal with that attitude.

> [!NOTE]
> **Why this standalone repository exists:** This script was originally submitted as a contribution to OpenHashTab ([PR #283](https://github.com/namazso/OpenHashTab/pull/283#issuecomment-7561523402)), where it was abruptly closed by [@namazso](https://github.com/namazso) with a dismissive response:
> - Assuming anyone wanting to build from source already has the entire C++ toolchain installed out of the box.
> - Suggesting that otherwise people *"can just ask Claude"* instead of using a repeatable, deterministic build script.
> - Disingenuously citing a failed test run in a Windows Server Core container—an environment where WinGet is officially unsupported by Microsoft—as a cheap gotcha.
>
> Rather than accepting that bad-faith dismissal or letting a working, repeatable automation tool go to waste, I decided to publish and maintain it here independently for anyone who actually wants to build OpenHashTab locally without hassle—and without having to deal with that kind of attitude.

## Screenshots

<p align="center">
  <img src="https://github.com/user-attachments/assets/c3bdb574-ed6e-48a7-b7c9-3d78afa05af4" width="48%" alt="1" />
  <img src="https://github.com/user-attachments/assets/d1283fd6-d150-4e02-bf58-e2ac421e1780" width="48%" alt="2" />
</p>

<p align="center">
  <img src="https://github.com/user-attachments/assets/28478ac1-c353-4db8-98c8-84e7693adf41" width="48%" alt="3" />
  <img src="https://github.com/user-attachments/assets/5882f20b-4d63-43de-b276-7e9d8ccbe56b" width="48%" alt="4" />
</p>

<p align="center">
  <img src="https://github.com/user-attachments/assets/aaeea20d-e3e1-44ec-8d62-6eecc23f2e13" width="48%" alt="5" />
  <img src="https://github.com/user-attachments/assets/ca7053fa-580c-450c-8fce-b84d382a30db" width="48%" alt="6" />
</p>

## Features

### Interactive architecture selection

The script provides an interactive console menu with the following options:

- x64
- x86
- ARM64
- x64 + x86
- All architectures
- Exit

Only the dependencies and installer targets required by the selected architectures are processed.

The script automatically accounts for the x86 shell extension required by the official x64 and ARM64 installers, preserving the original packaging behavior.

### Automatic dependency detection and installation

The script detects, validates, reuses, and, when necessary, installs the following prerequisites:

- **WinGet**, including automatic App Installer registration or provisioning through Microsoft's `Microsoft.WinGet.Client` PowerShell module.
- **Git**.
- **Visual Studio Build Tools**, when no suitable Visual Studio installation is available.
- **MSVC build tools and ATL libraries**, according to the selected target architectures.
- **Windows SDK**, including validation of the required headers and architecture-specific libraries.
- **LLVM**, including `clang-cl`, `lld-link`, and `llvm-rc`.
- **NASM**.
- **CMake**.
- **Ninja**.
- **.NET SDK**, when required to provision WiX.
- **WiX Toolset**.
- **Required WiX extensions**, including detection of missing, incompatible, or damaged extensions.

Compatible tools that are already installed are reused whenever possible, avoiding unnecessary downloads, installations, and modifications to the existing development environment.

### Dynamic dependency resolution

Rather than duplicating dependency version constants, the script derives build requirements directly from the current local repository checkout:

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

### Windows PowerShell 5.1 compatibility

The script runs using **Windows PowerShell 5.1**, which is built into supported Windows installations.

Unlike `build_all.ps1`, it does not require PowerShell 7.4 or later to be installed separately, eliminating an additional prerequisite for users who simply want to build OpenHashTab.

This is achieved by creating a temporary, PowerShell 5.1-compatible adaptation of the original build script, including explicit native command exit-code handling.

The original `build_all.ps1` remains untouched.

### Automated compilation and packaging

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

### Reliability and minimal side effects

The script follows a fail-fast approach and explicitly checks native command exit codes.

It also provides:

- Automatic Visual Studio Installer diagnostic log collection when installation fails.
- Temporary NuGet configuration for WiX provisioning without modifying the user's existing NuGet settings.
- Proper handling of WinGet console encoding and progress reporting.
- Process-scoped PATH changes rather than permanent PATH modifications.
- Cleanup of temporary build scripts and configuration files.
- Detection of unsupported upstream build-script changes.
- No automatic repository cloning, pulling, branch switching, or modification of tracked source files.

### Optional command-line parameters

The following parameters provide additional control over the automation:

- `-VisualStudioPath`: selects a specific Visual Studio installation.
- `-AllowPrerelease`: permits modifying a prerelease Visual Studio installation when necessary.
- `-NoVisualStudioChanges`: prevents Visual Studio installation or modification.
- `-NoInstall`: prevents automatic installation of missing dependencies.
- `-NoPause`: disables the final interactive pause.

## Usage

1. Clone or download the [OpenHashTab](https://github.com/namazso/OpenHashTab) repository.
2. Place `bootstrap_and_build_interactive.ps1` in the root of the OpenHashTab repository, alongside `build_all.ps1`.
3. Run it from an elevated Windows PowerShell console:

```powershell
.\bootstrap_and_build_interactive.ps1
```

Select the desired architecture from the interactive menu. The script will take care of preparing the build environment, compiling the project, and generating the corresponding installers.

## Testing & Known Limitations

I have tested the script during development in two different Windows environments:

- **An existing local development environment** with two Visual Studio 2026 installations: Visual Studio Professional and Visual Studio Professional Insiders. This was used to test multiple-instance detection, toolchain selection, and the reuse of existing dependencies.
- **A clean Windows virtual machine** initially lacking Visual Studio, WinGet, Git, and the other required build tools. This was used to test automatic dependency provisioning from scratch.

These environments helped identify and address several edge cases involving dependency discovery, Visual Studio installation, console encoding, NuGet source configuration, and WiX extension management.

**Known limitations:**

- **Windows Server Core:** Not supported. This script relies on WinGet for automatic dependency provisioning, and Microsoft's own documentation explicitly states that WinGet cannot run on Windows Server Core (or Windows versions earlier than Windows 10 1809) due to hard reliances on `IsWow64Process2` and MSIX ([microsoft/winget-cli#readme](https://github.com/microsoft/winget-cli#readme)). Server Core support is tracked upstream as an open feature request ([microsoft/winget-cli#6027](https://github.com/microsoft/winget-cli/issues/6027)).
- **Stripped-down ("Lite") Windows installations:** Environments missing the x86 version of Windows PowerShell 5.1 may fail during Visual Studio Installer execution, even on x64 systems. Automatically repairing missing or damaged operating system components is outside the scope of this script.

Further testing on different Windows installations and hardware configurations is welcome.

## Disclaimer

This is an independent community tool created to provide an optional, convenient way to build OpenHashTab locally. It is not officially affiliated with or maintained by the OpenHashTab project.