#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Menu','Report','List','Tweak','Repair','Backups','Restore')]
    [string]$Mode = 'Menu',
    [string]$Id,
    [string]$Drive,
    [guid]$Session,
    [switch]$Execute
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or $PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Run this version in Windows PowerShell 5.1 on Windows 10 or Windows 11.'
}
if (-not [Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) {
    throw 'Use native 64-bit Windows PowerShell, not the 32-bit host.'
}
Import-Module (Join-Path $PSScriptRoot 'Modules\SystemHealth.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Modules\Repairs.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Modules\Tweaks.psm1') -Force
$os = Get-CimInstance Win32_OperatingSystem
if ($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 10240) {
    throw 'This toolkit targets Windows 10/11 client editions, not Windows Server or older versions.'
}

function Show-Choices {
    Write-Host 'Available Windows checks and repairs:'
    Get-ToolkitRepair | Select-Object Id, Changes, Description | Format-Table -AutoSize -Wrap | Out-Host
    Write-Host 'Available current-user settings:'
    Get-ToolkitTweak | Select-Object Id, Description | Format-Table -AutoSize -Wrap | Out-Host
}
function Show-Report {
    Get-ToolkitHealth | ConvertTo-Json -Depth 6
}
function Start-Menu {
    do {
        Write-Host ''
        Write-Host 'BATCH SYSTEM OPTIMIZER | Toolkit preview'
        Write-Host '1. System health report (read-only)'
        Write-Host '2. List available checks and settings'
        Write-Host '3. Windows integrity check / repair'
        Write-Host '4. Preview / apply a current-user setting'
        Write-Host '5. List rollback sessions'
        Write-Host '6. Preview / restore a session'
        Write-Host '0. Exit'
        $choice = Read-Host 'Choose'
        try {
            switch ($choice) {
                '1' { Show-Report | Out-Host }
                '2' { Show-Choices }
                '3' {
                    Get-ToolkitRepair | Select-Object Id, Changes, Description | Format-Table -Wrap -AutoSize | Out-Host
                    $repairId = Read-Host 'Repair ID'
                    $selectedDrive = if ($repairId -eq 'disk-check') { Read-Host 'Drive letter (e.g. C:)' } else { '' }
                    Invoke-ToolkitRepair -Id $repairId -Drive $selectedDrive
                    if ((Read-Host 'Type RUN to execute the displayed command') -ceq 'RUN') {
                        Invoke-ToolkitRepair -Id $repairId -Drive $selectedDrive -Execute
                    }
                }
                '4' {
                    Get-ToolkitTweak | Select-Object Id, Description | Format-Table -AutoSize -Wrap | Out-Host
                    $tweakId = Read-Host 'Setting ID'
                    Invoke-ToolkitTweak -Id $tweakId
                    if ((Read-Host 'Type APPLY to back up and set this value') -ceq 'APPLY') {
                        Invoke-ToolkitTweak -Id $tweakId -Execute
                    }
                }
                '5' { Get-ToolkitBackup | Format-Table -AutoSize | Out-Host }
                '6' {
                    Get-ToolkitBackup | Format-Table -AutoSize | Out-Host
                    $rollbackId = [guid](Read-Host 'Session ID')
                    Restore-ToolkitTweak -Session $rollbackId
                    if ((Read-Host 'Type RESTORE to restore the previous value') -ceq 'RESTORE') {
                        Restore-ToolkitTweak -Session $rollbackId -Execute
                    }
                }
                '0' { return }
                default { Write-Host 'Unknown selection.' }
            }
        } catch { Write-Warning $_.Exception.Message }
    } while ($true)
}

try {
    switch ($Mode) {
        'Menu' {
            if ($Execute) { throw '-Execute is not valid for Menu.' }
            Start-Menu
        }
        'Report' { Show-Report }
        'List' { Show-Choices }
        'Tweak' { Invoke-ToolkitTweak -Id $Id -Execute:$Execute }
        'Repair' { Invoke-ToolkitRepair -Id $Id -Drive $Drive -Execute:$Execute }
        'Backups' { Get-ToolkitBackup }
        'Restore' {
            if ($Session -eq [guid]::Empty) { throw 'Specify a valid -Session GUID.' }
            Restore-ToolkitTweak -Session $Session -Execute:$Execute
        }
    }
} catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    exit 1
}
