function Register-WatchdogPoll {
  <#
  .SYNOPSIS
    Register a CurrentUser scheduled task that polls heartbeat. Detects death; never restarts.
  #>
  [CmdletBinding()]
  param(
    [string]$ConfigPath
  )
  if (-not $IsWindows) {
    $err = New-WatchdogError -Code 'PLATFORM_UNSUPPORTED' -Message 'Scheduled-task poller is Windows-only in v1.' -Hint 'Linux is a later version.' -Retryable $false -ExitCode 1
    Write-WatchdogError -ErrorObject $err
    $global:LASTEXITCODE = 1
    return
  }
  $cfg = Resolve-WatchdogConfig -Path $ConfigPath
  if (Test-WatchdogError $cfg) {
    Write-WatchdogError -ErrorObject $cfg
    $global:LASTEXITCODE = $cfg.exitCode
    return
  }
  # The first poll writes its stamp (and _watchdog_DEAD, when no loop runs yet) under Root, which may not exist before
  # the first Start-Watchdog. Create it before registering anything, and stop here if Root is not a usable folder.
  try {
    [void][IO.Directory]::CreateDirectory([string]$cfg.Root)
  } catch {
    Stop-WatchdogWithError -Code 'RUNTIME_ROOT_UNUSABLE' `
      -Message "Root '$($cfg.Root)' could not be created as a folder, so no poll could write there: $($_.Exception.Message)" `
      -Hint 'Set Root to an existing or creatable writable directory.' `
      -Cause $_.Exception.Message
  }
  if (-not (Test-Path -LiteralPath $cfg.Root -PathType Container)) {
    Stop-WatchdogWithError -Code 'RUNTIME_ROOT_UNUSABLE' `
      -Message "Root '$($cfg.Root)' is not a folder, so no poll could write there." `
      -Hint 'Set Root to a writable directory path.'
  }
  $probeFile = Join-Path $cfg.Root ('_watchdog_write_probe_' + [guid]::NewGuid().ToString('N'))
  try {
    Set-Content -LiteralPath $probeFile -Value '' -NoNewline -ErrorAction Stop
    Remove-Item -LiteralPath $probeFile -Force -ErrorAction Stop
  } catch {
    Stop-WatchdogWithError -Code 'RUNTIME_ROOT_UNUSABLE' `
      -Message "Root is not writable or the probe file could not be removed, so no poll could write there: $($_.Exception.Message)" `
      -Hint 'Check directory permissions on Root.' `
      -Cause $_.Exception.Message
  } finally {
    Remove-Item -LiteralPath $probeFile -Force -ErrorAction SilentlyContinue
  }
  $mod = Join-Path $script:WatchdogModuleRoot 'Watchdog.psd1'
  $interval = [Math]::Max(60, [int]$cfg.PollIntervalSec)
  # A per-registration token in the action: only a stamp that carries it proves that THIS action ran a poll, not a
  # manual poll on the same Root or another registration's run. Hex only, so it needs no quoting.
  $token = [guid]::NewGuid().ToString('N')
  # The absolute pwsh path (a bare 'pwsh' is not found by Task Scheduler for a Store install), started through
  # conhost --headless so no console window flashes on every poll.
  $pwsh = Resolve-WatchdogPwshPath
  if (Test-WatchdogUnsafePathChars $pwsh) {
    Stop-WatchdogWithError -Code 'CONFIG_INVALID' `
      -Message 'Resolved pwsh path contains control characters or quote characters and cannot be safely registered.' `
      -Hint 'Install PowerShell 7 in a standard path without quotes or control characters.'
  }
  $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
  # Single-quoted PowerShell strings: double every PowerShell single-quote delimiter (' and U+2018..U+201B).
  $modQ = ConvertTo-WatchdogPsSingleQuoted $mod
  $cfgQ = ConvertTo-WatchdogPsSingleQuoted ([string]$cfg.ConfigPath)
  $poll = "Import-Module -Force '$modQ'; Invoke-WatchdogPoll -ConfigPath '$cfgQ' -RegistrationToken '$token'"
  $arg = "--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -Command `"$poll`""
  $action = New-ScheduledTaskAction -Execute $conhost -Argument $arg
  # Windows rejects TimeSpan.MaxValue as ISO duration P99999999DT23H59M59S (this build).
  # 10 years is "until we uninstall"; do not print success unless Get-ScheduledTask sees the task.
  $rep = New-TimeSpan -Seconds $interval
  $dur = New-TimeSpan -Days 3650
  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval $rep -RepetitionDuration $dur
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
  $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
  try {
    Register-ScheduledTask -TaskName 'MCPToolShop.Watchdog.Poll' -TaskPath '\' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
  } catch {
    Stop-WatchdogWithError -Code 'RUNTIME_TASK_REGISTER_FAILED' `
      -Message ("Task Scheduler refused to register MCPToolShop.Watchdog.Poll: {0}" -f $_.Exception.Message) `
      -Hint 'A task first registered from an elevated shell can only be replaced from one: run Unregister-WatchdogPoll there once, then register again.' `
      -Cause $_.Exception.Message
  }
  $task = Get-ScheduledTask -TaskName 'MCPToolShop.Watchdog.Poll' -TaskPath '\' -ErrorAction SilentlyContinue
  if (-not $task) {
    Stop-WatchdogWithError -Code 'RUNTIME_TASK_REGISTER_FAILED' `
      -Message 'Register-ScheduledTask returned without creating MCPToolShop.Watchdog.Poll' `
      -Hint 'Verify Task Scheduler service health and permissions.'
  }
  $held = @($task.Actions)[0]
  if ("$($held.Execute)" -ne $conhost -or "$($held.Arguments)" -ne $arg) {
    Stop-WatchdogWithError -Code 'RUNTIME_TASK_REGISTER_FAILED' `
      -Message "MCPToolShop.Watchdog.Poll exists but still holds an older action ($($held.Execute)); it was not replaced." `
      -Hint 'Run Unregister-WatchdogPoll from an elevated shell, then register again.'
  }
  # Run it once now and require proof that this action ran a poll (a fresh stamp under Root carrying this
  # registration's token), so a task that can never start is an error here, not a silent gap.
  $paths = Get-WatchdogPaths -Root $cfg.Root
  $first = Invoke-WatchdogPollTaskProbe -TaskName 'MCPToolShop.Watchdog.Poll' -StampPath $paths.PollStamp -Token $token -TimeoutSec 60
  $wsl = if ($cfg.WslCacheRelease) { '; WslCacheRelease is on, so each poll may also drop the WSL page cache' } else { '' }
  Write-Output "registered scheduled task MCPToolShop.Watchdog.Poll every ${interval}s (detects death, never kills or restarts$wsl); its first run polled and saw $($first.State)."
}

function Unregister-WatchdogPoll {
  <#
  .SYNOPSIS
    Remove the CurrentUser heartbeat poll scheduled task.
  #>
  [CmdletBinding()]
  param()
  $existing = $null
  try {
    $existing = Get-ScheduledTask -TaskName 'MCPToolShop.Watchdog.Poll' -TaskPath '\' -ErrorAction Stop
  } catch {
    $rec = if ($_.Exception -is [System.Management.Automation.ActionPreferenceStopException] -and $_.Exception.ErrorRecord) { $_.Exception.ErrorRecord } else { $_ }
    $isNotFound = $rec.CategoryInfo.Category -eq [System.Management.Automation.ErrorCategory]::ObjectNotFound -or
                  $rec.FullyQualifiedErrorId -like 'CmdletizationQuery_NotFound*'
    if (-not $isNotFound) {
      $msg = $rec.Exception.Message
      Stop-WatchdogWithError -Code 'RUNTIME_TASK_QUERY_FAILED' `
        -Message ("Task Scheduler refused to query MCPToolShop.Watchdog.Poll: {0}" -f $msg) `
        -Hint 'A task first registered from an elevated shell may only be inspected or removed from one: run Unregister-WatchdogPoll there once.' `
        -Cause $msg
    }
  }
  if (-not $existing) {
    Write-Output 'no scheduled task MCPToolShop.Watchdog.Poll to remove.'
    return
  }
  try {
    Unregister-ScheduledTask -TaskName 'MCPToolShop.Watchdog.Poll' -TaskPath '\' -Confirm:$false -ErrorAction Stop
  } catch {
    $rec = if ($_.Exception -is [System.Management.Automation.ActionPreferenceStopException] -and $_.Exception.ErrorRecord) { $_.Exception.ErrorRecord } else { $_ }
    Stop-WatchdogWithError -Code 'RUNTIME_TASK_UNREGISTER_FAILED' `
      -Message ("Task Scheduler refused to unregister MCPToolShop.Watchdog.Poll: {0}" -f $rec.Exception.Message) `
      -Hint 'A task first registered from an elevated shell can only be removed from one: run Unregister-WatchdogPoll there once.' `
      -Cause $rec.Exception.Message
  }
  Write-Output 'unregistered scheduled task MCPToolShop.Watchdog.Poll.'
}
