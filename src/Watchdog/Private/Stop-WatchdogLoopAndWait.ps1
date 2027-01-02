function Stop-WatchdogLoopAndWait {
  param(
    [Parameter(Mandatory)]$Paths,
    [Parameter(Mandatory)][int]$StaleSec,
    [int]$StopWaitSec = 30,
    [string]$TimeoutMessage = "the running watchdog did not stop within ${StopWaitSec}s (heartbeat still fresh).",
    [string]$TimeoutHint = 'Refusing to lie about a stop. Do not launch a second loop. Inspect _watchdog_console.log.'
  )
  $hb = Get-WatchdogHeartbeatState -Path $Paths.Heartbeat -StaleSec $StaleSec
  if ($hb.State -ne 'RUNNING') {
    return [pscustomobject]@{
      Kind         = 'StopResult'
      InitialState = $hb.State
      Heartbeat    = $hb
      Stopped      = $false
      Messages     = @()
    }
  }
  $messages = @("watchdog is alive (heartbeat $([math]::Round($hb.AgeSec))s old) — requesting stop via sentinel...")
  New-Item -Path $Paths.Stop -ItemType File -Force | Out-Null
  $deadline = (Get-Date).AddSeconds($StopWaitSec)
  while ((Get-Date) -lt $deadline) {
    $a = Get-WatchdogHeartbeatState -Path $Paths.Heartbeat -StaleSec $StaleSec
    if ($a.State -ne 'RUNNING') { break }
    Start-Sleep -Milliseconds 500
  }
  $a = Get-WatchdogHeartbeatState -Path $Paths.Heartbeat -StaleSec $StaleSec
  if ($a.State -eq 'RUNNING') {
    return New-WatchdogError -Code 'STATE_STOP_TIMEOUT' -Message $TimeoutMessage -Hint $TimeoutHint -Retryable $true -ExitCode 4
  }
  $messages += 'old watchdog stopped.'
  return [pscustomobject]@{
    Kind         = 'StopResult'
    InitialState = 'RUNNING'
    Heartbeat    = $a
    Stopped      = $true
    Messages     = $messages
  }
}
