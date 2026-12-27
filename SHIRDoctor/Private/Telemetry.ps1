function ConvertTo-SHIRUtcDate($Value) {
    $culture = [cultureinfo]::InvariantCulture
    if ($Value -is [datetimeoffset]) { $utc = $Value.UtcDateTime }
    elseif ($Value -is [datetime]) {
        # Azure can return a UTC field with no Kind. Never infer the runner's zone for it.
        $utc = if ($Value.Kind -eq 'Local') { $Value.ToUniversalTime() } else { $Value }
    }
    elseif ($Value -is [string]) {
        $parsed = [datetimeoffset]::MinValue
        $style = [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
        [string[]]$formats = 'yyyy-MM-ddTHH:mm:ss.FFFFFFFK', 'yyyy-MM-ddTHH:mmK',
            'yyyy-MM-dd HH:mm:ss.FFFFFFFK', 'yyyy-MM-dd HH:mmK'
        if (![datetimeoffset]::TryParseExact($Value, $formats, $culture, $style, [ref]$parsed)) { return }
        $utc = $parsed.UtcDateTime
    }
    else { return }
    [datetime]::SpecifyKind($utc, [DateTimeKind]::Utc)
}

function ConvertTo-SHIRUtcBoundary($Value) {
    # Do this before any DateTimeOffset binding can infer the runner's zone.
    # Only caller-supplied boundaries may omit the clock (midnight UTC).
    if ($Value -is [string] -and $Value -cmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z') { $Value += 'T00:00Z' }
    $utc = ConvertTo-SHIRUtcDate $Value
    if ($null -eq $utc) { throw 'Invalid UTC boundary.' }
    $utc
}

function Get-SHIRMinimumSampleCount {
    param([int]$Hours)
    # Require 95% of distinct one-minute observations in the requested window.
    [int][math]::Ceiling($Hours * 60 * 0.95)
}

function Get-SHIRMinute {
    param($Time)
    $utc = ConvertTo-SHIRUtcDate $Time
    if ($null -eq $utc) { throw 'Invalid UTC minute.' }
    $utc.AddTicks(-($utc.Ticks % [timespan]::TicksPerMinute))
}

function Get-SHIRRuntimeSeries($Metrics, $Name, $Start, $End, [switch]$AllowSnapshot) {
    # Reject the entire signal if any provider block has an ambiguous identity.
    # Combining a successful retry with an identity error must be order independent.
    $blocks = @($Metrics | Where-Object Name -EQ $Name)
    $rejected = $blocks.ErrorCode -contains 'InvalidMetricIdentity'
    foreach ($block in $blocks) {
        if (!(Test-SHIRFieldSpelling $block $script:shirEvidenceFields)) { $rejected = $true }
    }
    $points = @(if (!$rejected) { foreach ($block in $blocks) { $block.Points } })
    $series = Get-SHIRValidatedSeries $Name $points $Start $End -Snapshot:($AllowSnapshot -and !$End -and $points.Count -eq 1)
    $series | Add-Member -NotePropertyName IdentityError -NotePropertyValue $rejected
    $series
}

function Get-SHIRValidatedSeries {
    # An identical retry is harmless. Conflicting observations invalidate the bucket.
    param($Name, $Points, $Start, $End, [string]$Field = 'Average', [switch]$Snapshot)
    $minutes = @{}
    $conflicts = @{}
    $invalid = 0
    $badMemory = $false
    foreach ($point in $Points) {
        $value = $point.$Field
        if ($null -eq $value) { continue }
        if ($null -eq $point.TimeStamp -and $Snapshot) { $time = [datetime]::UnixEpoch }
        else {
            if (!$point.TimeStamp) { $invalid++; continue }
            # Keep the common typed cases allocation-light. A zone-less Azure
            # reading already uses UTC clock ticks, even on a non-UTC runner.
            $stamp = $point.TimeStamp
            if ($stamp -is [datetime] -and $stamp.Kind -ne 'Local') { $ticks = $stamp.Ticks }
            elseif ($stamp -is [datetimeoffset]) { $ticks = $stamp.UtcTicks }
            else {
                $utc = ConvertTo-SHIRUtcDate $stamp
                if ($null -eq $utc) { $invalid++; continue }
                $ticks = $utc.Ticks
            }
            $time = [datetime]::new($ticks - $ticks % [timespan]::TicksPerMinute, [DateTimeKind]::Utc)
        }
        if (($Start -and $time -lt $Start) -or ($End -and $time -ge $End)) { continue }
        if ($Name -eq 'AvailableMemory' -and [SHIRMeasurement]::IsNumeric($value) -and $value -le 0) {
            $badMemory = $true
            $invalid++
            continue
        }
        if (![SHIRMeasurement]::IsValid($value, $false) -or
            ($Name -in 'CpuPercentage', 'Percentage CPU' -and $value -gt 100)) { $invalid++; continue }
        $number = [double]$value
        if ($conflicts.ContainsKey($time)) { continue }
        if ($minutes.ContainsKey($time) -and $minutes[$time] -ne $number) {
            $conflicts[$time] = $true
            $minutes.Remove($time)
            $invalid++
        }
        else { $minutes[$time] = $number }
    }
    [pscustomobject]@{Minutes = $minutes; Invalid = $invalid; Conflicts = $conflicts.Count; NonPositiveMemory = $badMemory }
}

function Get-SHIRPercentile95 {
    param($Values)
    $sorted = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($sorted.Count) { $sorted[[math]::Ceiling(0.95 * $sorted.Count) - 1] }
}

function Get-SHIRMedian {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    $mid = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$mid] }
    ($sorted[$mid - 1] + $sorted[$mid]) / 2
}

function Get-SHIRCopySignal($PeakCPU, $MinimumMB, $CPUWarning, $MemoryFloorMB = 1024) {
    if ($PeakCPU -ge $CPUWarning) {
        if ($MinimumMB -lt $MemoryFloorMB) { return 'CPUAndMemory' }
        return 'HighCPU'
    }
    if ($MinimumMB -lt $MemoryFloorMB) { return 'LowMemory' }
    'NoThresholdCrossed'
}
