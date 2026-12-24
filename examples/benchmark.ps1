# Offline smoke benchmark for one day of one-minute samples.
Import-Module "$PSScriptRoot/../SHIRDoctor/SHIRDoctor.psd1" -Force
$start = [datetime]::UtcNow.AddDays(-1)
$metrics = foreach ($key in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
    $points = for ($i=0; $i -lt 1440; $i++) {
        [pscustomobject]@{TimeStamp=$start.AddMinutes($i);Average=1}
    }
    [pscustomobject]@{Name=$key;Points=$points}
}
$nodes = @([pscustomobject]@{Status='Online';Jobs=0;Limit=4})
Measure-Command {
    $assessment = Test-SHIRHealth -Metrics $metrics -Nodes $nodes -ExpectedSamples 1440
    $signals = Get-SHIRBottleneck -Metrics $metrics -Nodes $nodes
    if ($assessment.Health -ne 'Healthy' -or $signals[0].Matched -ne 1440) { throw 'Invalid benchmark result' }
} | Select-Object TotalMilliseconds
