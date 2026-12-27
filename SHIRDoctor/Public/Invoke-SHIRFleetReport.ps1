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
        ConvertTo-SHIRFleetRequest $target $LookbackHours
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
