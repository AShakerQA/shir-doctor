function Test-SHIRHost {
    <#
    .SYNOPSIS
    Inspect the local Windows host as the caller. No remoting or configuration changes.
    .EXAMPLE
    Test-SHIRHost -Hours 24
    #>
    param([ValidateRange(1, 168)][int]$Hours = 24)
    if (!$IsWindows) { throw 'Run locally on a Windows SHIR host.' }
    Get-SHIRLocalSnapshot -Hours $Hours
}
