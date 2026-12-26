function Get-SHIRServiceLevel {
    <#
    .SYNOPSIS
    Check expected pipeline outcomes using factory observations updated in a UTC day.
    .EXAMPLE
    Get-SHIRServiceLevel $report.Pipeline @(@{name='Send';expectedRuns=1})
    #>
    param([AllowNull()]$Pipeline,[Parameter(Mandatory)][array]$Schedule)
    Assert-SHIRSchedule $Schedule
    foreach ($item in $Schedule) {
        $runs=@($Pipeline.ObservedRuns | Where-Object Pipeline -EQ $item.name)
        $unknown=!$Pipeline -or $Pipeline.Incomplete -or $null -eq $Pipeline.ObservedRuns
        $late=$slow=$failed=$short=$false
        foreach ($run in $runs) {
            if ($run.Status -in 'Failed','Cancelled') { $failed=$true;continue }
            if ($run.Status -ne 'Succeeded' -or !$run.Start -or !$run.End) { $unknown=$true;continue }
            $finish=([datetimeoffset]$run.End).UtcDateTime
            $elapsed=($finish-([datetimeoffset]$run.Start).UtcDateTime).TotalMinutes
            if ($elapsed -lt 0) { $unknown=$true }
            if ($item.deadlineUtc -and $finish -gt ([datetimeoffset]$Pipeline.WindowStart).UtcDateTime.Add([timespan]::ParseExact($item.deadlineUtc,'hh\:mm',$null))) { $late=$true }
            if ($item.maximumDurationMinutes -and $elapsed -gt $item.maximumDurationMinutes) { $slow=$true }
            if ($item.minimumFilesWritten) {
                $writes=@($Pipeline.Copies | Where-Object { $_.RunId -eq $run.RunId -and $_.Status -eq 'Succeeded' -and $_.Role -eq 'Delivery' })
                if (!$writes -or @($writes | Where-Object { $null -eq $_.FilesWritten }).Count) { $unknown=$true }
                elseif (($writes | Measure-Object FilesWritten -Sum).Sum -lt $item.minimumFilesWritten) { $short=$true }
            }
        }
        $state=if ($unknown) {'Unknown'} elseif ($failed) {'Failed'} elseif ($runs.Count -lt $item.expectedRuns) {'Missing'}
            elseif ($late) {'Late'} elseif ($slow) {'TooSlow'} elseif ($short) {'TooFewFiles'} else {'Met'}
        [pscustomobject]@{Pipeline=$item.name;Expected=$item.expectedRuns;Observed=$runs.Count;State=$state}
    }
}
