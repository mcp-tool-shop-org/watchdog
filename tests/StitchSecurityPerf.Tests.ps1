BeforeAll {
  . (Join-Path $PSScriptRoot 'Helpers.ps1')
  Import-Module (Join-Path $script:WatchdogModule 'Watchdog.psd1') -Force
}

Describe 'Stitch security: Unicode quote and control-character hardening (9e5565b3)' {
  It 'rejects Unicode quote characters and control characters in Root and Targets without echoing raw input' {
    $root = Get-WatchdogTestDir ('sec-cfg-' + [guid]::NewGuid().ToString('N'))
    $cfgPath = New-WatchdogTestConfig -Root $root
    $badValues = @(
      @{ Label = 'U+2018'; Ch = [string][char]0x2018 }
      @{ Label = 'U+2019'; Ch = [string][char]0x2019 }
      @{ Label = 'U+201A'; Ch = [string][char]0x201A }
      @{ Label = 'U+201B'; Ch = [string][char]0x201B }
      @{ Label = 'U+201C'; Ch = [string][char]0x201C }
      @{ Label = 'U+201D'; Ch = [string][char]0x201D }
      @{ Label = 'U+201E'; Ch = [string][char]0x201E }
      @{ Label = 'U+201F'; Ch = [string][char]0x201F }
      @{ Label = 'ASCII double-quote'; Ch = '"' }
      @{ Label = 'LF'; Ch = "`n" }
      @{ Label = 'CR'; Ch = "`r" }
      @{ Label = 'TAB'; Ch = "`t" }
    )
    foreach ($case in $badValues) {
      $badRoot = "C:\watchdog-test\evil$($case.Ch); Write-Output PWNED #"
      $r1 = Resolve-WatchdogConfig -Path $cfgPath -Override @{ Root = $badRoot }
      $r1.Kind | Should -Be 'Error' -Because "Root with $($case.Label) must be rejected"
      $r1.code | Should -Be 'CONFIG_INVALID'
      $r1.message | Should -Match "Config field 'Root'"
      $r1.message | Should -Not -Match 'PWNED'

      $badTarget = "C:\watchdog-test\py$($case.Ch).exe"
      $r2 = Resolve-WatchdogConfig -Path $cfgPath -Override @{ Targets = @($badTarget) }
      $r2.Kind | Should -Be 'Error' -Because "Targets with $($case.Label) must be rejected"
      $r2.code | Should -Be 'CONFIG_INVALID'
      $r2.message | Should -Match "Config field 'Targets'"
      $r2.message | Should -Not -Match ([regex]::Escape($case.Ch))
    }
  }

  It 'rejects Unicode quote characters and control characters in ConfigPath' {
    foreach ($cp in @(0x2018, 0x2019, 0x201A, 0x201B, 0x201C, 0x201D, 0x201E, 0x201F)) {
      $ch = [string][char]$cp
      $badCfg = "C:\watchdog-test\o${ch}brien\watchdog.config.psd1"
      $r = Resolve-WatchdogConfig -Path $badCfg
      $r.Kind | Should -Be 'Error'
      $r.code | Should -Be 'CONFIG_INVALID'
      $r.message | Should -Match "Config field 'ConfigPath'"
    }
    $rNl = Resolve-WatchdogConfig -Path "C:\watchdog-test\bad`npath\config.psd1"
    $rNl.code | Should -Be 'CONFIG_INVALID'
    $rNl.message | Should -Match "Config field 'ConfigPath'"
    $rNull = Resolve-WatchdogConfig -Path "C:\watchdog-test\bad`0path\config.psd1"
    $rNull.code | Should -Be 'CONFIG_INVALID'
  }

  It 'escapes ASCII and all Unicode single-quote delimiters in ConvertTo-WatchdogPsSingleQuoted without allowing AST breakout' {
    InModuleScope Watchdog {
      ConvertTo-WatchdogPsSingleQuoted $null | Should -Be ''
      foreach ($cp in @(0x0027, 0x2018, 0x2019, 0x201A, 0x201B)) {
        $q = [string][char]$cp
        $payload = "C:\watchdog-test\a${q}; Start-Process calc #"
        $escaped = ConvertTo-WatchdogPsSingleQuoted $payload
        $cmd = "Import-Module -Force 'C:\mod\Watchdog.psd1'; Invoke-WatchdogPoll -ConfigPath '$escaped' -RegistrationToken '0123456789abcdef0123456789abcdef'"
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0 -Because "U+$('{0:X4}' -f $cp) escaped command must parse cleanly"
        $ast.EndBlock.Statements.Count | Should -Be 2 -Because "U+$('{0:X4}' -f $cp) must not inject extra statements"
        $argVal = $ast.EndBlock.Statements[1].PipelineElements[0].CommandElements[2].Value
        $argVal | Should -BeExactly $payload
      }
      { ConvertTo-WatchdogPsSingleQuoted "C:\a`"b\c.psd1" } | Should -Throw '*control characters or double quotes*'
      { ConvertTo-WatchdogPsSingleQuoted "C:\a`nb\c.psd1" } | Should -Throw '*control characters or double quotes*'
      { ConvertTo-WatchdogPsSingleQuoted "C:\a`0b\c.psd1" } | Should -Throw '*control characters or double quotes*'
    }
  }

  It 'prevents Unicode single-quote command injection in Register-WatchdogPoll even if Resolve-WatchdogConfig is bypassed' {
    $root = Get-WatchdogTestDir ('sec-reg-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    InModuleScope Watchdog -Parameters @{ Root = $root } {
      param($Root)
      $injectedCfg = "C:\watchdog-test\x$([char]0x2019); Remove-Item C:\nope -Force #"
      Mock Resolve-WatchdogConfig {
        [pscustomobject]@{
          Kind            = 'Config'
          ConfigPath      = $injectedCfg
          Root            = $Root
          PollIntervalSec = 60
          WslCacheRelease = $false
        }
      }
      Mock Resolve-WatchdogPwshPath { 'C:\Program Files\PowerShell\7\pwsh.exe' }
      Mock New-ScheduledTaskAction { $script:secExec = $Execute; $script:secArg = $Argument; 'action' }
      Mock New-ScheduledTaskTrigger { 'trigger' }
      Mock New-ScheduledTaskSettingsSet { 'settings' }
      Mock New-ScheduledTaskPrincipal { 'principal' }
      Mock Register-ScheduledTask { } -RemoveParameterType 'Action', 'Trigger', 'Settings', 'Principal'
      Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = 'MCPToolShop.Watchdog.Poll'; Actions = @([pscustomobject]@{ Execute = $script:secExec; Arguments = $script:secArg }) } }
      Mock Invoke-WatchdogPollTaskProbe { [pscustomobject]@{ State = 'RUNNING'; Exit = 0; LastTaskResult = 0 } }

      [void](Register-WatchdogPoll -ConfigPath 'C:\watchdog-test\ignored.psd1')
      $script:secArg | Should -Match '-Command "(.*)"$'
      $innerCmd = [regex]::Match($script:secArg, '-Command "(.*)"$').Groups[1].Value
      $tokens = $null
      $errors = $null
      $ast = [System.Management.Automation.Language.Parser]::ParseInput($innerCmd, [ref]$tokens, [ref]$errors)
      $errors.Count | Should -Be 0
      $ast.EndBlock.Statements.Count | Should -Be 2
      $ast.EndBlock.Statements[1].PipelineElements[0].CommandElements[2].Value | Should -BeExactly $injectedCfg
    }
  }

  It 'rejects unsafe characters in the resolved pwsh path inside Register-WatchdogPoll' {
    $root = Get-WatchdogTestDir ('sec-pwsh-' + [guid]::NewGuid().ToString('N'))
    $cfgPath = New-WatchdogTestConfig -Root $root
    InModuleScope Watchdog -Parameters @{ Cfg = $cfgPath } {
      param($Cfg)
      Mock Resolve-WatchdogPwshPath { "C:\pwsh`"bad\pwsh.exe" }
      Mock Register-ScheduledTask { } -RemoveParameterType 'Action', 'Trigger', 'Settings', 'Principal'
      { Register-WatchdogPoll -ConfigPath $Cfg } | Should -Throw '*Resolved pwsh path contains control characters or quote characters*'
      Should -Invoke Register-ScheduledTask -Times 0 -Exactly
    }
  }
}

Describe 'Stitch perf: non-blocking VRAM holder attribution (5942d63e)' {
  BeforeEach {
    $script:perfRoot = Get-WatchdogTestDir ('perf-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:perfRoot -Force | Out-Null
  }

  AfterEach {
    InModuleScope Watchdog {
      Remove-Item function:script:nvidia-smi -ErrorAction SilentlyContinue
    }
  }

  It 'calls Get-VramHolders 0 times on a RAM-only breach' {
    InModuleScope Watchdog -Parameters @{ Root = $script:perfRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:samples = 0
      Mock Invoke-WatchdogGpuProbe { @('50, 120.0, 4000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 3355443 } }
      Mock Get-Process { @([pscustomobject]@{ Id = 1111; Path = 'C:\t\python.exe' }) }
      Mock Get-VramHolders { throw 'Get-VramHolders must not run on RAM-only breach' }
      Mock Stop-Process { }
      Mock Start-Sleep {
        $script:samples++
        if ($script:samples -ge 3) { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Get-VramHolders -Times 0 -Exactly
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 1111 }
      $log = Get-Content -LiteralPath $script:T.Kill -Raw
      $log | Should -Match 'ABORT — RAM 95%>=90% — killed win python PID\(s\): 1111'
      $log | Should -Match 'KILL RAM 95%>=90%'
    }
  }

  It 'calls Get-VramHolders 0 times on a temperature-only breach' {
    InModuleScope Watchdog -Parameters @{ Root = $script:perfRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:samples = 0
      Mock Invoke-WatchdogGpuProbe { @('92, 300.0, 8000') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @([pscustomobject]@{ Id = 2222; Path = 'C:\t\python.exe' }) }
      Mock Get-VramHolders { throw 'Get-VramHolders must not run on TEMP-only breach' }
      Mock Stop-Process { }
      Mock Start-Sleep {
        $script:samples++
        if ($script:samples -ge 3) { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg
      Should -Invoke Get-VramHolders -Times 0 -Exactly
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 2222 }
      $log = Get-Content -LiteralPath $script:T.Kill -Raw
      $log | Should -Match 'ABORT — TEMP 92C>=87C — killed win python PID\(s\): 2222'
    }
  }

  It 'terminates guarded processes before Get-VramHolders runs on a 3-sample VRAM breach and skips scans on WARN samples' {
    InModuleScope Watchdog -Parameters @{ Root = $script:perfRoot } {
      param($Root)
      $script:T = Get-WatchdogPaths -Root $Root
      $script:events = [System.Collections.Generic.List[string]]::new()
      $script:samples = 0
      $script:stopElapsedMs = -1
      $script:scanElapsedMs = -1
      $script:sw = [System.Diagnostics.Stopwatch]::StartNew()
      Mock Invoke-WatchdogGpuProbe { @('65, 320.0, 31500') }
      Mock Get-CimInstance { [pscustomobject]@{ TotalVisibleMemorySize = 67108864; FreePhysicalMemory = 33554432 } }
      Mock Get-Process { @([pscustomobject]@{ Id = 3333; Path = 'C:\t\python.exe' }) }
      Mock Stop-Process {
        $script:stopElapsedMs = $script:sw.ElapsedMilliseconds
        $script:events.Add('Stop-Process')
      }
      Mock Get-VramHolders {
        $script:events.Add('Get-VramHolders-start')
        [System.Threading.Thread]::Sleep(350)
        $script:scanElapsedMs = $script:sw.ElapsedMilliseconds
        $script:events.Add('Get-VramHolders-end')
        'holders: python(pid 3333)=31500MiB'
      }
      Mock Start-Sleep {
        $script:samples++
        if ($script:samples -ge 3) { New-Item -ItemType File -Path $script:T.Stop -Force | Out-Null }
      }
      $cfg = [pscustomobject]@{ Root = $Root; Targets = @('C:\t\python.exe'); IntervalSec = 2; RamKillPct = 90; VramKillMiB = 31200; TempKillC = 87; BreachSamples = 3; AllowKill = $true; WslDistro = 'Ubuntu'; WslKillPattern = '' }
      Invoke-WatchdogLoop -Config $cfg

      # Call order: emergency termination FIRST, diagnostic holder scan AFTER.
      ($script:events -join ',') | Should -Be 'Stop-Process,Get-VramHolders-start,Get-VramHolders-end'
      Should -Invoke Get-VramHolders -Times 1 -Exactly
      Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 3333 }
      # Stop-Process fired before the 350 ms Get-VramHolders scan completed.
      ($script:scanElapsedMs - $script:stopElapsedMs) | Should -BeGreaterOrEqual 300
      $log = Get-Content -LiteralPath $script:T.Kill -Raw
      $log | Should -Match 'WARN\(1/3\) VRAM 31500MiB>=31200'
      $log | Should -Match 'WARN\(2/3\) VRAM 31500MiB>=31200'
      $log | Should -Match 'ABORT — VRAM 31500MiB>=31200 — killed win python PID\(s\): 3333'
      $log | Should -Match 'KILL VRAM 31500MiB>=31200 — holders: python\(pid 3333\)=31500MiB'
      Test-Path -LiteralPath $script:T.Trip | Should -BeTrue
    }
  }
}
