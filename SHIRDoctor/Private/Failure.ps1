function Get-SHIRFailureHint($Detail) {
    if ($Detail -is [string]) {
        try { $Detail = ConvertFrom-Json $Detail -ErrorAction Stop } catch { $Detail = $null }
    }
    $signal = "$($Detail.errorCode) $($Detail.message)"
    $category, $check = switch -Regex ($signal) {
        'access.?denied|forbidden|permission denied|authorizationfailed' { 'Access'; 'Check endpoint and path permissions.'; break }
        'authentication|login failed|invalid.?credential|unauthorized' { 'Authentication'; 'Check linked service identity and credential expiry.'; break }
        'timed?.?out|timeout' { 'Timeout'; 'Compare activity duration with its timeout and retries.'; break }
        'disk full|no space|quota.?exceeded|insufficient storage' { 'Storage'; 'Check destination capacity and quota.'; break }
        'dns|connection refused|host unreachable|name resolution|connectfailed' { 'Connectivity'; 'Check name resolution and the network path from the runtime.'; break }
        default { 'Unknown'; 'Inspect the failed run in ADF Studio.' }
    }
    [pscustomobject]@{Category = $category; NextCheck = $check }
}
