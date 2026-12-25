# Batch System Optimizer: toolkit preview

A portable, hardware-aware Windows repair, maintenance and optimization toolkit for everyone. This is a development preview, not a verified production release. The original scripts are retained separately for historical reference.

## Getting started

Download or clone the repository and run `toolkit/Start-Toolkit.cmd` on Windows 10 or 11 using the native Windows PowerShell 5.1 host. The launcher respects your PowerShell execution policy. Review downloaded scripts before running them; if your organization blocks scripts, contact your administrator. No packages, accounts, background service or global execution-policy change are required.

Start with the health report. Run as your normal user for user settings; open an elevated Windows PowerShell session only when you explicitly want to execute Windows repair commands. If using a different administrator account, its HKCU settings are separate from yours.

### Command line

From Windows PowerShell in the repository folder:

```powershell
.\toolkit\Toolkit.ps1 -Mode List
.\toolkit\Toolkit.ps1 -Mode Report
.\toolkit\Toolkit.ps1 -Mode Tweak -Id show-extensions
.\toolkit\Toolkit.ps1 -Mode Tweak -Id show-extensions -Execute
.\toolkit\Toolkit.ps1 -Mode Backups
.\toolkit\Toolkit.ps1 -Mode Restore -Session <session-guid>
.\toolkit\Toolkit.ps1 -Mode Restore -Session <session-guid> -Execute
.\toolkit\Toolkit.ps1 -Mode Repair -Id image-check
.\toolkit\Toolkit.ps1 -Mode Repair -Id disk-check -Drive C:
```

Replace the example session placeholder with the real GUID. Tweak, restore and repair commands preview by default. Add `-Execute` only after inspecting the planned operation. The menu also asks for an explicit typed confirmation. Running a preview never changes registry settings or executes a native repair command.

## First milestone

- System inventory: Windows build/architecture, CPU, GPU and driver, RAM, fixed volumes, battery indication, active power plan, hypervisor and VBS status. It does not deliberately collect account names, machine names, serial numbers, IP addresses or MAC addresses.
- Integrity checks: DISM CheckHealth and ScanHealth, SFC verifyonly, and a selected fixed drive's read-only CHKDSK status check. No drive is scanned automatically.
- Opt-in repairs: DISM RestoreHealth and SFC scannow. These may change Windows components, can take time, may require network access/restart and are **not reversible** by the toolkit. No reboot is automatically requested.
- Example reversible Explorer preferences: file extensions and ordinary hidden files. No performance claim is made for these settings.
- Each applied setting records its exact previous DWORD value or absence in a unique backup file under `%LOCALAPPDATA%\BatchSystemOptimizer\Backups` before writing. The tool verifies applied and restored values, limits restoration to known current-user settings, and refuses to overwrite a conflicting newer setting. Keep this backup folder.
- No forced network resets, driver changes, security disabling, RAM thresholds, HPET changes, debloat or third-party downloads in the preview.


## GPU / DWM troubleshooting and app isolation

Open toolkit menu **7**. Start with **Measure GPU usage** or **Save a before-test snapshot** while the symptom is occurring. The sampler ranks individual process/adapter/engine averages and peaks (3D, video encode/decode, compute and copy), labels incomplete samples, identifies the busiest fully sampled DWM 3D engine, inventories the adapters and reads the HAGS/MPO registry configuration. NVIDIA clock, power, and utilization snapshots are included when an installed NVIDIA SMI utility is available. No graphics settings are changed during sampling.

For a controlled app test:

1. Open your usual apps, keep the desktop or VR/game scene and refresh rates consistent, and save a labeled before-test snapshot (approximately 15 seconds).
2. Close or disable **one** suspected background app, overlay or capture feature yourself. Never terminate DWM. The toolkit does not force-close processes.
3. Wait for the workload to settle, then compare to the saved session. The tool shows both engine tables, app/engine-type comparisons and the DWM difference in percentage points if comparable, and saves the after-test snapshot. An absent app in the ranked table is not evidence of zero GPU use. Separate engines and adapters must not be added together as total GPU utilization; clock speeds and workload changes can change utilization percentages without equivalent changes in performance.
4. Repeat with the original configuration or reopen the app to confirm the result. Check frame timing, stutter and actual responsiveness, not just utilization.

If the report detects the known disabled-MPO override (HKLM, DWM, OverlayTestMode, DWORD 5), menu **5** can optionally restore the Windows default by removing **only** that value. This is a controlled trial, not a universal performance fix. If no override exists the tool does nothing; unknown values/types are rejected. The operation requires an elevated Windows PowerShell session under the same Windows account, captures a valid baseline and writes a unique exact rollback record before changing the registry, and verifies the new state. Restart Windows manually and compare to the MPO trial session. If flickering, stuttering, capture or VR regressions appear, use menu **6** to restore the original DWORD, then restart. The rollback refuses to overwrite a different current override. HAGS, GPU profiles, power settings, HDR, G-SYNC, monitor refresh rates, SteamVR and application settings are **never changed** by this module.

Snapshots and MPO backups are separate from Explorer backups, stored locally in the current user's %LOCALAPPDATA%\BatchSystemOptimizer\GraphicsSessions. They include the user SID for rollback validation and app names, GPU models, driver/display information and sampled measurements. Do not include sensitive information in labels; review the file before sharing it. Preserve the backup directory and use the same machine and Windows account for rollback. Backups do not detect an external writer that changes a setting and then returns it to the exact same state.

Examples (Windows PowerShell from the repository root):

~~~powershell
.\toolkit\Toolkit.ps1 -Mode GraphicsReport
.\toolkit\Toolkit.ps1 -Mode GraphicsCapture -Label "Normal desktop, overlay open"
.\toolkit\Toolkit.ps1 -Mode GraphicsSessions
.\toolkit\Toolkit.ps1 -Mode GraphicsCompare -Session <session-guid>
.\toolkit\Toolkit.ps1 -Mode MpoDefault
.\toolkit\Toolkit.ps1 -Mode MpoDefault -Execute
.\toolkit\Toolkit.ps1 -Mode MpoRollback -Session <trial-session-guid>
.\toolkit\Toolkit.ps1 -Mode MpoRollback -Session <trial-session-guid> -Execute
~~~

Replace angle-bracket placeholders with real GUIDs. MPO commands preview unless explicitly executed. For registry changes, reopen the toolkit as administrator; no reboot is forced. GPU counters depend on a compatible WDDM driver and Windows performance provider. The sampler attempts a language-neutral CIM fallback if the standard counters are unavailable; missing/unstable DWM data blocks the MPO trial. A runtime MPO capability is not guaranteed merely by the absence of the override.

References: [NVIDIA MPO support and restoration instructions](https://nvidia.custhelp.com/app/answers/detail/a_id/5157), [Microsoft GPU utilization and presentation counters](https://learn.microsoft.com/en-us/windows/win32/direct3dtools/pix/articles/timing-captures/pix-timing-captures).


## Testing and compatibility

Target: Windows 10/11 clients, Intel/AMD/ARM64 processors, desktops/laptops, and common GPU vendors. The architecture is hardware-neutral; real-world compatibility on all those platforms is not established yet. Windows 10 users need a supported servicing arrangement; the toolkit cannot make an unsupported operating system secure.

Run `powershell.exe -NoProfile -File .\toolkit\Tests\Smoke.ps1` on a test machine. Tests parse all scripts, exercise preview, backup, restoration of absent/existing DWORD values and conflict handling using a temporary isolated HKCU key, and collect a system report. Graphics tests use synthetic per-process GPU data and an isolated HKCU key to exercise app comparison, MPO preview, backup-before-change, rollback and conflict handling. They do not run repairs or modify the actual DWM registry key. CI targets Windows PowerShell on a hosted Windows runner; physical hardware and repair operations require separate testing.

## References

- Microsoft: [Repair a Windows image](https://learn.microsoft.com/windows-hardware/manufacture/desktop/repair-a-windows-image?view=windows-11)
- Microsoft: [System File Checker](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/sfc)
- Microsoft: [CHKDSK](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/chkdsk)

## Roadmap

1. Extend compatibility detection and supported OS tests; add a structured operation log and restore-point status.
2. Add signed/versioned tweak catalog with preconditions, risk labels, per-tweak evidence, verification and backup. Audit every existing registry, timer, adapter, GPU and privacy tweak before migrating it. Add offline previews and custom profiles.
3. Build targeted Windows Update, network, USB, storage and boot diagnostics; repair only detected problems and explicitly select affected components. Add selected-drive scheduled standard repair and extended recovery separately.
4. Add reversible privacy and app management, with exclusions and supported Windows editions/builds. Validate Chris Titus and browser integrations; never download and execute unreviewed code by default.
5. Add GPU vendor profiles, workload presets and reproducible before/after benchmarks; do not promise performance gains without evidence.
6. Build a distinct native Windows GUI (C#/WPF candidate), retain the CLI, add releases, documentation, accessibility and localization.

No changes to the legacy optimizer are automatically applied. Existing NVIDIA and third-party presets require separate validation.
