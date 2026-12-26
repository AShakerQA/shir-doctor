Describe 'Run correlation' {
    It 'separates equal payloads across runs and refuses to guess repeated pairs' {
        $p=@{Copies=@(
            foreach ($id in 1..7) {
                @{RunId=$id;Pipeline='p';Role='Delivery';Status=$(if ($id -eq 4) {'Failed'} else {'Succeeded'});Bytes=100;RunStatus='Succeeded'}
            }
            foreach ($id in 1,2,3,3,5,7) {
                @{RunId=$id;Pipeline='p';Role='Archive';Status=$(if ($id -eq 2) {'Failed'} elseif ($id -eq 5) {'Running'} else {'Succeeded'});Bytes=100}
            }
        ) | ForEach-Object { [pscustomobject]$_ }}
        $j=@(Get-SHIRJourney $p)
        $j.State | Should -Be @('BothSucceeded','ArchiveFailed','Ambiguous','DeliveryFailed','Unknown','ArchiveNotObserved','BothSucceeded')
        $j[0].CombinedBytes | Should -Be 200
        $j[2].CombinedBytes | Should -BeNullOrEmpty
        $p.Incomplete=$true
        (Get-SHIRJourney $p)[5].State | Should -Be Unknown
    }
}

Describe 'Daily transfer evidence' {
    It 'renders multiple stages and partial inputs without treating values as HTML' {
        $r=@{Runtime='example';Hours=24;EndUtc=[datetime]::UtcNow;Assessment=@{Health='Warning';Summary=@()}
            VM=@{AvailableMemory=@{MinBytes=1GB}};NodeWorkload=@(@{Node='worker'})
            Guest=@{QueryErrors=@{Perf='AccessDenied'}};Plan=@{EstimatedMonthlyCost=@{Currency='GBP'}}
            Pipeline=@{Journeys=@(@{Pipeline='<unsafe>';State='ArchiveFailed'});RoleTotals=@(@{Role='Delivery'})
                FailureDiagnostics=@(@{Category='Connectivity'});InspectionErrors=@{Throttled=2}
                SuccessfulCopyBytes=1000000;WeightedBytesPerSecond=2000000}}
        Export-SHIRReport $r "$TestDrive/stages.html" Html
        $html=Get-Content "$TestDrive/stages.html" -Raw
        foreach ($value in '1.00 GiB','2.00 MB/s','&lt;unsafe&gt;','ArchiveFailed','Throttled','Connectivity','Delivery','AccessDenied','GBP','worker') {
            $html | Should -Match $value
        }
    }
    It 'validates daily settings before inspection' {
        $ctx=@{Subscription=@{Id='s'}}
        { Invoke-SHIRDailyReport rg f ir -Context @{} } | Should -Throw '*subscription*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -CostScenario @{Other=2} } | Should -Throw '*scenario*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -ActivityRoles @{send='Delivery'} } | Should -Throw '*pipeline*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -History @() -LookbackHours 2 } | Should -Throw '*history*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -GuestDiskFloorMB 5 } | Should -Throw '*Thresholds*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -VMName vm -IncludeGuestMetrics -WorkspaceId (New-Guid) -GuestDiskFloorMB 5 -GuestVolumes 'bad' } | Should -Throw '*drive*'
    }
}
