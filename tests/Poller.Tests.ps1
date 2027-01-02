BeforeAll {
  . (Join-Path $PSScriptRoot 'Helpers.ps1')
  Import-Module (Join-Path $script:WatchdogModule 'Watchdog.psd1') -Force
}

Describe 'Invoke-WatchdogPoll (W-03)' {
  It 'writes _watchdog_DEAD from the outside when the heartbeat is stale' {
    $root = Get-WatchdogTestDir 'poll-stale'
    $cfgPath = New-WatchdogTestConfig -Root $root
    $paths = Get-WatchdogPaths -Root $root
    [DateTimeOffset]::UtcNow.AddMinutes(-9).ToString('yyyy-MM-ddTHH:mm:ss.fffZ') | Set-Content $paths.Heartbeat
    'console died here' | Set-Content $paths.Console
    $hb = Invoke-WatchdogPoll -ConfigPath $cfgPath
    $hb.State | Should -Be 'STALE'
    Test-Path $paths.Dead | Should -BeTrue
    (Get-Content $paths.Dead -Raw) | Should -Match 'poller declared STALE'
    (Get-Content $paths.Dead -Raw) | Should -Match 'console died here'
    $LASTEXITCODE | Should -Be 2
  }

  It 'does not overwrite a loop-written DEAD file' {
    $root = Get-WatchdogTestDir 'poll-keep'
    $cfgPath = New-WatchdogTestConfig -Root $root
    $paths = Get-WatchdogPaths -Root $root
    'loop died: something specific' | Set-Content $paths.Dead
    Invoke-WatchdogPoll -ConfigPath $cfgPath
    (Get-Content $paths.Dead -Raw).Trim() | Should -Be 'loop died: something specific'
  }

  It 'is a no-op write when the heartbeat is fresh' {
    $root = Get-WatchdogTestDir 'poll-fresh'
    $cfgPath = New-WatchdogTestConfig -Root $root
    $paths = Get-WatchdogPaths -Root $root
    Get-WatchdogTimestamp | Set-Content $paths.Heartbeat
    Invoke-WatchdogPoll -ConfigPath $cfgPath
    Test-Path $paths.Dead | Should -BeFalse
    $LASTEXITCODE | Should -Be 0
  }

  It 'creates a missing Root containing brackets and uses literal paths for poll logs and sentinels' {
    $parent = Get-WatchdogTestDir ('poll-brackets-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    $bracketRoot = Join-Path $parent 'slot[1]'
    $cfgPath = Join-Path $parent 'watchdog.config.psd1'
    @"
@{
  Root = '$($bracketRoot.Replace('\', '\\'))'
  Targets = @('C:\watchdog-test\python.exe')
  VramKillMiB = 31200
  RamKillPct = 90
  TempKillC = 87
}
"@ | Set-Content -LiteralPath $cfgPath
    Test-Path -LiteralPath $bracketRoot | Should -BeFalse

    $hb = Invoke-WatchdogPoll -ConfigPath $cfgPath
    $hb.State | Should -Be 'NOT_RUNNING'
    $LASTEXITCODE | Should -Be 1
    $paths = Get-WatchdogPaths -Root $bracketRoot
    Test-Path -LiteralPath $bracketRoot -PathType Container | Should -BeTrue
    Test-Path -LiteralPath $paths.Dead | Should -BeTrue
    Test-Path -LiteralPath $paths.Kill | Should -BeTrue
    Test-Path -LiteralPath $paths.PollStamp | Should -BeTrue

    'console bracket line' | Set-Content -LiteralPath $paths.Console
    'crash bracket line' | Set-Content -LiteralPath $paths.Crash
    Remove-Item -LiteralPath $paths.Dead -Force
    [void](Invoke-WatchdogPoll -ConfigPath $cfgPath)
    (Get-Content -LiteralPath $paths.Dead -Raw) | Should -Match 'crash: crash bracket line ; console: console bracket line'
    @(Get-Content -LiteralPath $paths.Kill).Count | Should -Be 2
  }

  It 'returns a structured error naming Root when Root cannot be created' {
    $dir = Get-WatchdogTestDir ('poll-badroot-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $fileRoot = Join-Path $dir 'not-a-dir'
    'occupied' | Set-Content -LiteralPath $fileRoot
    $cfgPath = Join-Path $dir 'watchdog.config.psd1'
    @"
@{
  Root = '$($fileRoot.Replace('\', '\\'))'
  Targets = @('C:\watchdog-test\python.exe')
  VramKillMiB = 31200
  RamKillPct = 90
  TempKillC = 87
}
"@ | Set-Content -LiteralPath $cfgPath
    $r = Invoke-WatchdogPoll -ConfigPath $cfgPath 2>$null
    $r.Kind | Should -Be 'Error'
    $r.code | Should -Be 'RUNTIME_ROOT_UNUSABLE'
    $r.message | Should -Match 'Root'
    $r.message | Should -Not -Match 'not-a-dir'
    $r.cause | Should -Be 'System.IO.IOException'
    $LASTEXITCODE | Should -Be 1
  }

  It 'never sees an empty heartbeat while Write-LoopHeartbeat runs concurrently' {
    $root = Get-WatchdogTestDir ('poll-atomic-' + [guid]::NewGuid().ToString('N'))
    $cfgPath = New-WatchdogTestConfig -Root $root
    $paths = Get-WatchdogPaths -Root $root
    Get-WatchdogTimestamp | Set-Content -LiteralPath $paths.Heartbeat

    $writerStarted = [System.Threading.ManualResetEventSlim]::new($false)
    $stopEvent = [System.Threading.ManualResetEventSlim]::new($false)
    $ps = [powershell]::Create()
    $modManifest = Join-Path $script:WatchdogModule 'Watchdog.psd1'
    [void]$ps.AddScript({
      param($ModPath, $HbPath, $KillPath, $Started, $Stop)
      Import-Module -Force $ModPath
      Import-Module Pester -MinimumVersion 5.5.0
      InModuleScope Watchdog -Parameters @{ Hb = $HbPath; Kill = $KillPath; Started = $Started; Stop = $Stop } {
        param($Hb, $Kill, $Started, $Stop)
        $Started.Set()
        while (-not $Stop.IsSet) {
          Write-LoopHeartbeat -HeartbeatPath $Hb -KillLogPath $Kill
        }
      }
    }).AddArgument($modManifest).AddArgument($paths.Heartbeat).AddArgument($paths.Kill).AddArgument($writerStarted).AddArgument($stopEvent)

    $async = $ps.BeginInvoke()
    $polls = 0
    $emptyReads = 0
    $partialReads = 0
    $nonRunningPolls = 0
    try {
      $writerStarted.Wait(5000) | Should -BeTrue
      $deadline = [DateTime]::UtcNow.AddSeconds(3)
      while ($polls -lt 30 -and [DateTime]::UtcNow -lt $deadline) {
        for ($r = 0; $r -lt 25; $r++) {
          try {
            $fs = [System.IO.File]::Open($paths.Heartbeat, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
            try {
              $sr = [System.IO.StreamReader]::new($fs)
              try { $raw = $sr.ReadToEnd() } finally { $sr.Dispose() }
            } finally { $fs.Dispose() }
            $txt = if ($null -eq $raw) { '' } else { $raw.Trim() }
            if ($txt -eq '') {
              $emptyReads++
            } elseif ($txt -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$') {
              $partialReads++
            }
          } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
          }
        }
        $hb = Invoke-WatchdogPoll -ConfigPath $cfgPath
        $polls++
        if ($hb.State -ne 'RUNNING') { $nonRunningPolls++ }
      }
    } finally {
      $stopEvent.Set()
      if ($null -ne $async) {
        [void]$async.AsyncWaitHandle.WaitOne(5000)
        $ps.EndInvoke($async)
      }
      $ps.Dispose()
      $stopEvent.Dispose()
      $writerStarted.Dispose()
    }

    $polls | Should -BeGreaterThan 0
    $emptyReads | Should -Be 0
    $partialReads | Should -Be 0
    $nonRunningPolls | Should -Be 0
    Test-Path -LiteralPath $paths.Dead | Should -BeFalse
    @(Get-ChildItem -LiteralPath $root -Filter '*.tmp.*').Count | Should -Be 0
  }
}

Describe 'Start-Watchdog consent' {
  It 'refuses to start without -AllowKill (the gate that must be able to fire)' {
    $root = Get-WatchdogTestDir 'nokill'
    $cfgPath = New-WatchdogTestConfig -Root $root -AllowKill $false
    Start-Watchdog -ConfigPath $cfgPath
    $LASTEXITCODE | Should -Be 1
    Test-Path (Join-Path $root '_watchdog_HEARTBEAT') | Should -BeFalse
  }
}

Describe 'Get-WatchdogPaths' {
  It 'keeps every artifact under Root (A6)' {
    $root = 'C:\watchdog-state'
    $p = Get-WatchdogPaths -Root $root
    foreach ($leaf in @($p.Csv, $p.Kill, $p.Trip, $p.Stop, $p.Heartbeat, $p.Dead, $p.NoTarget, $p.Console, $p.Crash)) {
      Test-WatchdogPathUnderRoot -Root $root -Path $leaf | Should -BeTrue
    }
    Test-WatchdogPathUnderRoot -Root $root -Path $root | Should -BeTrue
  }

  It 'rejects sibling paths that only share a string prefix with Root' {
    Test-WatchdogPathUnderRoot -Root 'C:\watchdog-state' -Path 'C:\watchdog-state-evil\_watchdog_log.csv' | Should -BeFalse
    Test-WatchdogPathUnderRoot -Root 'C:\watchdog-state\' -Path 'C:\watchdog-state2\file.txt' | Should -BeFalse
  }
}
