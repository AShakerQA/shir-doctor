Describe 'Local host diagnostic' {
    It 'does not attempt remote access from another OS' -Skip:$IsWindows {
        { Test-SHIRHost } | Should -Throw '*Windows*'
    }
    It 'routes the requested window only to the local Windows collector' {
        Mock Get-SHIRLocalSnapshot -ModuleName SHIRDoctor { @{Hours=$Hours} }
        if ($IsWindows) {
            (Test-SHIRHost -Hours 6).Hours | Should -Be 6
            Should -Invoke Get-SHIRLocalSnapshot -ModuleName SHIRDoctor -Exactly -Times 1 -ParameterFilter { $Hours -eq 6 }
        }
        else {
            { Test-SHIRHost -Hours 6 } | Should -Throw '*Windows*'
            Should -Invoke Get-SHIRLocalSnapshot -ModuleName SHIRDoctor -Exactly -Times 0
        }
    }
    InModuleScope SHIRDoctor {
        It 'keeps unavailable, absent and zero separate' {
            (Read-LocalSignal Probe {throw 'private'}).State | Should -Be Unavailable
            (Read-LocalSignal Probe {}).State | Should -Be NoData
            (Read-LocalSignal Probe {0}).State | Should -Be Observed
        }
        It 'does not infer service permissions from caller counters' {
            function Get-CimInstance {
                param($ClassName,$Filter)
                if ($ClassName -eq 'Win32_Service') { @{State='Running';StartName='svc';PathName='"C:\Example\runtime.exe"'} }
                elseif ($ClassName -eq 'Win32_OperatingSystem') { @{LastBootUpTime=[datetime]::Now.AddDays(-1)} }
                else { @{DeviceID='C:';FreeSpace=10} }
            }
            function Get-Item { param($LiteralPath) @{VersionInfo=@{FileVersion='5.0'}} }
            function Get-LocalGroupMember { param($SID) [pscustomobject]@{Name='svc'} }
            function Get-Counter { @{CounterSamples=@{CookedValue=123}} }
            function Get-WinEvent { param($FilterHashtable,$MaxEvents) [pscustomobject]@{Id=60000;Message='private'} }
            $r=Get-SHIRLocalSnapshot 1
            $r.ServiceCounterAccess | Should -Be Unverified
            $r.ServiceAccount | Should -Be svc
            $r.Signals.Count | Should -Be 10
            ($r.Signals | Where-Object Name -eq CallerMemoryMB).Value | Should -Be 123
            $r | ConvertTo-Json -Depth 8 | Should -Not -Match 'private|runtime.exe'
        }
    }
}
