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
    function Get-CopyDuration($pipeline) {
        if (!(Test-SHIRMeasurement $pipeline.P95CopySeconds)) { return }
        if ($null -ne $pipeline.Copies) {
            $durations = @(foreach ($copy in $pipeline.Copies) {
                    if ($copy.Status -ne 'Succeeded' -or $null -eq $copy.Seconds) { continue }
                    if (![SHIRMeasurement]::IsValid($copy.Seconds, $false)) { return }
                    $copy.Seconds
                })
            if ((Get-SHIRPercentile95 $durations) -ne $pipeline.P95CopySeconds) { return }
        }
        $pipeline.P95CopySeconds
    }
    function Get-DailySummary($day) {
        $rows = @($day.Assessment.Summary)
        $p = Get-SHIRHistoryPipeline $day
        $values = @{}
        if ($day.VMName) { $values.VMMeanCPU = Get-SHIRDailyCPU $day $Report }
        if ($p -and $p.WindowBasis -eq 'LastUpdated' -and $p.Incomplete -eq $false) {
            $values.P95CopySeconds = Get-CopyDuration $p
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
            Schema     = $day.Schema
            EndUtc     = $day.EndUtc
            Hours      = $day.Hours
            Runtime    = $day.Runtime
            Target     = $day.Target
            Assessment = @{Summary = $rows; Missing = $day.Assessment.Missing }
        }
    }
    $prior = @(foreach ($day in $History) {
            if (Test-SHIRComparisonProfile $day.ComparisonProfile $Report.ComparisonProfile) { Get-DailySummary $day }
        })
    Compare-SHIRBaseline (Get-DailySummary $Report) $prior -Days $Days -ChangePercent $ChangePercent
}
