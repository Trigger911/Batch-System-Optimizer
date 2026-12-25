# Windows PowerShell 5.1. Diagnostics are hardware-neutral; only the known MPO override is writable.
$script:SampleCount = 15
$script:DwmKey = 'SOFTWARE\Microsoft\Windows\Dwm'
$script:GraphicsKey = 'SYSTEM\CurrentControlSet\Control\GraphicsDrivers'

function Open-GraphicsKey([string]$Path, [bool]$Writable = $false) {
    [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path, $Writable)
}
function Read-GraphicsValue([string]$Path, [string]$Name) {
    $key = Open-GraphicsKey $Path
    if ($null -eq $key) { return [pscustomobject]@{ KeyPresent=$false; Present=$false; Kind=$null; Value=$null } }
    try {
        if ($key.GetValueNames() -notcontains $Name) {
            return [pscustomobject]@{ KeyPresent=$true; Present=$false; Kind=$null; Value=$null }
        }
        $kind = $key.GetValueKind($Name)
        [pscustomobject]@{ KeyPresent=$true; Present=$true; Kind=$kind.ToString(); Value=$key.GetValue($Name) }
    } finally { $key.Dispose() }
}
function Get-MpoState {
    $state = Read-GraphicsValue $script:DwmKey 'OverlayTestMode'
    if (-not $state.KeyPresent) { return 'KeyMissing' }
    if (-not $state.Present) { return 'Default' }
    if ($state.Kind -eq 'DWord' -and $state.Value -eq 5) { return 'DisabledOverride' }
    'UnknownOverride'
}
function Assert-GraphicsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'This machine-wide change requires an elevated Windows PowerShell session under the same Windows account. Diagnostics and previews do not require elevation.'
    }
}
function Get-GraphicsSid { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
function Get-GraphicsBoot {
    (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime().ToString('o')
}
function Get-GraphicsRoot {
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BatchSystemOptimizer\GraphicsSessions'
}
function Get-NvidiaSnapshot {
    # Use only installed tools in known locations, never a downloaded executable or arbitrary PATH lookup.
    $paths = @(Join-Path $env:SystemRoot 'System32\nvidia-smi.exe')
    if ($env:ProgramFiles) { $paths += Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe' }
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            try {
                $lines = @(& $path '--query-gpu=name,pstate,clocks.gr,clocks.mem,utilization.gpu,power.draw,temperature.gpu' '--format=csv' 2>$null)
                if ($LASTEXITCODE -eq 0) { return $lines }
            } catch {}
        }
    }
}
function Get-GraphicsSamples {
    # Prefer the same Windows GPU Engine counters used for manual troubleshooting.
    try {
        $sets = @(Get-Counter '\GPU Engine(*)\Utilization Percentage' -SampleInterval 1 -MaxSamples $script:SampleCount -ErrorAction Stop)
        if ($sets.Count -ne $script:SampleCount) { throw 'Incomplete counter sample.' }
        $rows = @(foreach ($set in $sets) {
            foreach ($s in $set.CounterSamples) {
                if ($s.Status -in 0,1 -and $s.CookedValue -ge 0 -and $s.CookedValue -le 100) {
                    [pscustomobject]@{ Instance=$s.InstanceName; Utilization=[double]$s.CookedValue }
                }
            }
        })
        if ($rows.Count -eq 0) { throw 'No valid GPU Engine counter samples.' }
        return [pscustomobject]@{ Source='GPU Engine performance counters'; Rows=$rows }
    } catch {
        # CIM class/property names are language-neutral; may not be available on every WDDM driver.
        Write-Warning 'GPU Engine counters unavailable; attempting the CIM GPU performance provider.'
        $rows = @(for ($i=0; $i -lt $script:SampleCount; $i++) {
            if ($i -gt 0) { Start-Sleep -Seconds 1 }
            foreach ($s in (Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop)) {
                if ($null -ne $s.UtilizationPercentage -and $s.UtilizationPercentage -ge 0 -and $s.UtilizationPercentage -le 100) {
                    [pscustomobject]@{ Instance=$s.Name; Utilization=[double]$s.UtilizationPercentage }
                }
            }
        })
        if ($rows.Count -eq 0) { throw 'GPU performance provider returned no valid samples. No change was made.' }
        [pscustomobject]@{ Source='CIM GPU Engine performance provider'; Rows=$rows }
    }
}
function Measure-GraphicsEngines($Rows, [hashtable]$Names) {
    foreach ($group in ($Rows | Group-Object Instance)) {
        if ($group.Name -notmatch '^pid_(\d+)_(luid_[^_]+_[^_]+)_phys_(\d+)_eng_(\d+)_engtype_(.+)$') { continue }
        $processId = [int]$Matches[1]
        $adapter = $Matches[2]
        $physical = [int]$Matches[3]
        $engine = [int]$Matches[4]
        $engineType = $Matches[5]
        $name = if ($Names.ContainsKey($processId)) { $Names[$processId] } else { 'Unknown/exited' }
        $stat = $group.Group | Measure-Object Utilization -Average -Maximum
        [pscustomobject]@{
            Process=$name; PID=$processId; Adapter=$adapter; Physical=$physical
            Engine=$engine; Type=$engineType; Samples=$stat.Count
            Average=[math]::Round($stat.Average,2); Maximum=[math]::Round($stat.Maximum,2)
        }
    }
}
function Get-ToolkitGraphicsReport {
    [CmdletBinding()]
    param()
    $names = @{}
    $before = @(Get-Process)
    foreach ($p in $before) { $names[[int]$p.Id] = $p.ProcessName }
    $dwmIdsBefore = @($before | Where-Object ProcessName -eq 'dwm' | Select-Object -ExpandProperty Id | Sort-Object)
    $telemetryBefore = @(Get-NvidiaSnapshot)
    Write-Host 'Measuring GPU engines for approximately 15 seconds. Keep your workload consistent.'
    $sample = Get-GraphicsSamples
    $after = @(Get-Process)
    $dwmIdsAfter = @($after | Where-Object ProcessName -eq 'dwm' | Select-Object -ExpandProperty Id | Sort-Object)
    foreach ($p in $after) {
        if (-not $names.ContainsKey([int]$p.Id)) { $names[[int]$p.Id] = $p.ProcessName }
        elseif ($names[[int]$p.Id] -ne $p.ProcessName) { $names[[int]$p.Id] = 'PID changed' }
    }
    $engines = @(Measure-GraphicsEngines $sample.Rows $names | Sort-Object Average -Descending)
    # Do not add different engines/adapters: percentages represent separate busy times.
    $dwm = @($engines | Where-Object { $_.Process -eq 'dwm' -and $_.Type -eq '3d' -and $_.Samples -eq $script:SampleCount } | Select-Object -First 1)
    $valid = $dwm.Count -eq 1 -and $dwmIdsBefore.Count -gt 0 -and (($dwmIdsBefore -join ',') -eq ($dwmIdsAfter -join ','))
    $hags = Read-GraphicsValue $script:GraphicsKey 'HwSchMode'
    $hagsText = if (-not $hags.Present) { 'No explicit override' } elseif ($hags.Kind -eq 'DWord' -and $hags.Value -eq 1) { 'Configured off' } elseif ($hags.Kind -eq 'DWord' -and $hags.Value -eq 2) { 'Configured on' } else { 'Unknown override' }
    $adapters = @()
    try { $adapters = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | Select-Object Name,DriverVersion,CurrentHorizontalResolution,CurrentVerticalResolution,CurrentRefreshRate) } catch { Write-Warning 'Display adapter inventory unavailable.' }
    [pscustomobject]@{
        Schema=1; Utc=[DateTime]::UtcNow.ToString('o'); BootUtc=(Get-GraphicsBoot)
        Source=$sample.Source; SampleCount=$script:SampleCount; DwmValid=$valid
        DwmAverage=$(if ($valid) { $dwm[0].Average } else { $null })
        DwmPeak=$(if ($valid) { $dwm[0].Maximum } else { $null })
        DwmEngine=$(if ($valid) { $dwm[0] } else { $null })
        Mpo=(Get-MpoState); Hags=$hagsText; Adapters=$adapters
        NvidiaBefore=$telemetryBefore; NvidiaAfter=@(Get-NvidiaSnapshot)
        TopEngines=@($engines | Where-Object Average -gt 0 | Select-Object -First 25)
    }
}
function Show-ToolkitGraphicsReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report)
    Write-Host "MPO: $($Report.Mpo) (registry override, not runtime capability); HAGS: $($Report.Hags)"
    Write-Host "Counter source: $($Report.Source); samples: $($Report.SampleCount)"
    if ($Report.DwmValid) {
        Write-Host "Busiest DWM 3D engine: $($Report.DwmAverage)% average / $($Report.DwmPeak)% peak"
    } else { Write-Warning 'No complete, stable DWM 3D measurement. Do not interpret missing data as zero.' }
    $Report.Adapters | Format-Table -AutoSize | Out-Host
    $Report.TopEngines | Format-Table Process,PID,Type,Adapter,Physical,Engine,Samples,Average,Maximum -AutoSize -Wrap | Out-Host
    if ($Report.NvidiaBefore) { Write-Host 'NVIDIA telemetry before:'; $Report.NvidiaBefore | Out-Host }
    if ($Report.NvidiaAfter) { Write-Host 'NVIDIA telemetry after:'; $Report.NvidiaAfter | Out-Host }
    Write-Host 'Each row is an individual engine, not additive total GPU usage. Clocks, workload, sampling coverage and available engines influence readings.'
}
function Save-GraphicsSession([string]$Kind, [string]$Label, $Report) {
    $root = Get-GraphicsRoot
    $null = New-Item -ItemType Directory -Path $root -Force -ErrorAction Stop
    $id = [guid]::NewGuid().ToString('D')
    $path = Join-Path $root "$id.json"
    $record = [ordered]@{
        Schema=1; Session=$id; UserSid=(Get-GraphicsSid); Kind=$Kind; Label=$Label
        OriginalValue=$(if ($Kind -eq 'MpoTrial') { 5 } else { $null })
        OriginalKind=$(if ($Kind -eq 'MpoTrial') { 'DWord' } else { $null })
        Baseline=$Report
    }
    $temp = "$path.tmp"
    try {
        $record | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $temp -Encoding UTF8 -ErrorAction Stop
        [IO.File]::Move($temp,$path)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
    $id
}
function Read-GraphicsSession([guid]$Session) {
    if ($Session -eq [guid]::Empty) { throw 'Specify a valid graphics session GUID.' }
    $id = $Session.ToString('D')
    $record = Get-Content -LiteralPath (Join-Path (Get-GraphicsRoot) "$id.json") -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($record.Schema -ne 1 -or $record.Session -ne $id -or $record.UserSid -ne (Get-GraphicsSid) -or
        $record.Kind -notin 'AppSnapshot','MpoTrial' -or $record.Baseline.Schema -ne 1) {
        throw 'Invalid graphics session or session belongs to another Windows user.'
    }
    if ($record.Kind -eq 'MpoTrial' -and ($record.OriginalKind -ne 'DWord' -or
        ($record.OriginalValue -isnot [int] -and $record.OriginalValue -isnot [long]) -or $record.OriginalValue -ne 5 -or
        $record.Baseline.Mpo -ne 'DisabledOverride')) { throw 'Invalid MPO rollback record.' }
    $record
}
function Get-ToolkitGraphicsSession {
    [CmdletBinding()]
    param()
    $root = Get-GraphicsRoot
    if (Test-Path -LiteralPath $root -PathType Container) {
        foreach ($file in (Get-ChildItem -LiteralPath $root -Filter '*.json' -File | Sort-Object LastWriteTime -Descending)) {
            try {
                $record = Read-GraphicsSession ([guid]$file.BaseName)
                [pscustomobject]@{ Session=$record.Session; Kind=$record.Kind; Label=$record.Label; Utc=$record.Baseline.Utc; DwmAverage=$record.Baseline.DwmAverage }
            } catch { Write-Warning "Skipping invalid graphics session: $($file.BaseName)" }
        }
    }
}
function Save-ToolkitGraphicsSnapshot {
    [CmdletBinding()]
    param([ValidateLength(0,120)][string]$Label = 'App isolation baseline')
    $report = Get-ToolkitGraphicsReport
    Show-ToolkitGraphicsReport $report
    $session = Save-GraphicsSession 'AppSnapshot' $Label $report
    Write-Host "Saved diagnostic snapshot: $session"
    Write-Host 'Close or disable ONE suspected app/overlay yourself, wait for the desktop to settle, then compare this session. Never terminate DWM.'
}
function Compare-GraphicsApps($Before,$After) {
    # Match by process name and engine type, not PID or boot-specific adapter LUID.
    # Only use fully sampled rows; absence from the top rows never means zero.
    $maps = @()
    foreach ($report in @($Before,$After)) {
        $map = @{}
        foreach ($row in ($report.TopEngines | Where-Object { $_.Samples -eq $report.SampleCount -and $_.Process -notin 'Unknown/exited','PID changed' })) {
            $key = "$($row.Process)|$($row.Type)"
            if (-not $map.ContainsKey($key) -or $map[$key].Average -lt $row.Average) { $map[$key] = $row }
        }
        $maps += $map
    }
    $keys = @(@($maps[0].Keys) + @($maps[1].Keys) | Sort-Object -Unique)
    foreach ($key in $keys) {
        $a = $maps[0][$key]; $b = $maps[1][$key]
        $parts = $key -split '\|',2
        [pscustomobject]@{
            Process=$parts[0]; EngineType=$parts[1]
            Before=$(if ($a) { $a.Average } else { 'Not listed' })
            After=$(if ($b) { $b.Average } else { 'Not listed' })
            ChangePP=$(if ($a -and $b -and $Before.Source -eq $After.Source) { [math]::Round($b.Average-$a.Average,2) } else { 'N/A' })
        }
    }
}
function Compare-ToolkitGraphicsSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$Session)
    $record = Read-GraphicsSession $Session
    if ($record.Kind -eq 'MpoTrial') {
        if ((Get-GraphicsBoot) -eq $record.Baseline.BootUtc) { throw 'Restart Windows before measuring the MPO trial.' }
        if ((Get-MpoState) -ne 'Default') { throw 'The MPO override is not at its trial state. No valid MPO comparison.' }
    }
    $current = Get-ToolkitGraphicsReport
    Write-Host "BEFORE: $($record.Label)"
    Show-ToolkitGraphicsReport $record.Baseline
    Write-Host 'AFTER: current workload'
    Show-ToolkitGraphicsReport $current
    Write-Host 'App comparison (busiest listed engine per process name and engine type; missing is not zero):'
    Compare-GraphicsApps $record.Baseline $current | Format-Table -AutoSize | Out-Host
    if ($record.Baseline.DwmValid -and $current.DwmValid -and $record.Baseline.Source -eq $current.Source) {
        $delta = [math]::Round(($current.DwmAverage - $record.Baseline.DwmAverage),2)
        Write-Host "DWM change: $delta percentage points (busiest measured 3D engine)."
    } else { Write-Warning 'No comparable complete DWM measure from the same counter provider.' }
    if ($record.Kind -eq 'AppSnapshot' -and $record.Baseline.BootUtc -ne $current.BootUtc) {
        Write-Warning 'Windows restarted between app snapshots; adapter IDs, background services and clock state may differ.'
    }
    if ($record.Baseline.Hags -ne $current.Hags -or ($record.Kind -eq 'AppSnapshot' -and $record.Baseline.Mpo -ne $current.Mpo)) {
        Write-Warning 'Graphics registry configuration changed between samples.'
    }
    Write-Host 'Keep the same apps, monitor settings, game/scene and power state except for the single tested variable. A lower percentage alone does not prove a fix; check latency, flicker and VR performance too.'
    $afterId = Save-GraphicsSession 'AppSnapshot' "After comparison with $Session" $current
    Write-Host "Saved after-test snapshot: $afterId"
}
function Set-ToolkitMpoDefault {
    [CmdletBinding()]
    param([switch]$Execute)
    $state = Get-MpoState
    Write-Host "MPO registry state: $state"
    if ($state -in 'Default','KeyMissing') { Write-Host 'No known disable override to remove. No change needed.'; return }
    if ($state -ne 'DisabledOverride') { throw 'Unexpected OverlayTestMode value or type. Refusing to change it.' }
    Write-Host 'Proposed: remove only HKLM\SOFTWARE\Microsoft\Windows\Dwm\OverlayTestMode (DWORD 5) to restore Windows default behavior.'
    Write-Host 'This is an optional troubleshooting trial, not a universal optimization. It can reintroduce flickering/stuttering on affected systems. Restart required; HAGS and GPU profiles remain untouched.'
    if (-not $Execute) { Write-Host 'Preview only. No change made.'; return }
    Assert-GraphicsAdmin
    $baseline = Get-ToolkitGraphicsReport
    if (-not $baseline.DwmValid -or $baseline.Mpo -ne 'DisabledOverride') { throw 'No valid baseline or override changed. No registry change made.' }
    Show-ToolkitGraphicsReport $baseline
    $session = Save-GraphicsSession 'MpoTrial' 'Before restoring MPO default' $baseline
    Write-Host "Backup saved before change: $session"
    Write-Host "Backup directory: $(Get-GraphicsRoot)"
    $key = Open-GraphicsKey $script:DwmKey $true
    if ($null -eq $key) { throw 'DWM registry key is unavailable. No change made.' }
    try {
        if ($key.GetValueNames() -notcontains 'OverlayTestMode' -or
            $key.GetValueKind('OverlayTestMode') -ne [Microsoft.Win32.RegistryValueKind]::DWord -or
            $key.GetValue('OverlayTestMode') -ne 5) { throw 'The override changed during the trial. Aborted.' }
        $key.DeleteValue('OverlayTestMode',$true)
    } finally { $key.Dispose() }
    if ((Get-MpoState) -ne 'Default') { throw "Registry verification failed. Backup retained: $session" }
    Write-Host 'Override removal verified. Restart manually, restore the same workload, then compare this session. Rollback is available if problems return.'
}
function Restore-ToolkitMpoOverride {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$Session,[switch]$Execute)
    $record = Read-GraphicsSession $Session
    if ($record.Kind -ne 'MpoTrial') { throw 'This is an app snapshot, not an MPO rollback session.' }
    $state = Get-MpoState
    if ($state -eq 'DisabledOverride') { Write-Host 'Original DWORD already present. No change.'; return }
    if ($state -ne 'Default') { throw 'The registry state differs from the recorded trial. Refusing to overwrite it.' }
    Write-Host "Proposed rollback of $Session : restore only OverlayTestMode DWORD 5. Restart required."
    if (-not $Execute) { Write-Host 'Preview only. No change made.'; return }
    Assert-GraphicsAdmin
    $key = Open-GraphicsKey $script:DwmKey $true
    if ($null -eq $key) { throw 'DWM registry key is unavailable. No change made.' }
    try {
        if ($key.GetValueNames() -contains 'OverlayTestMode') { throw 'The override changed since preview. Aborted.' }
        $key.SetValue('OverlayTestMode',5,[Microsoft.Win32.RegistryValueKind]::DWord)
    } finally { $key.Dispose() }
    if ((Get-MpoState) -ne 'DisabledOverride') { throw 'Rollback verification failed. Backup retained.' }
    Write-Host 'Original override verified. Restart Windows manually. Backup retained.'
}
Export-ModuleMember -Function Get-ToolkitGraphicsReport,Show-ToolkitGraphicsReport,Save-ToolkitGraphicsSnapshot,Compare-ToolkitGraphicsSnapshot,Get-ToolkitGraphicsSession,Set-ToolkitMpoDefault,Restore-ToolkitMpoOverride
