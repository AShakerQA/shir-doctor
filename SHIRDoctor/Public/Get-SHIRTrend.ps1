function Get-SHIRTrend {
    <#
    .SYNOPSIS
    Compare verified daily measurements at the same UTC cutoff.
    .EXAMPLE
    Get-SHIRTrend $today $previousReports
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$History,
        [ValidateSet(7, 30)][int]$Days = 7,
        [ValidateRange(1, 1000)][int]$ChangePercent = 20
    )
    if ($Report.Hours -ne 24) { throw 'Daily reports required.' }
    function Get-DailySummary($day) {
        $rows = @($day.Assessment.Summary)
        $p = Get-SHIRHistoryPipeline $day
        $values = @{}
        if ($day.VMName) { $values.VMMeanCPU = Get-SHIRDailyCPU $day $Report }
        if ($p -and $p.WindowBasis -eq 'LastUpdated' -and $p.Incomplete -eq $false) {
            if (Test-SHIRCopyPercentile $p Seconds $p.P95CopySeconds) { $values.P95CopySeconds = $p.P95CopySeconds }
            $values.FactoryFailures = $p.FactoryFailures
            $values.WeightedBytesPerSecond = Get-SHIRDailyRate $p
        }
        foreach ($name in 'VMMeanCPU', 'P95CopySeconds', 'FactoryFailures', 'WeightedBytesPerSecond') {
            $rows += [pscustomobject]@{
                Name       = $name
                Mean       = $values[$name]
                Verified   = ($null -ne $values[$name])
                Definition = 'daily-v1'
            }
        }
        [pscustomobject]@{
            # Preserve ambiguity before projecting a case-sensitive dictionary.
            CollectionErrors = $day.CollectionErrors
            InvalidSignalEnvelope = !(Test-SHIRFieldSpelling $day $script:shirEvidenceFields) -or
                !(Test-SHIRFieldSpelling $day.Assessment $script:shirEvidenceFields)
            Schema     = $day.Schema
            EndUtc     = $day.EndUtc
            Hourly     = $day.Hourly
            Hours      = $day.Hours
            Runtime    = $day.Runtime
            Target     = $day.Target
            Assessment = @{Summary = $rows; Missing = $day.Assessment.Missing }
        }
    }
    $daysByDate = Get-SHIRComparisonIndex $Report $History $Days
    foreach ($age in @($daysByDate.psbase.Keys)) { $daysByDate[$age] = Get-DailySummary $daysByDate[$age] }
    Compare-SHIRDayIndex (Get-DailySummary $Report) $daysByDate $Days $ChangePercent
}
