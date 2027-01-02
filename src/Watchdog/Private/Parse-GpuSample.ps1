# Bounded nvidia-smi invocation so a hung GPU driver never freezes the watchdog loop, status, or startup.
function Invoke-WatchdogGpuProbe {
  param(
    [Parameter(Mandatory)][string[]]$Query,
    [int]$TimeoutSec = 5,
    [int]$StreamDrainMs = 1000
  )
  $argsList = @(
    "--query-gpu=$($Query -join ',')",
    '--format=csv,noheader,nounits'
  )
  $res = Invoke-ProcessWithTimeout -FileName 'nvidia-smi' -ArgumentList $argsList -TimeoutSec $TimeoutSec -StreamDrainMs $StreamDrainMs -PassThru
  if (-not $res.StreamsDrained) {
    throw 'nvidia-smi stdout/stderr stream was not drained'
  }
  if ($res.ExitCode -ne 0) {
    throw "nvidia-smi exited $($res.ExitCode)"
  }
  return @($res.Out -split "`r?`n" | Where-Object { $_ -ne '' })
}

# Shared warning-filtering parser: nvidia-smi can emit warning/info lines, multiple lines, or stringify as
# Object[] during driver hiccups — .Split() on that killed the loop (2026-06-12 03:29:53). Filter to lines
# matching the expected CSV shape and take the first; anything else throws instead of crashing callers.
function Select-GpuCsvFields {
  param(
    [object[]]$Raw,
    [Parameter(Mandatory)][string]$Pattern
  )
  $lines = @($Raw) | ForEach-Object { "$_" -replace '\s','' } | Where-Object { $_ -match $Pattern }
  if (-not $lines) { throw "nvidia-smi gave no parseable GPU line: '$((@($Raw) | ForEach-Object { "$_" }) -join ' || ')'" }
  return (@($lines)[0] -split ',')
}

function Parse-GpuSample {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Internal helper name preserved for test and incident-doc compatibility.')]
  param([object[]]$raw)
  $f = @(Select-GpuCsvFields -Raw $raw -Pattern '^\d+(?:\.\d+)?,[^,]*,\d+(?:\.\d+)?$')
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  [pscustomobject]@{
    Temp  = [int][math]::Ceiling([double]::Parse($f[0], $inv))
    Power = $f[1]
    Vram  = [int][math]::Ceiling([double]::Parse($f[2], $inv))
  }
}

function Get-WatchdogGpuVram {
  param(
    [int]$TimeoutSec = 5,
    [switch]$IncludeTotal
  )
  $query = if ($IncludeTotal) { @('memory.used', 'memory.total') } else { @('memory.used') }
  $pattern = if ($IncludeTotal) { '^\d+(?:\.\d+)?,\d+(?:\.\d+)?$' } else { '^\d+(?:\.\d+)?$' }
  $raw = Invoke-WatchdogGpuProbe -Query $query -TimeoutSec $TimeoutSec
  $f = @(Select-GpuCsvFields -Raw $raw -Pattern $pattern)
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  $used = [int][math]::Ceiling([double]::Parse($f[0], $inv))
  if ($IncludeTotal) {
    $tot = [int][math]::Ceiling([double]::Parse($f[1], $inv))
    return [pscustomobject]@{ UsedMiB = $used; TotalMiB = $tot }
  }
  return [pscustomobject]@{ UsedMiB = $used; TotalMiB = $null }
}
