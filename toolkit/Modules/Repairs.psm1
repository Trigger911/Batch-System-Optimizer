function Get-ToolkitRepair {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Id='image-check'; Tool='dism.exe'; Arguments=@('/Online','/Cleanup-Image','/CheckHealth'); Changes=$false; Description='Check for previously detected component-store corruption.' }
        [pscustomobject]@{ Id='image-scan'; Tool='dism.exe'; Arguments=@('/Online','/Cleanup-Image','/ScanHealth'); Changes=$false; Description='Scan the Windows component store for corruption.' }
        [pscustomobject]@{ Id='files-check'; Tool='sfc.exe'; Arguments=@('/verifyonly'); Changes=$false; Description='Verify protected Windows system files without repairing them.' }
        [pscustomobject]@{ Id='image-repair'; Tool='dism.exe'; Arguments=@('/Online','/Cleanup-Image','/RestoreHealth','/NoRestart'); Changes=$true; Description='Attempt to repair the component store; may use Windows Update.' }
        [pscustomobject]@{ Id='files-repair'; Tool='sfc.exe'; Arguments=@('/scannow'); Changes=$true; Description='Attempt to repair protected Windows system files.' }
        [pscustomobject]@{ Id='disk-check'; Tool='chkdsk.exe'; Arguments=@(); Changes=$false; Description='Read-only file-system status check on one explicitly selected fixed drive.' }
    )
}
function Invoke-ToolkitRepair {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id, [string]$Drive, [switch]$Execute)
    $repair = Get-ToolkitRepair | Where-Object Id -eq $Id
    if (-not $repair) { throw "Unknown repair: $Id" }
    $arguments = @($repair.Arguments)
    if ($Id -eq 'disk-check') {
        if ($Drive -notmatch '^[A-Za-z]:$') { throw 'Select a drive letter such as C:.' }
        $volume = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$Drive' AND DriveType=3" -ErrorAction Stop
        if (-not $volume -or -not $volume.FileSystem) { throw 'Selected drive is not an accessible fixed volume.' }
        $arguments = @($Drive)
    } elseif ($Drive) { throw 'Drive is only valid for disk-check.' }

    Write-Host "$($repair.Description)"
    Write-Host "Command: $($repair.Tool) $($arguments -join ' ')"
    if ($repair.Changes) {
        Write-Warning 'Windows component repairs cannot be undone by this toolkit. Back up important data first. No automatic reboot is requested.'
    }
    if (-not $Execute) {
        Write-Host 'Preview only. No command executed.'
        return
    }
    $current = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $current.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Open Windows PowerShell as administrator to execute a repair or scan.'
    }
    # Avoid accidentally selecting a same-named executable from PATH.
    $systemDirectory = Join-Path $env:SystemRoot 'System32'
    $exe = Join-Path $systemDirectory $repair.Tool
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Windows repair executable not found.' }
    & $exe @arguments
    $code = $LASTEXITCODE
    Write-Host "Native exit code: $code. Read the output above and Windows repair logs for the actual result."
    if ($code -ne 0) {
        if ($code -eq 3010 -and $repair.Tool -eq 'dism.exe') { Write-Warning 'Windows reports that a restart is required.'; return }
        throw "Native tool returned exit code $code. Review the diagnostic output."
    }
}
Export-ModuleMember -Function Get-ToolkitRepair, Invoke-ToolkitRepair
