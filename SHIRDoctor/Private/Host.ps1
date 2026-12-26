function Read-LocalSignal {
    param([string]$Name, [scriptblock]$Query)
    try {
        $value = & $Query
        [pscustomobject]@{
            Name  = $Name
            State = $(if ($null -eq $value) { 'NoData' } else { 'Observed' })
            Value = $value
        }
    }
    catch {
        [pscustomobject]@{Name = $Name; State = 'Unavailable'; Value = $null }
    }
}

function Get-SHIRLocalSnapshot {
    param([int]$Hours)
    $ErrorActionPreference = 'Stop'
    $service = Read-LocalSignal Service {
        Get-CimInstance Win32_Service -Filter "Name='DIAHostService'" | Select-Object State, StartMode, StartName, PathName
    }
    $account = $service.Value.StartName
    $since = [datetime]::UtcNow.AddHours(-$Hours)
    $signals = @(
        Read-LocalSignal Service { $service.Value | Select-Object State, StartMode, StartName }
        Read-LocalSignal Version {
            if ($service.Value.PathName -match '^\s*"?([^"]+?\.exe)(?:"|\s|$)') {
                $file = $Matches[1]
                if ($file -match '^[a-z]:\\') { (Get-Item -LiteralPath $file).VersionInfo.FileVersion }
            }
        }
        Read-LocalSignal MonitorGroupDirectMember {
            if ($account) {
                $members = @(Get-LocalGroupMember -SID 'S-1-5-32-558')
                $account -in $members.Name
            }
        }
        Read-LocalSignal CallerMemoryMB { (Get-Counter '\Memory\Available MBytes').CounterSamples.CookedValue }
        Read-LocalSignal CallerCPUPercent { (Get-Counter '\Processor(_Total)\% Processor Time').CounterSamples.CookedValue }
        Read-LocalSignal CallerFreeMB {
            (Get-Counter '\LogicalDisk(*)\Free Megabytes').CounterSamples | Select-Object InstanceName, CookedValue
        }
        Read-LocalSignal FixedDisks {
            Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID, FreeSpace, Size
        }
        Read-LocalSignal UptimeSeconds {
            $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
            if ($boot) { [math]::Floor(([datetime]::Now - $boot).TotalSeconds) }
        }
        Read-LocalSignal MonitorAgent { (Get-CimInstance Win32_Service -Filter "Name='AzureMonitorAgent'").State }
        Read-LocalSignal RuntimeErrors {
            try {
                Get-WinEvent -FilterHashtable @{LogName = 'Integration Runtime'; Level = 2; StartTime = $since } -MaxEvents 100 |
                    Group-Object Id | Select-Object Name, Count
            }
            catch {
                if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
                [pscustomobject]@{Name = 'None'; Count = 0 }
            }
        }
    )
    # Keep query failure distinct from a successful query with no matching service.
    $signals[0].State = $service.State
    [pscustomobject]@{
        CollectedUtc         = [datetime]::UtcNow
        EventStartUtc        = $since
        EventLimit           = 100
        Caller               = [Environment]::UserName
        ServiceAccount       = $account
        ServiceCounterAccess = 'Unverified'
        Signals              = $signals
    }
}
