function Invoke-SHIRFleetReport {
    <#
    .SYNOPSIS
    Compare multiple named environments with explicit subscription contexts.
    .EXAMPLE
    Invoke-SHIRFleetReport -Targets $targets -ThrottleLimit 3
    #>
    param(
        [Parameter(Mandatory)][hashtable[]]$Targets,
        [ValidateRange(1, 8)][int]$ThrottleLimit = 1,
        [ValidateRange(1, 168)][int]$LookbackHours = 24
    )
    $requests = foreach ($target in $Targets) {
        foreach ($field in 'Environment', 'SubscriptionId', 'ResourceGroupName', 'DataFactoryName', 'IntegrationRuntimeName') {
            if ([string]::IsNullOrWhiteSpace($target[$field])) { throw "Missing field $field." }
        }
        if ($target.SubscriptionId -ne $target.Context.Subscription.Id) { throw 'Subscription mismatch.' }
        Assert-SHIRTarget $target.ResourceGroupName $target.DataFactoryName $target.IntegrationRuntimeName
        if ($target.VMName) { Assert-SHIRResourceName VM $target.VMName }
        if ($target.VMResourceGroup) { Assert-SHIRResourceName Group $target.VMResourceGroup }
        $params = @{LookbackHours = $LookbackHours }
        foreach ($field in 'Context', 'ResourceGroupName', 'DataFactoryName', 'IntegrationRuntimeName', 'VMName', 'VMResourceGroup', 'VMCPUWarning') {
            if ($target.ContainsKey($field)) { $params[$field] = $target[$field] }
        }
        @{Label = $target.Environment; Params = $params }
    }
    $modulePath = Join-Path $PSScriptRoot '../SHIRDoctor.psd1'
    $results = if ($ThrottleLimit -gt 1) {
        $requests | ForEach-Object -Parallel {
            $paramsForRun = $_.Params
            $label = $_.Label
            try {
                Import-Module $using:modulePath -ErrorAction Stop
                @{
                    Label  = $label
                    Report = (Invoke-SHIRHealthReport @paramsForRun -ErrorAction Stop)
                }
            }
            catch { @{Label = $label; Report = $null } }
        } -ThrottleLimit $ThrottleLimit
    }
    else {
        foreach ($request in $requests) {
            $paramsForRun = $request.Params
            try {
                @{
                    Label  = $request.Label
                    Report = (Invoke-SHIRHealthReport @paramsForRun -ErrorAction Stop)
                }
            }
            catch { @{Label = $request.Label; Report = $null } }
        }
    }
    foreach ($item in $results | Sort-Object { $_.Label }) {
        $a = $item.Report.Assessment
        [pscustomobject]@{
            Environment = $item.Label
            Health      = ($a.Health ?? 'Unknown')
            PeakQueue   = ($a.Summary | Where-Object Name -EQ QueueLength).Max
            Report      = $item.Report
        }
    }
}
