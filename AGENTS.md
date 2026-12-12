# OpenHashTab Build Bootstrapper

## Mandatory project skill

Use `openhashtab-build-bootstrapper` for every repository task, including implementation, review, defect investigation, testing, refactoring, documentation and release preparation.

Select exactly one local copy:
- OpenAI Codex and compatible agents: `.agents/skills/openhashtab-build-bootstrapper/SKILL.md`.
- Claude Code: `.claude/skills/openhashtab-build-bootstrapper/SKILL.md`.
- Other agents: use native discovery or the `.agents/skills/` copy.

If the preferred copy is unavailable, use the identical alternative. Resolve references relative to the selected skill. Report inaccessible instructions; do not claim compliance with unread material.

## Non-negotiable requirements

- Read the skill and mandatory references in full, then all relevant task references. Inspect the actual script, README and selected upstream checkout before relying on descriptive baselines. Explicit user requirements take precedence over general defaults.
- Maintain a self-contained, interactive bootstrapper for x64 Windows and Windows PowerShell 5.1. Preserve both standalone and existing-checkout usage, the six-option architecture menu, all command-line contracts, and the distinction between compilation and MSI targets (x64/ARM64 require x86 support binaries).
- Derive dependency requirements dynamically from the selected local upstream revision: LLVM and WiX pins, WiX extension identities/versions, CMake minimum, presets and upstream PowerShell compatibility. Use real installed MSVC/ATL/SDK files and the selected Visual Studio catalog rather than fixed SDK versions. Reject ambiguous, missing or unsupported declarations before the affected provisioning or build step. Do not equate latest with compatible.
- Prefer verified compatible installed tools and validated caches. Install only missing requirements; never force upgrades, downgrades, repairs, branch switches or destructive cleanup. Respect `-NoInstall` throughout, `-NoVisualStudioChanges` for VS mutations, and explicit prerelease selection policy. No GCC/MinGW/WinLibs/Qt/UPX dependency exists in this build pipeline; do not introduce these unless explicitly required and validated.
- Preserve package integrity checks, Microsoft's bootstrapper Authenticode validation, official sources, WinGet native console behavior, versioned private WiX installations and isolated NuGet configuration. For any future direct downloads, verify trusted published hashes before extraction/execution where available; never pretend the generated MSI hash proves download integrity.
- Preserve the original upstream files, temporary PowerShell 5.1 adapter safeguards, explicit native exit-code handling, selected MSVC/SDK pinning, optional signing, WiX validation and expected MSI checks. Do not bypass an unsupported upstream format or a failed build.
- Preserve source revisions, local changes, unrelated files and user-owned installations. Keep process environment changes scoped and restored, temporary files operation-owned, and console headings/spacing and diagnostics readable. Do not claim test success that was not observed.
- Keep README and both skill trees consistent with actual behavior. Do not commit, push, tag, publish, release or change version without explicit authorization. Deliver changed/new files in a ZIP when requested and identify obsolete paths to remove; both skill copies must be byte-identical.

## Repository layout

Maintain the standalone entry point at `src/openhashtab_build_bootstrapper.ps1`. Keep `tests/` at the root and run the PowerShell tests from there. Resolve standalone defaults beside the script, including when it lives in `src/`. Keep existing checkout behavior and explicit overrides.
