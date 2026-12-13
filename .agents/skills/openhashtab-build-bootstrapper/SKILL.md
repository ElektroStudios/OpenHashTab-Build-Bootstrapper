---
name: openhashtab-build-bootstrapper
description: Maintain and review the standalone OpenHashTab Windows PowerShell 5.1 build bootstrapper, including dynamic upstream requirement extraction, Git source acquisition, Visual Studio/MSVC/ATL/SDK discovery, LLVM/CMake/Ninja/NASM/WiX provisioning, temporary upstream script adaptation, MSI validation, regression testing, documentation and releases.
---
# OpenHashTab Build Bootstrapper engineering protocol

Use this skill for every repository task. Read the mandatory references in full before editing and consult every relevant task reference. The current source and explicit user requirements override stale descriptive baseline details; proposed enhancements are not implemented features.

## Mandatory references (all tasks)

- [Repository and contracts](references/repository-and-contracts.md): scope, build modes, inputs and outputs.
- [Coding standards](references/coding-standards.md): Windows PowerShell 5.1, defensive programming and process semantics.
- [Safety and integrity](references/safety-and-integrity.md): filesystem ownership, network trust, dependency and publication safeguards.

## Task-specific references

- [Source acquisition](references/source-acquisition.md): standalone cloning, checkout detection and update policy.
- [Toolchain resolution](references/toolchain-resolution.md): dynamic upstream extraction, physical VS/MSVC/ATL/SDK inventory, exact and minimum version rules, WiX and NuGet.
- [Build and deployment](references/build-and-deployment.md): compatibility adapter, architecture selection, CMake and MSI packaging.
- [Testing and verification](references/testing-and-verification.md): parser fixtures, mock installers, real Windows verification and negative cases.
- [Lessons and regressions](references/lessons-and-regressions.md): historical safeguards and known limits.
- [Delivery and release](references/delivery-and-release.md): scope, changed-only ZIP delivery, synchronized skills and documentation.

## Workflow

1. Inspect the supplied checkout, script, README and relevant upstream files at the revision actually selected for the build. Separate implemented behavior, engineering requirements and future enhancements.
2. Define scope, required invariants, user-authorized side effects, failure/cancellation semantics and architecture requirements. Preserve both build modes.
3. Extract declared upstream requirements as data, not executable configuration. Validate exact/minimum semantics and supported structures. Prefer compatible installed tools and reusable versioned caches before provisioning missing dependencies.
4. Review the selected VS instance, actual target-specific libraries, SDK selection, native execution, temporary adapter structure, signing and MSI checks as a single pipeline. Never silence failures to obtain a superficially successful build.
5. Test relevant positive and negative cases; use isolated Windows environments for installer and build tests. Report exact test evidence and limits. Do not claim a tested MSI install from mere static inspection or file presence.
6. Update documentation and skills if contracts change; synchronize both copies and deliver only requested changes. Do not modify Git history or remote state.

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

If portable LLVM or NASM is unavailable, use WinGet and recheck the tools. LLVM must still match the exact upstream CI version.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

Run `tests/Test-Fallbacks.ps1` offline and test setup on a disposable Windows VM.

## Windows menus and publication

Check target-independent workspace paths before the menu. Use `Read-BuildSelection` and `Read-MenuChoice` for line input with Enter, no default, `[0] Exit` and a blank line after each response. Keep configuration labels aligned. Format displayed counts with regional N0 and fractional measurements with N1. Preserve exact versions, hashes, native tool output and machine input.

Use `Get-BuildOutputPath` for Windows publication folders. The invariant local format is `yyyy∕MM∕dd HH∶mm∶ss` with U+2215 and U+2236. Use the first free name, adding ` (2)` only on collision, then ` (3)` and so on. Never overwrite previous results or include build options, random IDs or milliseconds in the folder name. Keep private staging names unique. Run `tests/Test-Consistency.ps1` and the project-specific publication tests.

Validate NASM path restrictions before the architecture menu. Preserve the upstream build/installer path in an existing checkout.


## Cross-project consistency

Keep each script self-contained. Run `tests/Test-Consistency.ps1` locally and add `-CompareSiblings` when all six projects share a parent. Update matching functions and their callers together. Use `.staging-` for publication, `.work-` for source snapshots, `.kit-` for extracted tools and `.dl-*.part` for transfers. Keep temporary names private. Clean up only owned paths and never follow directory links.
Lock the toolchain and source before modifying them. Validate a new checkout under `.clone-` before moving it into place. Only update a clean checkout by fast-forward.
