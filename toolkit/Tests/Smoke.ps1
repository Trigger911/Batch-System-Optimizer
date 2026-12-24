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
Import-Module (Join-Path $root 'Modules\SystemHealth.psm1') -Force
$health = Get-ToolkitHealth
Assert ($health.Schema -eq 1) 'Health report schema mismatch.'
Assert ($health.InstalledRAMGiB -gt 0) 'RAM detection failed.'
Write-Host 'Smoke tests passed.'
