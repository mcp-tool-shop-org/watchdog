# verify — PowerShell static analysis + unit tests only. GPU abort dogfood is tests/dogfood and is not this command.
#   pwsh -File .\verify.ps1            PSScriptAnalyzer lint + unit tests
#   pwsh -File .\verify.ps1 -LintOnly  PSScriptAnalyzer static analysis only
#   pwsh -File .\verify.ps1 -Coverage  lint + unit tests + line coverage of src/Watchdog/Private and src/Watchdog/Public
#                                      only (Watchdog.psm1, watchdog.ps1 and watchdog-loop.ps1 are not measured;
#                                      JaCoCo coverage.xml); fails below -MinCoverage (default 90), as CI does
param(
  [switch]$LintOnly,
  [switch]$Coverage,
  [double]$MinCoverage = 90
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Invoke-WatchdogLint {
  if (-not (Get-Module PSScriptAnalyzer -ListAvailable | Where-Object { $_.Version -ge [version]'1.22.0' -and $_.Version -le [version]'1.99.99' })) {
    if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
      Install-PSResource -Name PSScriptAnalyzer -Version '[1.22.0,1.99.99]' -Scope CurrentUser -TrustRepository -Quiet
    } else {
      Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue
      Install-Module PSScriptAnalyzer -Force -MinimumVersion 1.22.0 -MaximumVersion 1.99.99 -Scope CurrentUser
    }
  }

  Import-Module PSScriptAnalyzer -MinimumVersion 1.22.0 -MaximumVersion 1.99.99
  $settingsPath = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
  $lintTargets = @(
    @{ Path = (Join-Path $PSScriptRoot 'src\Watchdog'); Recurse = $true }
    @{ Path = (Join-Path $PSScriptRoot 'watchdog.ps1'); Recurse = $false }
    @{ Path = (Join-Path $PSScriptRoot 'verify.ps1'); Recurse = $false }
  )
  $findings = @()
  foreach ($target in $lintTargets) {
    $params = @{
      Path     = $target.Path
      Settings = $settingsPath
      Severity = @('Error', 'Warning')
    }
    if ($target.Recurse) { $params.Recurse = $true }
    $findings += @(Invoke-ScriptAnalyzer @params)
  }

  if ($findings.Count -gt 0) {
    $findings | Format-Table ScriptName, Line, Severity, RuleName, Message -AutoSize | Out-String | Write-Output
    Write-Output "verify: PSScriptAnalyzer reported $($findings.Count) Error/Warning finding(s)."
    return $false
  }
  Write-Output 'verify: PSScriptAnalyzer clean (0 Error/Warning findings).'
  return $true
}

if (-not (Invoke-WatchdogLint)) {
  exit 1
}
if ($LintOnly) {
  exit 0
}

if (-not (Get-Module Pester -ListAvailable | Where-Object { $_.Version -ge [version]'6.0.0' -and $_.Version -le [version]'6.99.99' })) {
  if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
    Install-PSResource -Name Pester -Version '[6.0.0,6.99.99]' -Scope CurrentUser -TrustRepository -Quiet
  } else {
    Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue
    Install-Module Pester -Force -MinimumVersion 6.0.0 -MaximumVersion 6.99.99 -Scope CurrentUser
  }
}

Import-Module Pester -MinimumVersion 6.0.0 -MaximumVersion 6.99.99
$cfg = New-PesterConfiguration
$cfg.Run.Path = Join-Path $PSScriptRoot 'tests'
$cfg.Run.Exit = $false
$cfg.Run.PassThru = $true
$cfg.Filter.ExcludeTag = @('dogfood')
$cfg.Output.Verbosity = 'Detailed'

if ($Coverage) {
  # Product code only. origin/ is a SHA-256 freeze of the pre-extraction scripts (forensic, not shipped).
  $cfg.CodeCoverage.Enabled = $true
  $cfg.CodeCoverage.Path = @(
    (Join-Path $PSScriptRoot 'src\Watchdog\Private'),
    (Join-Path $PSScriptRoot 'src\Watchdog\Public')
  )
  $cfg.CodeCoverage.OutputFormat = 'JaCoCo'
  $cfg.CodeCoverage.OutputPath = Join-Path $PSScriptRoot 'coverage.xml'
  $cfg.CodeCoverage.CoveragePercentTarget = $MinCoverage
}

$result = Invoke-Pester -Configuration $cfg

if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') {
  Write-Output "verify: $($result.FailedCount) test(s) failed."
  exit 1
}
if ($Coverage) {
  $pct = [math]::Round($result.CodeCoverage.CoveragePercent, 2)
  if ($pct -lt $MinCoverage) {
    Write-Output "verify: line coverage $pct% is below the $MinCoverage% floor."
    exit 1
  }
  Write-Output "verify: line coverage $pct% (floor $MinCoverage%)."
}
exit 0
