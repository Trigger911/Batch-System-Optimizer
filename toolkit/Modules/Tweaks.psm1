# Initial scope: current-user, existing registry keys, DWORD values only.
function Get-ToolkitTweak {
    [CmdletBinding()]
    param()
    @(
        [pscustomobject]@{ Id='show-extensions'; Key='Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name='HideFileExt'; Desired=0; Description='Show known file extensions in Explorer.' }
        [pscustomobject]@{ Id='show-hidden'; Key='Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name='Hidden'; Desired=1; Description='Show ordinary hidden items in Explorer (not protected operating system files).' }
    )
}
function Find-Tweak([string]$Id) {
    $tweak = Get-ToolkitTweak | Where-Object Id -eq $Id
    if (-not $tweak) { throw "Unknown tweak: $Id" }
    $tweak
}
function Get-State($Tweak) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Tweak.Key, $false)
    if ($null -eq $key) { throw 'Required registry key is unavailable. No change made.' }
    try {
        if ($key.GetValueNames() -notcontains $Tweak.Name) {
            return [pscustomobject]@{ Present=$false; Value=$null }
        }
        if ($key.GetValueKind($Tweak.Name) -ne [Microsoft.Win32.RegistryValueKind]::DWord) {
            throw 'Unexpected registry value type. No change made.'
        }
        [pscustomobject]@{ Present=$true; Value=[int]$key.GetValue($Tweak.Name) }
    } finally { $key.Dispose() }
}
function Test-SameState($A, $B) {
    ($A.Present -eq $B.Present) -and ((-not $A.Present) -or ($A.Value -eq $B.Value))
}
function Set-State($Tweak, $State) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Tweak.Key, $true)
    if ($null -eq $key) { throw 'Required registry key is unavailable.' }
    try {
        if ($State.Present) {
            $key.SetValue($Tweak.Name, [int]$State.Value, [Microsoft.Win32.RegistryValueKind]::DWord)
        } else {
            $key.DeleteValue($Tweak.Name, $false)
        }
    } finally { $key.Dispose() }
    if (-not (Test-SameState (Get-State $Tweak) $State)) { throw 'Registry verification failed.' }
}
function Get-BackupRoot {
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BatchSystemOptimizer\Backups'
}
function Get-CurrentSid {
    [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}
function Get-ToolkitBackup {
    [CmdletBinding()]
    param()
    $root = Get-BackupRoot
    if (Test-Path -LiteralPath $root -PathType Container) {
        Get-ChildItem -LiteralPath $root -Filter '*.json' -File |
            Sort-Object LastWriteTime -Descending |
            Select-Object @{Name='Session';Expression={$_.BaseName}}, LastWriteTime
    }
}
function Invoke-ToolkitTweak {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id, [switch]$Execute)
    $tweak = Find-Tweak $Id
    $original = Get-State $tweak
    $desired = [pscustomobject]@{ Present=$true; Value=$tweak.Desired }
    Write-Host $tweak.Description
    Write-Host "HKCU\$($tweak.Key) : $($tweak.Name)"
    Write-Host ("Current: {0}; proposed DWORD: {1}" -f $(if ($original.Present) {$original.Value} else {'Not set'}), $desired.Value)
    if (Test-SameState $original $desired) { Write-Host 'Already configured. No change needed.'; return }
    if (-not $Execute) { Write-Host 'Preview only. No change made.'; return }

    $root = Get-BackupRoot
    $null = New-Item -ItemType Directory -Path $root -Force -ErrorAction Stop
    $session = [guid]::NewGuid().ToString('D')
    $path = Join-Path $root "$session.json"
    $record = [ordered]@{
        Schema=1; Session=$session; UserSid=(Get-CurrentSid); Tweak=$tweak.Id
        Original=$original; Applied=$desired; Utc=[DateTime]::UtcNow.ToString('o')
    }
    # Write a new backup atomically, before changing the registry.
    $temp = "$path.tmp"
    try {
        $record | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $temp -Encoding UTF8 -ErrorAction Stop
        [IO.File]::Move($temp, $path)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
    if (-not (Test-SameState (Get-State $tweak) $original)) {
        throw "Setting changed after preview. Aborted. Backup: $session"
    }
    try { Set-State $tweak $desired } catch {
        throw "Change failed or could not be verified. Backup preserved: $session. Error: $_"
    }
    Write-Host "Verified. Rollback session: $session"
    Write-Host 'Explorer may need a new window or sign-out to reflect the change.'
}
function Restore-ToolkitTweak {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$Session, [switch]$Execute)
    $id = $Session.ToString('D')
    $path = Join-Path (Get-BackupRoot) "$id.json"
    $record = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($record.Schema -ne 1 -or $record.Session -ne $id -or $record.UserSid -ne (Get-CurrentSid)) {
        throw 'Invalid backup or backup belongs to another Windows user.'
    }
    $tweak = Find-Tweak $record.Tweak
    # Never trust a backup to supply arbitrary key paths or unsupported value kinds.
    if ($record.Original.Present -isnot [bool] -or
        ($record.Original.Present -and ($record.Original.Value -isnot [int] -and $record.Original.Value -isnot [long])) -or
        ($record.Original.Present -and ($record.Original.Value -lt [int]::MinValue -or $record.Original.Value -gt [int]::MaxValue)) -or
        (-not $record.Original.Present -and $null -ne $record.Original.Value) -or
        $record.Applied.Present -ne $true -or $record.Applied.Value -ne $tweak.Desired) {
        throw 'Invalid backup data.'
    }
    $current = Get-State $tweak
    Write-Host "Restore $($tweak.Id) from $id"
    if (Test-SameState $current $record.Original) { Write-Host 'Original value is already present. No change.'; return }
    if (-not (Test-SameState $current $record.Applied)) {
        throw 'Value has changed since the recorded tweak. Refusing to overwrite a newer configuration.'
    }
    if (-not $Execute) { Write-Host 'Preview only. No change made.'; return }
    Set-State $tweak $record.Original
    Write-Host 'Original registry state verified. Backup retained.'
}
Export-ModuleMember -Function Get-ToolkitTweak, Get-ToolkitBackup, Invoke-ToolkitTweak, Restore-ToolkitTweak
