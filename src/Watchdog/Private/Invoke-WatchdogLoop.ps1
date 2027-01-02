# OVERWATCH WATCHDOG — mimics the WSL2 guardian: it ACTS, not just logs. Samples system RAM / VRAM / GPU temp and,
# if any HARD ceiling is breached for $BreachSamples consecutive samples, KILLS the guarded AI interpreters (and only
# those — never other python) plus any matching WSL training process, to ABORT the run before it pages the host or
# overheats. Logs every sample to _watchdog_log.csv; writes _watchdog_KILL.log + the _watchdog_TRIPPED sentinel on an
# abort. Stop cleanly: create _watchdog_STOP. Thresholds sit far above normal operation (RAM ~66%, VRAM ~20 GB, 74 C)
# so normal runs never trip it.
#
# Liveness contract:
#   _watchdog_HEARTBEAT — rewritten every sample; age > ~3x interval means the loop is dead or the process was
#                          hard-killed. THIS is how you tell a frozen CSV from a healthy idle.
#   _watchdog_DEAD      — written if the loop exits any way other than the STOP file (terminating error, Ctrl+C).
#                          Cleared on next launch. A hard process kill can't write it — heartbeat age covers that.
#                          The external poller (Invoke-WatchdogPoll) writes this when the heartbeat goes stale, which
#                          is the 2026-08-20 hole: a hard death left nothing and nobody asked.
#   _watchdog_NO_TARGET — written when an ABORT kills nothing (no guarded PID matched, WSL skipped or no match).
#                          A breach with no killable target is the protection GAP, not the mechanism working:
#                          2026-08-04 09:12–09:17 logged 153 ABORTs with VRAM pinned at 31.9 GB, zero kills,
#                          and never named the holder. Cleared on next launch.
# Sample errors (nvidia-smi hiccups, multi-line output, driver resets) are logged to the KILL log AND as a
# state=sample_error row in the CSV; they never kill the loop.
function Write-LoopHeartbeat {
  # A locked heartbeat must not kill the loop. status/Get-Content racing this
  # write is how we got five silent deaths in one sitting (2026-08-25).
  # Stage the timestamp in a sibling temp file and replace via File::Move so
  # concurrent readers never observe an in-place 0-byte truncation.
  param(
    [Parameter(Mandatory)][string]$HeartbeatPath,
    [Parameter(Mandatory)][string]$KillLogPath
  )
  $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HeartbeatPath)
  $tmp = "$full.tmp.$PID"
  $hbOk = $false
  $hbErr = ''
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
      Get-WatchdogTimestamp | Set-Content -LiteralPath $tmp -ErrorAction Stop
      [System.IO.File]::Move($tmp, $full, $true)
      $hbOk = $true
      break
    } catch {
      $ex = if ($_.Exception -is [System.Management.Automation.MethodInvocationException] -and $_.Exception.InnerException) {
        $_.Exception.InnerException
      } else {
        $_.Exception
      }
      $hbErr = ($ex.Message -split "`r?`n")[0].Trim()
      Start-Sleep -Milliseconds 40
    } finally {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
  }
  if (-not $hbOk) {
    "$(Get-WatchdogTimestamp)  heartbeat write skipped ($hbErr) — loop continues" | Add-Content -LiteralPath $KillLogPath
  }
}

function Get-WatchdogTargetProcesses {
  param(
    [string[]]$Targets
  )
  if (-not $Targets -or $Targets.Count -eq 0) { return @() }
  $normalizedTargets = @($Targets | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
  $targetNames = @(
    $normalizedTargets |
      ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_) } |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
      Select-Object -Unique
  )
  if ($targetNames.Count -eq 0) { return @() }
  $procs = @(Get-Process -Name $targetNames -ErrorAction SilentlyContinue)
  $matched = foreach ($p in $procs) {
    if (-not $p.Path) { continue }
    $fullPath = try { [System.IO.Path]::GetFullPath($p.Path) } catch { $p.Path }
    if ($normalizedTargets -contains $fullPath) {
      [pscustomobject]@{
        Id   = [int]$p.Id
        Path = $fullPath
        Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
      }
    }
  }
  return @($matched)
}

function Invoke-WatchdogLoop {
  param(
    [Parameter(Mandatory)]$Config,
    [switch]$AllowKill
  )
  $ErrorActionPreference = 'Continue'
  $root = $Config.Root
  $targets = @($Config.Targets)
  $IntervalSec = [int]$Config.IntervalSec
  $RamKillPct = [int]$Config.RamKillPct
  $VramKillMiB = [int]$Config.VramKillMiB
  $TempKillC = [int]$Config.TempKillC
  $BreachSamples = [int]$Config.BreachSamples
  $WslDistro = [string]$Config.WslDistro
  $WslKillPattern = [string]$Config.WslKillPattern
  $canKill = [bool]$AllowKill -or ($Config.AllowKill -is [bool] -and $Config.AllowKill)
  $staleSec = if ($Config.PSObject.Properties['StaleSec'] -and $Config.StaleSec -gt 0) { [int]$Config.StaleSec } else { 15 }
  $gpuTimeoutSec = [math]::Min(5, [math]::Max(1, [int][math]::Floor($staleSec / 3)))

  $paths = Get-WatchdogPaths -Root $root
  if (-not (Test-Path $root)) {
    New-Item -ItemType Directory -Path $root -Force | Out-Null
  }

  $venvPy = ($targets -join ' ; ')
  $csv = $paths.Csv
  $kill = $paths.Kill
  $trip = $paths.Trip
  $stop = $paths.Stop
  $hb = $paths.Heartbeat
  $dead = $paths.Dead
  $noTarget = $paths.NoTarget

  $totalRamMB = [int]((Get-CimInstance -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize -OperationTimeoutSec ([uint32]$gpuTimeoutSec)).TotalVisibleMemorySize / 1024)
  Remove-Item -LiteralPath $stop, $trip, $dead, $hb, $noTarget -EA SilentlyContinue

  $tsUp = Get-WatchdogTimestamp
  $null = Initialize-WatchdogCsv -Path $csv -Timestamp $tsUp
  "$tsUp  watchdog up: interval ${IntervalSec}s | kill@ RAM ${RamKillPct}% / VRAM ${VramKillMiB}MiB / temp ${TempKillC}C / x${BreachSamples} | venv=$venvPy | wsl=$WslDistro pkill -f '$WslKillPattern'" | Add-Content -LiteralPath $kill

  $breach = 0
  $exitReason = $null
  try {
    while (-not (Test-Path -LiteralPath $stop)) {
      $sampleSw = [System.Diagnostics.Stopwatch]::StartNew()
      Write-LoopHeartbeat -HeartbeatPath $hb -KillLogPath $kill
      try {
        $g = Parse-GpuSample (Invoke-WatchdogGpuProbe -Query @('temperature.gpu', 'power.draw', 'memory.used') -TimeoutSec $gpuTimeoutSec)
        $temp = $g.Temp; $pwr = $g.Power; $vram = $g.Vram
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -Property FreePhysicalMemory -OperationTimeoutSec ([uint32]$gpuTimeoutSec)
        $ramUsedMB = $totalRamMB - [int]($os.FreePhysicalMemory / 1024); $ramPct = [int](100 * $ramUsedMB / $totalRamMB)
        $matchedTargets = @(Get-WatchdogTargetProcesses -Targets $targets)
        $pids = @($matchedTargets | ForEach-Object { $_.Id })
        $reasons = @()
        $vramBreached = ($vram -ge $VramKillMiB)
        if ($ramPct -ge $RamKillPct) { $reasons += "RAM ${ramPct}%>=${RamKillPct}%" }
        if ($vramBreached) { $reasons += "VRAM ${vram}MiB>=${VramKillMiB}" }
        if ($temp -ge $TempKillC) { $reasons += "TEMP ${temp}C>=${TempKillC}C" }
        $step = Update-WatchdogBreach -Count $breach -Reasons $reasons -BreachSamples $BreachSamples
        $breach = $step.Count
        $state = $step.State
        if ($reasons.Count -gt 0) {
          $ts = Get-WatchdogTimestamp
          if ($step.ShouldAbort) {
            $acts = @(); $killedAny = $false
            if (-not $canKill) {
              $acts += 'kill skipped: no consent'
            } else {
              if ($matchedTargets.Count -gt 0) {
                $killedPids = [System.Collections.Generic.List[int]]::new()
                $killedNames = [System.Collections.Generic.List[string]]::new()
                $failedKills = [System.Collections.Generic.List[string]]::new()
                foreach ($proc in $matchedTargets) {
                  try {
                    Stop-Process -Id $proc.Id -Force -ErrorAction Stop
                    $killedPids.Add([int]$proc.Id)
                    $killedNames.Add([string]$proc.Name)
                  } catch {
                    $killErr = ($_.Exception.Message -split "`r?`n")[0].Trim()
                    $failedKills.Add("PID $($proc.Id) ($killErr)")
                  }
                }
                if ($killedPids.Count -gt 0) {
                  $hasNonPython = @($killedNames | Where-Object { $_ -ine 'python' }).Count -gt 0
                  $label = if ($hasNonPython) { 'win target' } else { 'win python' }
                  $acts += "killed $label PID(s): $($killedPids -join ',')"
                  $killedAny = $true
                }
                if ($failedKills.Count -gt 0) {
                  $acts += "failed to kill win PID(s): $($failedKills -join '; ')"
                }
              }
              if ($WslKillPattern) {
                # Refresh heartbeat around each short-timeout WSL step (4s+drains, 5s+drains) so aborting stays under StaleSec.
                Write-LoopHeartbeat -HeartbeatPath $hb -KillLogPath $kill
                # only if the distro is already up — a cold VM start would allocate RAM mid-emergency
                $distroUp = $false
                $distroSkip = $null
                try {
                  $distroUp = [bool](Test-WslDistroRunning -Distro $WslDistro -TimeoutSec 4 -StreamDrainMs 1000)
                  if (-not $distroUp) { $distroSkip = 'wsl distro not running, skipped' }
                } catch {
                  $checkMsg = ($_.Exception.Message -split "`r?`n")[0].Trim()
                  $distroSkip = "wsl distro check failed ($checkMsg), skipped"
                }
                Write-LoopHeartbeat -HeartbeatPath $hb -KillLogPath $kill
                if ($distroUp) {
                  try {
                    $wslRes = Invoke-ProcessWithTimeout -FileName 'wsl.exe' -ArgumentList @('-d', $WslDistro, '--exec', 'pkill', '-9', '-f', '--', $WslKillPattern) -TimeoutSec 5 -StreamDrainMs 1000 -PassThru
                    $wslExit = $wslRes.ExitCode
                    $acts += "wsl pkill exit=$wslExit (0=killed,1=no match)"
                    if ($wslExit -eq 0) { $killedAny = $true }
                  } catch {
                    if ($_.Exception.Message -like '*timed out*') {
                      $acts += 'wsl pkill timed out'
                    } else {
                      $pkillMsg = ($_.Exception.Message -split "`r?`n")[0].Trim()
                      $acts += "wsl pkill failed ($pkillMsg)"
                    }
                  }
                  Write-LoopHeartbeat -HeartbeatPath $hb -KillLogPath $kill
                } else {
                  $acts += $distroSkip
                }
              }
              if ($acts.Count -eq 0) { $acts += 'no targets found' }
            }
            if ($killedAny) {
              "$ts  ABORT — $($reasons -join '; ') — $($acts -join ' | ')" | Add-Content -LiteralPath $kill
            } else {
              # zero kills must not read as the mechanism working — say so, and leave a distinct sentinel
              "$ts  ABORT — BREACH WITH NO KILLABLE TARGET — $($reasons -join '; ') — $($acts -join ' | ')" | Add-Content -LiteralPath $kill
              "$ts $($reasons -join '; ') — no killable target — $($acts -join ' | ')" | Set-Content -LiteralPath $noTarget
            }
            "$ts $($reasons -join '; ') $($acts -join ' | ')" | Set-Content -LiteralPath $trip
            $breach = 0
            # Attribute VRAM holders only when VRAM itself breached and AFTER emergency termination, so the
            # ~1.3s GPU counter scan never delays stopping guarded processes or runs on RAM/temp-only breaches.
            if ($vramBreached) {
              "$ts  $state $($reasons -join '; ') — $(Get-VramHolders)" | Add-Content -LiteralPath $kill
            } else {
              "$ts  $state $($reasons -join '; ')" | Add-Content -LiteralPath $kill
            }
          } else {
            "$ts  $state $($reasons -join '; ')" | Add-Content -LiteralPath $kill
          }
        }
        "$(Get-WatchdogTimestamp),$temp,$pwr,$vram,$ramPct,$([math]::Round($ramUsedMB/1024,1)),$($pids -join '|'),$state" | Add-Content -LiteralPath $csv
      } catch {
        $msg = ($_.Exception.Message -split "`r?`n")[0]
        "$(Get-WatchdogTimestamp)  watchdog sample error: $msg" | Add-Content -LiteralPath $kill
        "$(Get-WatchdogTimestamp),,,,,,,sample_error" | Add-Content -LiteralPath $csv
      }
      $sleepMs = [int][math]::Max(0, [math]::Round(($IntervalSec * 1000) - $sampleSw.Elapsed.TotalMilliseconds))
      Start-Sleep -Milliseconds $sleepMs
    }
    $exitReason = 'stop-file'
  } catch {
    $exitReason = "loop died: $(($_.Exception.Message -split "`r?`n")[0])"
  } finally {
    $ts = Get-WatchdogTimestamp
    if ($exitReason -eq 'stop-file') {
      "$ts  watchdog stopped (clean, STOP file)" | Add-Content -LiteralPath $kill
      Remove-Item -LiteralPath $hb -EA SilentlyContinue
    } else {
      $why = if ($exitReason) { $exitReason } else { 'loop exited without STOP file (Ctrl+C or terminating error)' }
      "$ts  $why" | Set-Content -LiteralPath $dead
      "$ts  watchdog DEAD — $why" | Add-Content -LiteralPath $kill
    }
  }
}
