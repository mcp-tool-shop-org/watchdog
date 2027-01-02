function Stop-Watchdog {
  <#
  .SYNOPSIS
    Request a clean stop via the STOP sentinel. Never process-matches on '_watchdog'.
  #>
  [CmdletBinding()]
  param(
    [string]$ConfigPath,
    [int]$StopWaitSec = 30
  )
  $cfg = Resolve-WatchdogConfig -Path $ConfigPath
  if (Test-WatchdogError $cfg) {
    Write-WatchdogError -ErrorObject $cfg
    $global:LASTEXITCODE = $cfg.exitCode
    return
  }
  $paths = Get-WatchdogPaths -Root $cfg.Root
  $stopRes = Stop-WatchdogLoopAndWait -Paths $paths -StaleSec $cfg.StaleSec -StopWaitSec $StopWaitSec
  if (Test-WatchdogError $stopRes) {
    Write-WatchdogError -ErrorObject $stopRes
    $global:LASTEXITCODE = $stopRes.exitCode
    return
  }
  foreach ($m in $stopRes.Messages) {
    Write-Output $m
  }
  if (-not $stopRes.Stopped) {
    Write-Output "no live watchdog to stop (state=$($stopRes.InitialState))."
  }
  $global:LASTEXITCODE = 0
}
