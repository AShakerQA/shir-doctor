Describe 'Offline HTML report' {
    It 'escapes names, preserves zeros and displays gaps' {
        $r=@{Runtime='<script>bad</script>';Hours=24;EndUtc=[datetime]::UtcNow;Assessment=@{Health='Critical';Critical=@('Offline');Summary=@(@{Name='CPU';Mean=0})};Gaps=@('VM');Nodes=@(@{Name='a&b'});VM=@{IO=@{'Disk'=@{Bytes=0}}};Guest=@{Counters=@()};Pipeline=@{FactoryRuns=1;Copies=@(@{Pipeline='<img>'})}}
        Export-SHIRReport $r "$TestDrive/out.html" Html
        $html=Get-Content "$TestDrive/out.html" -Raw
        $html | Should -Not -Match '<script>|<img>'
        foreach ($term in 'a&amp;b','&lt;img&gt;','Incomplete: VM','<td>0</td>','Critical','Guest counters') { $html | Should -Match $term }
    }
    It 'renders runtime-only reports' {
        $r=@{Runtime='demo';Hours=1;EndUtc=[datetime]::UtcNow;Assessment=@{Health='Healthy';Summary=@()}}
        Export-SHIRReport $r "$TestDrive/min.html" Html
        Get-Content "$TestDrive/min.html" -Raw | Should -Not -Match 'Mapped VM'
    }
}
