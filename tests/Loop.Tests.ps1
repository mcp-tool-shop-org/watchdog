BeforeAll {
  . (Join-Path $PSScriptRoot 'Helpers.ps1')
  Import-Module (Join-Path $script:WatchdogModule 'Watchdog.psd1') -Force
}

# Every external effect is replaced inside the module: Invoke-WatchdogGpuProbe, Stop-Process, Get-Process,
# Get-CimInstance, Start-Sleep, Test-WslDistroRunning, and Invoke-ProcessWithTimeout are mocked.
# Nothing on the host is read for real, called, or killed.
Describe 'Invoke-WatchdogLoop' {
  BeforeEach {
    $script:loopRoot = Get-WatchdogTestDir ('loop-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:loopRoot -Force | Out-Null
  }

  It 'logs a normal sample and stops cleanly on the STOP file' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      (Get-Content $script:T.Csv)[-1] | Should -Match ',50,100\.0,10000,50,32,,ok$'
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'watchdog up: interval 2s'
      $log | Should -Match 'watchdog stopped \(clean, STOP file\)'
      Test-Path $script:T.Heartbeat | Should -BeFalse
      Test-Path $script:T.Dead | Should -BeFalse
    }
  }

  It 'kills only the guarded interpreter on a breach and leaves a TRIPPED sentinel' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\t\python.exe' }, [pscustomobject]@{ Id = 7; Path = 'C:\other\python.exe' }) }
      Mock Get-VramHolders { 'holders: python(pid 4242)=30000MiB' }
      Mock Stop-Process { }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4242 }
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'KILL VRAM 31500MiB>=31200 — holders: python\(pid 4242\)'
      $log | Should -Match 'ABORT — VRAM 31500MiB>=31200 — killed win python PID\(s\): 4242'
      Get-Content $script:T.Trip -Raw | Should -Match 'killed win python'
      Test-Path $script:T.NoTarget | Should -BeFalse
    }
  }

  It 'kills a matching WSL process when the distro is already running' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { [pscustomobject]@{ ExitCode = 0; Out = ''; StreamsDrained = $true } }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Test-WslDistroRunning -Times 1 -Exactly -ParameterFilter { $Distro -eq 'Ubuntu' -and $TimeoutSec -eq 4 -and $StreamDrainMs -eq 1000 }
      Should -Invoke Invoke-ProcessWithTimeout -Times 1 -Exactly -ParameterFilter {
        $FileName -eq 'wsl.exe' -and $TimeoutSec -eq 5 -and $StreamDrainMs -eq 1000 -and $PassThru -and ($ArgumentList -join '|') -eq '-d|Ubuntu|--exec|pkill|-9|-f|--|train.py'
      }
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'ABORT — TEMP 90C>=87C — wsl pkill exit=0'
      Test-Path $script:T.NoTarget | Should -BeFalse
    }
  }

  It 'passes a WslKillPattern with pipes, semicolons, spaces, and quotes directly via --exec as a single argument' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $pattern = 'python "my train.py" | tee out; --tag=''a b'''
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { [pscustomobject]@{ ExitCode = 0; Out = ''; StreamsDrained = $true } }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = $pattern }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Invoke-ProcessWithTimeout -Times 1 -Exactly -ParameterFilter {
        $FileName -eq 'wsl.exe' -and $TimeoutSec -eq 5 -and $StreamDrainMs -eq 1000 -and $PassThru -and
        $ArgumentList.Count -eq 8 -and $ArgumentList[0] -eq '-d' -and $ArgumentList[1] -eq 'Ubuntu' -and
        $ArgumentList[2] -eq '--exec' -and $ArgumentList[3] -eq 'pkill' -and $ArgumentList[4] -eq '-9' -and
        $ArgumentList[5] -eq '-f' -and $ArgumentList[6] -eq '--' -and
        $ArgumentList[7] -ceq 'python "my train.py" | tee out; --tag=''a b'''
      }
    }
  }

  It 'places -- before WslKillPattern so a leading-dash pattern cannot be parsed as a pkill option' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $pattern = '--signal=0 -e train.py'
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { [pscustomobject]@{ ExitCode = 0; Out = ''; StreamsDrained = $true } }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = $pattern }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Invoke-ProcessWithTimeout -Times 1 -Exactly -ParameterFilter {
        $FileName -eq 'wsl.exe' -and $ArgumentList.Count -eq 8 -and
        $ArgumentList[0] -eq '-d' -and $ArgumentList[1] -eq 'Ubuntu' -and $ArgumentList[2] -eq '--exec' -and
        $ArgumentList[3] -eq 'pkill' -and $ArgumentList[4] -eq '-9' -and $ArgumentList[5] -eq '-f' -and
        $ArgumentList[6] -eq '--' -and $ArgumentList[7] -ceq '--signal=0 -e train.py'
      }
    }
  }

  It 'skips both Windows and WSL kills in Invoke-WatchdogLoop without consent (including non-boolean AllowKill)' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      foreach ($consent in @($false, 'true')) {
        $sub = Join-Path $Root ('noconsent-' + [guid]::NewGuid().ToString('N'))
        $script:T = Get-WatchdogPaths -Root $sub
        Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 31500') }
        Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
        Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\t\python.exe' }) }
        Mock Get-VramHolders { 'holders: python(pid 4242)=30000MiB' }
        Mock Stop-Process { }
        Mock Test-WslDistroRunning { throw 'should not query WSL without consent' }
        Mock Invoke-ProcessWithTimeout { throw 'should not kill WSL without consent' }
        Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
        $cfg = [pscustomobject]@{ Root = $sub; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $consent; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
        Invoke-WatchdogLoop -Config $cfg
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Test-WslDistroRunning -Times 0 -Exactly
        Should -Invoke Invoke-ProcessWithTimeout -Times 0 -Exactly
        $log = Get-Content $script:T.Kill -Raw
        $log | Should -Match 'kill skipped: no consent'
        $log | Should -Match 'BREACH WITH NO KILLABLE TARGET'
        Test-Path $script:T.Dead | Should -BeFalse
      }
    }
  }

  It 'refreshes the heartbeat around slow WSL calls so heartbeat age stays below StaleSec' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:testClock = [DateTimeOffset]::Parse('2026-11-24T12:00:00.000Z')
      $script:hbStates = [System.Collections.Generic.List[object]]::new()
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 31500') }
      Mock Get-WatchdogTimestamp { $script:testClock.ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders {
        $script:testClock = $script:testClock.AddSeconds(8)
        'holders: none reported >0'
      }
      Mock Test-WslDistroRunning {
        $script:testClock = $script:testClock.AddSeconds(9)
        $script:hbStates.Add((Get-WatchdogHeartbeatState -Path $script:T.Heartbeat -StaleSec 15 -Now $script:testClock))
        $true
      }
      Mock Invoke-ProcessWithTimeout {
        $script:testClock = $script:testClock.AddSeconds(9)
        $script:hbStates.Add((Get-WatchdogHeartbeatState -Path $script:T.Heartbeat -StaleSec 15 -Now $script:testClock))
        [pscustomobject]@{ ExitCode = 0; Out = ''; StreamsDrained = $true }
      }
      Mock Start-Sleep {
        $script:hbStates.Add((Get-WatchdogHeartbeatState -Path $script:T.Heartbeat -StaleSec 15 -Now $script:testClock))
        New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      ($script:testClock - [DateTimeOffset]::Parse('2026-11-24T12:00:00.000Z')).TotalSeconds | Should -Be 26
      $script:hbStates.Count | Should -Be 3
      foreach ($st in $script:hbStates) {
        $st.State | Should -Be 'RUNNING'
        $st.AgeSec | Should -BeLessOrEqual 15
      }
    }
  }

  It 'names a breach with no killable target as a gap, not a success' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('40, 100.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 3355443 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $false }
      Mock Invoke-ProcessWithTimeout { throw 'should not run pkill' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Invoke-ProcessWithTimeout -Times 0 -Exactly
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'BREACH WITH NO KILLABLE TARGET — RAM 95%>=90%'
      $log | Should -Match 'wsl distro not running, skipped'
      Get-Content $script:T.NoTarget -Raw | Should -Match 'no killable target'
    }
  }

  It 'skips WSL pkill and logs a short reason when checking the distro throws' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { throw 'wsl.exe timed out after 10 s' }
      Mock Invoke-ProcessWithTimeout { throw 'should not run pkill' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Invoke-ProcessWithTimeout -Times 0 -Exactly
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'BREACH WITH NO KILLABLE TARGET'
      $log | Should -Match 'wsl distro check failed \(wsl\.exe timed out after 10 s\), skipped'
      Test-Path $script:T.NoTarget | Should -BeTrue
    }
  }

  It 'treats WSL pkill exit 1 as no match and records NO_TARGET' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { [pscustomobject]@{ ExitCode = 1; Out = ''; StreamsDrained = $true } }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'BREACH WITH NO KILLABLE TARGET — TEMP 90C>=87C — wsl pkill exit=1'
      Test-Path $script:T.NoTarget | Should -BeTrue
    }
  }

  It 'records wsl pkill timeout and keeps the loop running' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { throw 'wsl.exe timed out after 15 s' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'wsl pkill timed out'
      $log | Should -Match 'watchdog stopped \(clean'
      Test-Path $script:T.NoTarget | Should -BeTrue
    }
  }

  It 'records wsl pkill failure reason and keeps the loop running' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('90, 300.0, 1000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Test-WslDistroRunning { $true }
      Mock Invoke-ProcessWithTimeout { throw 'wsl.exe failed to start' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = 'train.py' }
      Invoke-WatchdogLoop -Config $cfg
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'wsl pkill failed \(wsl\.exe failed to start\)'
      $log | Should -Match 'watchdog stopped \(clean'
      Test-Path $script:T.NoTarget | Should -BeTrue
    }
  }

  It 'says so when there is nothing to kill and no WSL pattern' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('40, 100.0, 32000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Get-VramHolders { 'holders: none reported >0' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Get-Content $script:T.Kill -Raw | Should -Match 'no targets found'
      Test-Path $script:T.NoTarget | Should -BeTrue
    }
  }

  It 'records a bad GPU sample as sample_error and keeps running' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('Unable to determine the device handle') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      (Get-Content $script:T.Csv)[-1] | Should -Match ',sample_error$'
      Get-Content $script:T.Kill -Raw | Should -Match 'watchdog sample error: nvidia-smi gave no parseable GPU line'
      Get-Content $script:T.Kill -Raw | Should -Match 'watchdog stopped \(clean'
    }
  }

  It 'skips a locked heartbeat write instead of dying (2026-08-25)' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      # A real exclusive lock on the heartbeat, as when a status read raced the write on 2026-08-25.
      'locked' | Set-Content $script:T.Heartbeat
      $lock = [System.IO.File]::Open($script:T.Heartbeat, 'Open', 'ReadWrite', 'None')
      try {
        Invoke-WatchdogLoop -Config $cfg
      } finally {
        $lock.Dispose()
      }
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'heartbeat write skipped \(.+?\) — loop continues'
      $log | Should -Match 'Access to the path.*denied|cannot access the file'
      $log | Should -Not -Match 'heartbeat write skipped \(file locked\)'
      $log | Should -Match 'watchdog stopped \(clean'
    }
  }

  It 'records the first-line exception message when heartbeat write fails for another reason' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      [IO.File]::WriteAllText($script:T.Csv, "timestamp,gpu_temp_c,gpu_power_w,vram_mib,ram_pct,ram_gb,sd_python_pids,state`n")
      Mock Set-Content { throw "Disk full`r`nsecond line detail" }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'heartbeat write skipped \(Disk full\) — loop continues'
      $log | Should -Not -Match 'second line detail'
      $log | Should -Match 'watchdog stopped \(clean'
    }
  }

  It 'writes a valid UTC heartbeat atomically and leaves no leftover .tmp.* file' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $paths = Get-WatchdogPaths -Root $Root
      Write-LoopHeartbeat -HeartbeatPath $paths.Heartbeat -KillLogPath $paths.Kill
      Test-Path -LiteralPath $paths.Heartbeat | Should -BeTrue
      $s = Get-WatchdogHeartbeatState -Path $paths.Heartbeat -StaleSec 15
      $s.State | Should -Be 'RUNNING'
      $s.Source | Should -Be 'content'

      '2020-01-01T00:00:00.000Z' | Set-Content -LiteralPath $paths.Heartbeat
      'stale-tmp' | Set-Content -LiteralPath "$($paths.Heartbeat).tmp.$PID"
      Write-LoopHeartbeat -HeartbeatPath $paths.Heartbeat -KillLogPath $paths.Kill
      $txt = (Get-Content -LiteralPath $paths.Heartbeat -Raw).Trim()
      $txt | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$'
      $txt | Should -Not -Be '2020-01-01T00:00:00.000Z'
      @(Get-ChildItem -LiteralPath $Root -Filter '*.tmp.*').Count | Should -Be 0
      Test-Path -LiteralPath $paths.Kill | Should -BeFalse
    }
  }

  It 'cleans up its temp file in finally when File::Move fails and the loop carries on' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      'locked-before-loop' | Set-Content -LiteralPath $script:T.Heartbeat
      'leftover' | Set-Content -LiteralPath "$($script:T.Heartbeat).tmp.$PID"
      $lock = [System.IO.File]::Open($script:T.Heartbeat, 'Open', 'ReadWrite', 'None')
      try {
        Invoke-WatchdogLoop -Config $cfg
      } finally {
        $lock.Dispose()
      }
      @(Get-ChildItem -LiteralPath $Root -Filter '*.tmp.*').Count | Should -Be 0
      (Get-Content -LiteralPath $script:T.Heartbeat -Raw).Trim() | Should -Be 'locked-before-loop'
      (Get-Content $script:T.Csv)[-1] | Should -Match ',50,100\.0,10000,50,32,,ok$'
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'heartbeat write skipped \(.+?\) — loop continues'
      $log | Should -Match 'watchdog stopped \(clean, STOP file\)'
      Test-Path $script:T.Dead | Should -BeFalse
    }
  }

  It 'writes _watchdog_DEAD when the loop dies any other way than the STOP file' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep { throw 'boom' }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Get-Content $script:T.Dead -Raw | Should -Match 'loop died: boom'
      Get-Content $script:T.Kill -Raw | Should -Match 'watchdog DEAD — loop died: boom'
    }
  }

  It 'uses filtered CIM property projections and accounts for elapsed sample time before sleeping' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:recordedSleepMs = -1
      Mock Invoke-WatchdogGpuProbe {
        [System.Threading.Thread]::Sleep(150)
        @('50, 100.0, 10000')
      }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep {
        $script:recordedSleepMs = $Milliseconds
        New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Get-CimInstance -Times 1 -Exactly -ParameterFilter { $ClassName -eq 'Win32_OperatingSystem' -and ($Property -contains 'TotalVisibleMemorySize') -and $OperationTimeoutSec -eq 5 }
      Should -Invoke Get-CimInstance -Times 1 -Exactly -ParameterFilter { $ClassName -eq 'Win32_OperatingSystem' -and ($Property -contains 'FreePhysicalMemory') -and $OperationTimeoutSec -eq 5 }
      $script:recordedSleepMs | Should -BeGreaterOrEqual 0
      $script:recordedSleepMs | Should -BeLessThan 1950
    }
  }

  It 'clamps sleep to 0 ms and logs sample_error when a hung nvidia-smi probe times out' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:recordedSleepMs = -1
      Mock Invoke-WatchdogGpuProbe {
        [System.Threading.Thread]::Sleep(1050)
        throw 'nvidia-smi timed out after 5 s'
      }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @() }
      Mock Start-Sleep {
        $script:recordedSleepMs = $Milliseconds
        New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @(); IntervalSec = 1; StaleSec = 15; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      $script:recordedSleepMs | Should -Be 0
      (Get-Content $script:T.Csv)[-1] | Should -Match ',sample_error$'
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'watchdog sample error: nvidia-smi timed out after 5 s'
      $log | Should -Match 'watchdog stopped \(clean, STOP file\)'
      Test-Path $script:T.Dead | Should -BeFalse
    }
  }

  It 'matches and kills non-python configured target executables on breach' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process {
        @(
          [pscustomobject]@{ Id = 9001; Path = 'C:\tools\llama-server.exe' },
          [pscustomobject]@{ Id = 9002; Path = 'C:\other\llama-server.exe' }
        )
      } -ParameterFilter { $Name -contains 'llama-server' }
      Mock Get-VramHolders { 'holders: llama-server(pid 9001)=31500MiB' }
      Mock Stop-Process { }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\tools\llama-server.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 9001 }
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'ABORT — VRAM 31500MiB>=31200 — killed win target PID\(s\): 9001'
      Get-Content $script:T.Trip -Raw | Should -Match 'killed win target PID\(s\): 9001'
      Test-Path $script:T.NoTarget | Should -BeFalse
    }
  }

  It 'does not mask Stop-Process failures and writes NO_TARGET when all kills fail' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\t\python.exe' }) }
      Mock Get-VramHolders { 'holders: python(pid 4242)=31500MiB' }
      Mock Stop-Process { throw 'Access is denied' }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4242 }
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'BREACH WITH NO KILLABLE TARGET'
      $log | Should -Match 'failed to kill win PID\(s\): PID 4242 \(Access is denied\)'
      $log | Should -Not -Match 'killed win python PID'
      Test-Path $script:T.NoTarget | Should -BeTrue
      Get-Content $script:T.NoTarget -Raw | Should -Match 'failed to kill win PID\(s\): PID 4242'
    }
  }

  It 'records both succeeded and failed PIDs on partial Stop-Process failure' {
    InModuleScope Watchdog -Parameters @{ Root = $script:loopRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process {
        @(
          [pscustomobject]@{ Id = 100; Path = 'C:\t\python.exe' },
          [pscustomobject]@{ Id = 200; Path = 'C:\t\python.exe' }
        )
      }
      Mock Get-VramHolders { 'holders: python(pid 200)=20000MiB' }
      Mock Stop-Process { if ($Id -eq 200) { throw 'Access is denied' } }
      Mock Start-Sleep { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 1; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      $log = Get-Content $script:T.Kill -Raw
      $log | Should -Match 'ABORT — VRAM 31500MiB>=31200 — killed win python PID\(s\): 100 \| failed to kill win PID\(s\): PID 200 \(Access is denied\)'
      Test-Path $script:T.NoTarget | Should -BeFalse
    }
  }
}

Describe 'watchdog-loop.ps1 consent and detect-only mode' {
  BeforeEach {
    $script:wdRoot = Get-WatchdogTestDir ('wdloop-' + [guid]::NewGuid().ToString('N'))
    $script:wdPaths = Get-WatchdogPaths -Root $script:wdRoot
    $script:wdLoopScript = Join-Path $script:WatchdogModule 'watchdog-loop.ps1'
    $global:WatchdogLoopTestState = @{
      Paths        = $script:wdPaths
      SleepCount   = 0
      SawHeartbeat = $false
    }
  }

  AfterEach {
    Remove-Variable -Name WatchdogLoopTestState -Scope Global -ErrorAction SilentlyContinue
  }

  It 'starts and produces a live heartbeat when AllowKill = $false in config' {
    $cfgPath = New-WatchdogTestConfig -Root $script:wdRoot -AllowKill $false
    Mock Invoke-WatchdogGpuProbe { @('50, 100.0, 10000') }
    Mock Start-Transcript { }
    Mock Stop-Transcript { }
    Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
    Mock Get-Process { @() }
    Mock Get-Counter { [pscustomobject]@{ CounterSamples = @() } }
    Mock Stop-Process { throw 'unexpected Stop-Process' }
    Mock Start-Sleep {
      $global:WatchdogLoopTestState.SleepCount++
      if (Test-Path -LiteralPath $global:WatchdogLoopTestState.Paths.Heartbeat) { $global:WatchdogLoopTestState.SawHeartbeat = $true }
      New-Item -ItemType File -Path $global:WatchdogLoopTestState.Paths.Stop -Force | Out-Null
    }
    & $script:wdLoopScript -ConfigPath $cfgPath
    $global:WatchdogLoopTestState.SawHeartbeat | Should -BeTrue
    $global:WatchdogLoopTestState.SleepCount | Should -Be 1
    (Get-Content $script:wdPaths.Csv)[-1] | Should -Match ',ok$'
    Get-Content $script:wdPaths.Kill -Raw | Should -Match 'watchdog stopped \(clean, STOP file\)'
    Test-Path $script:wdPaths.Dead | Should -BeFalse
  }

  It 'runs in detect-only mode without consent: kills nothing, logs kill skipped: no consent, and keeps looping' {
    $cfgPath = New-WatchdogTestConfig -Root $script:wdRoot -AllowKill $false
    Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
    Mock Start-Transcript { }
    Mock Stop-Transcript { }
    Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
    Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\watchdog-test\python.exe' }) }
    Mock Get-Counter { [pscustomobject]@{ CounterSamples = @() } }
    Mock Stop-Process { }
    Mock Start-Sleep {
      $global:WatchdogLoopTestState.SleepCount++
      if ($global:WatchdogLoopTestState.SleepCount -ge 4) {
        New-Item -ItemType File -Path $global:WatchdogLoopTestState.Paths.Stop -Force | Out-Null
      }
    }
    & $script:wdLoopScript -ConfigPath $cfgPath
    $global:WatchdogLoopTestState.SleepCount | Should -Be 4
    Should -Invoke Stop-Process -Times 0 -Exactly
    @(Get-Content $script:wdPaths.Csv).Count | Should -Be 5
    $log = Get-Content $script:wdPaths.Kill -Raw
    $log | Should -Match 'kill skipped: no consent'
    $log | Should -Match 'BREACH WITH NO KILLABLE TARGET'
    $log | Should -Match 'watchdog stopped \(clean, STOP file\)'
    Test-Path $script:wdPaths.Dead | Should -BeFalse
  }

  It 'kills guarded targets when -AllowKill flag is forwarded even with AllowKill = $false in config' {
    $cfgPath = New-WatchdogTestConfig -Root $script:wdRoot -AllowKill $false
    Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
    Mock Start-Transcript { }
    Mock Stop-Transcript { }
    Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
    Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\watchdog-test\python.exe' }) }
    Mock Get-Counter { [pscustomobject]@{ CounterSamples = @() } }
    Mock Stop-Process { }
    Mock Start-Sleep {
      $global:WatchdogLoopTestState.SleepCount++
      if ($global:WatchdogLoopTestState.SleepCount -ge 3) {
        New-Item -ItemType File -Path $global:WatchdogLoopTestState.Paths.Stop -Force | Out-Null
      }
    }
    & $script:wdLoopScript -ConfigPath $cfgPath -AllowKill
    Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4242 }
    (Get-Content $script:wdPaths.Kill -Raw) | Should -Match 'killed win python PID\(s\): 4242'
  }

  It 'kills guarded targets when AllowKill = $true in config without -AllowKill flag' {
    $cfgPath = New-WatchdogTestConfig -Root $script:wdRoot -AllowKill $true
    Mock Invoke-WatchdogGpuProbe { @('60, 300.0, 31500') }
    Mock Start-Transcript { }
    Mock Stop-Transcript { }
    Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
    Mock Get-Process { @([pscustomobject]@{ Id = 4242; Path = 'C:\watchdog-test\python.exe' }) }
    Mock Get-Counter { [pscustomobject]@{ CounterSamples = @() } }
    Mock Stop-Process { }
    Mock Start-Sleep {
      $global:WatchdogLoopTestState.SleepCount++
      if ($global:WatchdogLoopTestState.SleepCount -ge 3) {
        New-Item -ItemType File -Path $global:WatchdogLoopTestState.Paths.Stop -Force | Out-Null
      }
    }
    & $script:wdLoopScript -ConfigPath $cfgPath
    Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4242 }
    (Get-Content $script:wdPaths.Kill -Raw) | Should -Match 'killed win python PID\(s\): 4242'
  }
}
