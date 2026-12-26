Describe 'Component health' {
    InModuleScope SHIRDoctor {
        It 'isolates thresholds and requires observed volumes' {
            $r=[pscustomobject]@{Gaps=@();Complete=$true;Requested=@{Guest=$true};Assessment=@{Health='Healthy';Warnings=@()};Guest=@{Counters=@(
              @{Signal='Disk';Volume='Hidden';MinimumMB=0;Sufficient=$true}
              [pscustomobject]@{Signal='Disk';Volume='C:';MinimumMB=1500;Sufficient=$true}
              [pscustomobject]@{Signal='Memory';MinimumMB=10;Sufficient=$true}
            )}}
            Add-SHIRComponentHealth $r 50 1000 @('C:','D:')
            $r.Components.Guest | Should -Be Warning
            $r.Assessment.Warnings.Count | Should -Be 1
            $r.Complete | Should -BeFalse
            $r.Gaps.Count | Should -Be 1
        }
        It 'does not let strict gates accept flat CPU' {
            $a=@{Health='Healthy';Cautions=@('Flat')}
            Test-SHIRGate @{Assessment=$a} | Should -BeTrue
            Test-SHIRGate @{Assessment=$a} -StrictTelemetry | Should -BeFalse
        }
    }
}
