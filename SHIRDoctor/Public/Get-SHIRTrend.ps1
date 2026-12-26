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
    function Get-DailySummary($day) {
        $rows = @($day.Assessment.Summary)
        $vm = $day.VM
        $p = $day.Pipeline
        $values = @{}
        if ($day.VMName -and $day.VMName -eq $Report.VMName -and $day.VMResourceGroup -eq $Report.VMResourceGroup -and
            $vm.CPUSamples -ge (Get-SHIRMinimumSampleCount 24) -and $vm.CPUSamples -le 1440 -and $vm.CollectionErrors.Metric -notcontains 'Percentage CPU') {
            $values.VMMeanCPU = $vm.AverageCPU
        }
        if ($p -and $p.WindowBasis -eq 'LastUpdated' -and $p.Incomplete -eq $false) {
            $values.P95CopySeconds = $p.P95CopySeconds
            $values.FactoryFailures = $p.FactoryFailures
            $values.WeightedBytesPerSecond = $p.WeightedBytesPerSecond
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
            EndUtc     = $day.EndUtc
            Hours      = $day.Hours
            Runtime    = $day.Runtime
            Target     = $day.Target
            Assessment = @{Summary = $rows; Missing = $day.Assessment.Missing }
        }
    }
    $cutoff = ([datetimeoffset]$Report.EndUtc).UtcDateTime.TimeOfDay
    $prior = @(foreach ($day in $History) {
            if (([datetimeoffset]$day.EndUtc).UtcDateTime.TimeOfDay -eq $cutoff) { Get-DailySummary $day }
        })
    Compare-SHIRBaseline (Get-DailySummary $Report) $prior -Days $Days -ChangePercent $ChangePercent
}
