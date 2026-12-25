# Windows PowerShell 5.1, Windows 10/11; no user names, serials or IP addresses.
function Get-ToolkitHealth {
    [CmdletBinding()]
    param()
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    $computer = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    $cpu = @(Get-CimInstance Win32_Processor -ErrorAction Stop)
    $warnings = @()
    $gpu = @()
    $volumes = @()
    try {
        $gpu = @(Get-CimInstance Win32_VideoController -ErrorAction Stop |
            Select-Object Name, DriverVersion)
    } catch { $warnings += 'Graphics information unavailable.' }
    try {
        $volumes = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop |
            ForEach-Object {
                [pscustomobject]@{
                    Drive = $_.DeviceID
                    FileSystem = $_.FileSystem
                    SizeGiB = [math]::Round($_.Size / 1GB, 1)
                    FreeGiB = [math]::Round($_.FreeSpace / 1GB, 1)
                }
            })
    } catch { $warnings += 'Fixed volume information unavailable.' }
    $vbs = 'Unknown'
    try {
        $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        $vbs = switch ($dg.VirtualizationBasedSecurityStatus) {
            0 { 'Not enabled' }
            1 { 'Enabled, not running' }
            2 { 'Running' }
            default { 'Unknown' }
        }
    } catch { $warnings += 'Virtualization-based security status unavailable.' }
    $battery = 'Unknown'
    try {
        $battery = if (@(Get-CimInstance Win32_Battery -ErrorAction Stop).Count -gt 0) {
            'Detected'
        } else { 'Not detected' }
    } catch { $warnings += 'Battery information unavailable.' }
    $powerScheme = 'Unknown'
    try {
        $active = @(Get-CimInstance -Namespace root\cimv2\power -ClassName Win32_PowerPlan -Filter 'IsActive=True' -ErrorAction Stop)
        if ($active.Count -gt 0) { $powerScheme = $active[0].ElementName }
    } catch { $warnings += 'Power plan information unavailable.' }
    [pscustomobject]@{
        Schema = 1
        Windows = $os.Caption
        Build = $os.BuildNumber
        Architecture = $os.OSArchitecture
        Processor = @($cpu | Select-Object Name, NumberOfCores, NumberOfLogicalProcessors)
        InstalledRAMGiB = [math]::Round($computer.TotalPhysicalMemory / 1GB, 1)
        Graphics = $gpu
        FixedVolumes = $volumes
        Battery = $battery
        HypervisorPresent = $computer.HypervisorPresent
        VBS = $vbs
        PowerPlan = $powerScheme
        Warnings = $warnings
    }
}
Export-ModuleMember -Function Get-ToolkitHealth
