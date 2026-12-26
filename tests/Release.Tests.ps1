Describe 'v2 release boundaries' {
    It 'escapes hostile activity and pipeline labels across optional tables' {
        $label="</td><script>alert(1)</script><img src='external'>"
        $row=@{Pipeline=$label;RunId=$label;Activity=$label;Category=$label;State='Unknown'}
        $r=@{Runtime='demo';EndUtc=[datetime]::UtcNow;Hours=24;Assessment=@{}
            Pipeline=@{FailureDiagnostics=@($row);Journeys=@($row);Copies=@($row)}
            CopyWindows=@($row);ServiceLevels=@($row)}
        Export-SHIRReport $r "$TestDrive/boundary.html" Html
        $view=Get-Content "$TestDrive/boundary.html" -Raw
        $view | Should -Not -Match '<script|<img'
        $view | Should -Match '&lt;script&gt;'
        $view | Should -Match "tabindex='0'"
        $view | Should -Match "default-src 'none'"
    }
    It 'checks delivery files within each run and excludes archive writes' {
        $start=[datetime]::UtcNow.Date.AddDays(-1)
        $runs=foreach ($i in 1..100) {
            [pscustomobject]@{RunId=$i;Pipeline='x';Start=$start;End=$start.AddMinutes(2);Status='Succeeded'}
        }
        $copies=foreach ($i in 1..100) {
            [pscustomobject]@{RunId=$i;Role='Delivery';Status='Succeeded';FilesWritten=1}
            [pscustomobject]@{RunId=$i;Role='Archive';Status='Succeeded';FilesWritten=1}
        }
        $p=@{ObservedRuns=$runs;Copies=$copies}
        $s=@{name='x';expectedRuns=100;minimumFilesWritten=1}
        (Get-SHIRServiceLevel $p $s).State | Should -Be Met
        $copies[98].FilesWritten=0
        (Get-SHIRServiceLevel $p $s).State | Should -Be TooFewFiles
    }
    InModuleScope SHIRDoctor {
        It 'honours a bounded retry delay and recovers on the next call' {
            Mock Start-Sleep {}
            $counter=@{n=0}
            function Get-AzMetric {
                $counter.n++
                if ($counter.n -eq 1) {
                    $ex=[Exception]::new('private')
                    $ex | Add-Member -NotePropertyName Response -NotePropertyValue @{StatusCode=429;Headers=@{RetryAfter=@{Delta=[timespan]::FromSeconds(90)}}}
                    throw $ex
                }
                'recovered'
            }
            Invoke-SHIRRead Get-AzMetric @{} @{Subscription=@{Id='sub'}} | Should -Be recovered
            Should -Invoke Start-Sleep -Exactly -Times 1 -ParameterFilter { $Seconds -eq 60 }
        }
    }
}
