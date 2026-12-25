function Get-SHIRPipelinePerformance {
    <#
    .SYNOPSIS
    Summarize factory failures and attributed copy throughput.
    .EXAMPLE
    Get-SHIRPipelinePerformance rg-demo adf-demo ir-demo
    #>
    param([string]$ResourceGroupName, [string]$DataFactoryName, [string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24, [ValidateRange(1, 500)][int]$MaxRuns = 100,
        $Context = (Get-AzContext), [datetime]$End = [datetime]::UtcNow)
    $scope = @{ResourceGroupName = $ResourceGroupName; DataFactoryName = $DataFactoryName }
    $start = $End.AddHours(-$LookbackHours)
    $runs = @(Invoke-SHIRRead Get-AzDataFactoryV2PipelineRun ($scope + @{LastUpdatedAfter = $start; LastUpdatedBefore = $End }) $Context)
    $incomplete = $runs.Count -gt $MaxRuns
    $failures = 0
    $selected = [math]::Min($runs.Count, $MaxRuns)
    $copies = foreach ($run in $runs | Sort-Object LastUpdated -Descending | Select-Object -First $MaxRuns) {
        $argsForRun = $scope + @{PipelineRunId = $run.RunId; RunStartedAfter = $start; RunStartedBefore = $End }
        try { $activities = Invoke-SHIRRead Get-AzDataFactoryV2ActivityRun $argsForRun $Context }
        catch { $failures++; $incomplete = $true; continue }
        foreach ($activity in $activities) {
            if ($activity.ActivityType -ne 'Copy') { continue }
            $details = $activity.Output
            if ($null -ne $details -and $details.GetType().FullName -eq 'Newtonsoft.Json.Linq.JObject') {
                $details = $details.ToString()
            }
            if ($details -is [string]) {
                try { $details = ConvertFrom-Json $details -ErrorAction Stop }
                catch { $incomplete = $true; continue }
            }
            if (!$details.effectiveIntegrationRuntime) { $incomplete = $true; continue }
            if (([string]$details.effectiveIntegrationRuntime -split ' \(')[0] -ne $IntegrationRuntimeName) { continue }
            [pscustomobject]@{
                Pipeline = $run.PipelineName; Status = $activity.Status; FailureType = $activity.Error.failureType
                KBps = $details.throughput; Bytes = $details.dataWritten; Seconds = $details.copyDuration
                QueueSeconds = $details.durationInQueue.integrationRuntimeQueue
            }
        }
    }
    [pscustomobject]@{
        WindowStart = $start; WindowEnd = $End; MaxRuns = $MaxRuns
        FactoryRuns = $runs.Count; FactoryFailures = @($runs | Where-Object Status -EQ Failed).Count; RunsInspected = $selected - $failures
        RunsSelected = $selected; RunsFailedToInspect = $failures; RunsNotSelected = $runs.Count - $selected
        Incomplete = $incomplete; Copies = @($copies)
        MeanKBps = ($copies | Where-Object { $null -ne $_.KBps } | Measure-Object KBps -Average).Average
    }
}
