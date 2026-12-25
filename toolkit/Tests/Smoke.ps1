#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$files = @(Get-ChildItem -LiteralPath $root -Recurse -File |
    Where-Object { $_.Extension -in '.ps1','.psm1' })
foreach ($file in $files) {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "Parser errors in $($file.Name): $errors" }
}
function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
Import-Module (Join-Path $root 'Modules\Repairs.psm1') -Force
$repairs = @(Get-ToolkitRepair)
Assert ($repairs.Count -eq 6) 'Unexpected repair count.'
Assert (@($repairs | Where-Object Changes).Count -eq 2) 'Repair classification failed.'
# Exercise a preview only: no native repair command may be run.
Invoke-ToolkitRepair -Id image-check

# Scope test mutations to an isolated, unique registry key and temporary directory.
$module = Import-Module (Join-Path $root 'Modules\Tweaks.psm1') -Force -PassThru
$tweakIds = @(Get-ToolkitTweak | Select-Object -ExpandProperty Id)
Assert ($tweakIds.Count -eq 2 -and $tweakIds -contains 'show-extensions') 'Catalog missing entries.'
$testId = [guid]::NewGuid().ToString('N')
$testRegistry = "Software\BatchSystemOptimizerTests\$testId"
$testDir = Join-Path ([IO.Path]::GetTempPath()) "BSO-$testId"
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($testRegistry)
$key.Dispose()
try {
    & $module {
        param($RegistryPath, $BackupPath)
        $script:TestRegistry = $RegistryPath
        $script:TestBackup = $BackupPath
        function script:Get-ToolkitTweak {
            [pscustomobject]@{Id='test'; Key=$script:TestRegistry; Name='TestValue'; Desired=1; Description='Isolated test setting'}
        }
        function script:Get-BackupRoot { $script:TestBackup }
        function Check($condition, [string]$message) {
            if (-not $condition) { throw $message }
        }
        $tweak = Find-Tweak 'test'
        Invoke-ToolkitTweak -Id test
        Check (-not (Get-State $tweak).Present) 'Preview changed registry.'
        Check (-not (Test-Path $script:TestBackup)) 'Preview created backup.'
        Invoke-ToolkitTweak -Id test -Execute
        Check ((Get-State $tweak).Value -eq 1) 'Apply failed.'
        $backup = @(Get-ToolkitBackup)
        Check ($backup.Count -eq 1) 'Expected one backup.'
        Restore-ToolkitTweak -Session $backup[0].Session
        Check ((Get-State $tweak).Value -eq 1) 'Restore preview changed registry.'
        Restore-ToolkitTweak -Session $backup[0].Session -Execute
        Check (-not (Get-State $tweak).Present) 'Originally absent value not removed.'
        Set-State $tweak ([pscustomobject]@{Present=$true; Value=7})
        Invoke-ToolkitTweak -Id test -Execute
        $firstSession = $backup[0].Session
        $backup = @(Get-ToolkitBackup | Where-Object Session -ne $firstSession)
        Check ($backup.Count -eq 1) 'Expected second backup.'
        Set-State $tweak ([pscustomobject]@{Present=$true; Value=8})
        $rejected = $false
        try { Restore-ToolkitTweak -Session $backup[0].Session -Execute } catch { $rejected = $true }
        Check $rejected 'Conflict was not rejected.'
        Check ((Get-State $tweak).Value -eq 8) 'Conflict overwrote newer configuration.'
        Set-State $tweak ([pscustomobject]@{Present=$true; Value=1})
        Restore-ToolkitTweak -Session $backup[0].Session -Execute
        Check ((Get-State $tweak).Value -eq 7) 'Original DWORD value not restored.'
    } $testRegistry $testDir
} finally {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($testRegistry, $false)
    if (Test-Path -LiteralPath $testDir) { Remove-Item -LiteralPath $testDir -Recurse -Force }
    Remove-Module Tweaks -ErrorAction SilentlyContinue
}

# Graphics tests use an isolated HKCU key; never read/write real MPO state or launch apps.
$graphicsModule = Import-Module (Join-Path $root 'Modules\Graphics.psm1') -Force -PassThru
$graphicsTestId = [guid]::NewGuid().ToString('N')
$graphicsTestKey = "Software\BatchSystemOptimizerTests\$graphicsTestId"
$graphicsTestDir = Join-Path ([IO.Path]::GetTempPath()) "BSO-GPU-$graphicsTestId"
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($graphicsTestKey)
$key.Dispose()
try {
    & $graphicsModule {
        param($RegistryPath,$BackupPath)
        $script:TestPath = $RegistryPath
        $script:TestBackup = $BackupPath
        $script:TestBoot = '2026-01-01T00:00:00Z'
        $script:AdminAllowed = $false
        function script:Open-GraphicsKey([string]$Path,[bool]$Writable=$false) {
            [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:TestPath,$Writable)
        }
        function script:Get-GraphicsRoot { $script:TestBackup }
        function script:Get-GraphicsBoot { $script:TestBoot }
        function script:Assert-GraphicsAdmin { if (-not $script:AdminAllowed) { throw 'Test admin denied' } }
        function Check($condition,[string]$message) { if (-not $condition) { throw $message } }
        function Set-TestOverride($value,$kind) {
            $k = Open-GraphicsKey $script:DwmKey $true
            try { $k.SetValue('OverlayTestMode',$value,$kind) } finally { $k.Dispose() }
        }
        # Engine percentages are measured separately, including different adapters and engine types.
        $nameMap = @{ 32='dwm'; 44='ExampleOverlay' }
        $rows = @(
            [pscustomobject]@{Instance='pid_32_luid_0x0_0x1_phys_0_eng_0_engtype_3d';Utilization=10}
            [pscustomobject]@{Instance='pid_32_luid_0x0_0x1_phys_0_eng_0_engtype_3d';Utilization=20}
            [pscustomobject]@{Instance='pid_44_luid_0x0_0x2_phys_0_eng_1_engtype_videoencode';Utilization=30}
            [pscustomobject]@{Instance='not_an_engine';Utilization=99}
        )
        $measure = @(Measure-GraphicsEngines $rows $nameMap)
        $dwm = $measure | Where-Object Process -eq 'dwm'
        Check ($measure.Count -eq 2 -and $dwm.Average -eq 15 -and $dwm.Maximum -eq 20 -and $dwm.Samples -eq 2) 'Graphics engine aggregation failed.'
        $overlay = $measure | Where-Object Process -eq 'ExampleOverlay'
        Check ($overlay.Type -eq 'videoencode' -and $overlay.Adapter -eq 'luid_0x0_0x2') 'Engine/adapter parsing failed.'
        $compare = @(Compare-GraphicsApps ([pscustomobject]@{TopEngines=@($dwm);SampleCount=2;Source='test'}) ([pscustomobject]@{TopEngines=@();SampleCount=2;Source='test'}))
        Check ($compare.Count -eq 1 -and $compare[0].After -eq 'Not listed' -and $compare[0].ChangePP -eq 'N/A') 'Missing app incorrectly treated as zero.'
        # Substitute a stable diagnostic fixture so tests do not require physical GPU counters.
        function script:Get-ToolkitGraphicsReport {
            [pscustomobject]@{
                Schema=1; Utc='2026-01-01T00:00:00Z'; BootUtc=$script:TestBoot; Source='test'; SampleCount=15
                DwmValid=$true; DwmAverage=15; DwmPeak=20; Mpo=(Get-MpoState); Hags='Configured off'
                Adapters=@(); NvidiaBefore=@(); NvidiaAfter=@(); TopEngines=@()
            }
        }
        Check ((Get-MpoState) -eq 'Default') 'Default MPO detection failed.'
        Set-ToolkitMpoDefault -Execute
        Check (-not (Test-Path $script:TestBackup)) 'Absent override created a backup.'
        Set-TestOverride '5' ([Microsoft.Win32.RegistryValueKind]::String)
        Check ((Get-MpoState) -eq 'UnknownOverride') 'Unsupported override type was accepted.'
        $rejected = $false
        try { Set-ToolkitMpoDefault -Execute } catch { $rejected = $true }
        Check $rejected 'Unknown override was not rejected.'
        Set-TestOverride 5 ([Microsoft.Win32.RegistryValueKind]::DWord)
        Set-ToolkitMpoDefault
        Check ((Get-MpoState) -eq 'DisabledOverride' -and -not (Test-Path $script:TestBackup)) 'MPO preview changed state.'
        $rejected = $false
        try { Set-ToolkitMpoDefault -Execute } catch { $rejected = $true }
        Check ($rejected -and (Get-MpoState) -eq 'DisabledOverride' -and -not (Test-Path $script:TestBackup)) 'Admin denial did not stop MPO apply.'
        # An app snapshot can be saved without elevation and cannot restore registry settings.
        Save-ToolkitGraphicsSnapshot -Label 'Example overlay'
        $app = @(Get-ToolkitGraphicsSession | Where-Object Kind -eq 'AppSnapshot')
        Check ($app.Count -eq 1) 'App snapshot not saved.'
        $rejected = $false
        try { Restore-ToolkitMpoOverride -Session $app[0].Session -Execute } catch { $rejected = $true }
        Check $rejected 'App snapshot accepted for MPO rollback.'
        $script:AdminAllowed = $true
        Set-ToolkitMpoDefault -Execute
        Check ((Get-MpoState) -eq 'Default') 'MPO override was not removed.'
        $trial = @(Get-ToolkitGraphicsSession | Where-Object Kind -eq 'MpoTrial')
        Check ($trial.Count -eq 1) 'MPO backup not saved.'
        $backup = Read-GraphicsSession ([guid]$trial[0].Session)
        Check ($backup.OriginalKind -eq 'DWord' -and $backup.OriginalValue -eq 5) 'MPO backup did not retain exact original state.'
        $rejected = $false
        try { Compare-ToolkitGraphicsSnapshot -Session $trial[0].Session } catch { $rejected = $true }
        Check $rejected 'Same-boot MPO comparison was not rejected.'
        $script:TestBoot = '2026-01-02T00:00:00Z'
        Compare-ToolkitGraphicsSnapshot -Session $trial[0].Session
        Restore-ToolkitMpoOverride -Session $trial[0].Session
        Check ((Get-MpoState) -eq 'Default') 'Rollback preview modified state.'
        Set-TestOverride 7 ([Microsoft.Win32.RegistryValueKind]::DWord)
        $rejected = $false
        try { Restore-ToolkitMpoOverride -Session $trial[0].Session -Execute } catch { $rejected = $true }
        Check ($rejected -and (Read-GraphicsValue $script:DwmKey 'OverlayTestMode').Value -eq 7) 'MPO rollback overwrote a conflicting value.'
        $key = Open-GraphicsKey $script:DwmKey $true
        try { $key.DeleteValue('OverlayTestMode') } finally { $key.Dispose() }
        Restore-ToolkitMpoOverride -Session $trial[0].Session -Execute
        Check ((Get-MpoState) -eq 'DisabledOverride') 'MPO rollback did not restore DWORD 5.'
        # A backup failure must abort before the override can be removed.
        function script:Save-GraphicsSession { throw 'Simulated backup failure' }
        $rejected = $false
        try { Set-ToolkitMpoDefault -Execute } catch { $rejected = $true }
        Check ($rejected -and (Get-MpoState) -eq 'DisabledOverride') 'MPO changed despite backup failure.'
    } $graphicsTestKey $graphicsTestDir
} finally {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($graphicsTestKey,$false)
    if (Test-Path -LiteralPath $graphicsTestDir) { Remove-Item -LiteralPath $graphicsTestDir -Recurse -Force }
    Remove-Module Graphics -ErrorAction SilentlyContinue
}

Import-Module (Join-Path $root 'Modules\SystemHealth.psm1') -Force
$health = Get-ToolkitHealth
Assert ($health.Schema -eq 1) 'Health report schema mismatch.'
Assert ($health.InstalledRAMGiB -gt 0) 'RAM detection failed.'
Write-Host 'Smoke tests passed.'
