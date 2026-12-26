Describe 'Coverage explanations' {
    InModuleScope SHIRDoctor {
        It 'distinguishes invalid, incomplete, missing and unrequested evidence' {
            $r=@{Hours=24;Requested=@{VM=$true;Pipeline=$true};Assessment=@{Summary=@(
                @{Name='CpuPercentage';Samples=1440;Min=50;Max=50}
                @{Name='AvailableMemory';Samples=0;Invalid=1440})}
                VM=@{CPUSamples=1400};Pipeline=@{RunsInspected=1;Incomplete=$true}}
            $rows=Get-SHIRCoverage $r $false
            ($rows | Where-Object Signal -EQ CpuPercentage).State | Should -Be Unreliable
            ($rows | Where-Object Signal -EQ AvailableMemory).State | Should -Be Unreliable
            ($rows | Where-Object Signal -EQ ActivityDetails).State | Should -Be Partial
            ($rows | Where-Object Signal -EQ VMCPU).State | Should -Be Available
            ($rows | Where-Object Signal -EQ GuestDisk).State | Should -Be Skipped
            ($rows | Where-Object Signal -EQ VMMemory).State | Should -Be Missing
        }
    }
}
