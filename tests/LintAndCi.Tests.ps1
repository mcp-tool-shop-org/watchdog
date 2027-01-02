BeforeAll {
  $script:RepoRoot = Split-Path $PSScriptRoot -Parent
  $script:SettingsPath = Join-Path $script:RepoRoot 'PSScriptAnalyzerSettings.psd1'
  $script:VerifyPath = Join-Path $script:RepoRoot 'verify.ps1'
  $script:CiPath = Join-Path $script:RepoRoot '.github\workflows\ci.yml'
}

Describe 'PowerShell static analysis and Pester version pinning (ebf3528c)' {
  It 'ships PSScriptAnalyzerSettings.psd1 enforcing Error and Warning severity without disabling core safety rules' {
    Test-Path -LiteralPath $script:SettingsPath | Should -BeTrue
    $settings = Import-PowerShellDataFile -Path $script:SettingsPath
    $settings.Severity | Should -Contain 'Error'
    $settings.Severity | Should -Contain 'Warning'
    $excluded = @($settings.ExcludeRules)
    $excluded | Should -Not -Contain 'PSAvoidUsingInvokeExpression'
    $excluded | Should -Not -Contain 'PSAvoidUsingPlainTextForPassword'
    $excluded | Should -Not -Contain 'PSUseApprovedVerbs'
    $excluded | Should -Not -Contain 'PSPossibleIncorrectComparisonWithNull'
    $excluded | Should -Not -Contain 'PSAvoidUsingCmdletAliases'
    $excluded | Should -Not -Contain 'PSAvoidUsingWriteHost'
  }

  It 'pins Pester and PSScriptAnalyzer with matching lower and upper bounds and no -SkipPublisherCheck in verify.ps1 and ci.yml' {
    $verify = Get-Content -LiteralPath $script:VerifyPath -Raw
    $ci = Get-Content -LiteralPath $script:CiPath -Raw

    foreach ($text in @($verify, $ci)) {
      $text | Should -Not -Match '-SkipPublisherCheck'
      $text | Should -Match "\`$_\.Version\s+-ge\s+\[version\]'6\.0\.0'\s+-and\s+\`$_\.Version\s+-le\s+\[version\]'6\.99\.99'"
      $text | Should -Match '\[6\.0\.0,6\.99\.99\]'
      $text | Should -Match '-MinimumVersion\s+6\.0\.0\s+-MaximumVersion\s+6\.99\.99'
    }

    $verify | Should -Match "\`$_\.Version\s+-ge\s+\[version\]'1\.22\.0'\s+-and\s+\`$_\.Version\s+-le\s+\[version\]'1\.99\.99'"
    $verify | Should -Match '\[1\.22\.0,1\.99\.99\]'
    $verify | Should -Match '-MinimumVersion\s+1\.22\.0\s+-MaximumVersion\s+1\.99\.99'
    $verify | Should -Match 'Import-Module\s+PSScriptAnalyzer\s+-MinimumVersion\s+1\.22\.0\s+-MaximumVersion\s+1\.99\.99'
    $verify | Should -Match 'Invoke-ScriptAnalyzer'
    $verify | Should -Not -Match '\bWrite-Host\b'
  }

  It 'wires PSScriptAnalyzer linting into ci.yml before Pester and triggers CI on PSScriptAnalyzerSettings.psd1' {
    $ci = Get-Content -LiteralPath $script:CiPath -Raw
    $ci | Should -Match "'PSScriptAnalyzerSettings\.psd1'"
    $lintIdx = $ci.IndexOf('./verify.ps1 -LintOnly')
    $pesterIdx = $ci.IndexOf('./verify.ps1 -Coverage')
    $lintIdx | Should -BeGreaterThan -1
    $pesterIdx | Should -BeGreaterThan $lintIdx
  }

  It 'passes PSScriptAnalyzer cleanly on src/Watchdog, watchdog.ps1, and verify.ps1 and trips on a defective fixture' {
    $hasPssa = $null -ne (Get-Module PSScriptAnalyzer -ListAvailable | Where-Object { $_.Version -ge [version]'1.22.0' -and $_.Version -le [version]'1.99.99' })
    if (-not $hasPssa) {
      Set-ItResult -Skipped -Because 'PSScriptAnalyzer 1.22+ is not installed in this isolated test invocation (run via verify.ps1 to install and enforce).'
      return
    }

    Import-Module PSScriptAnalyzer -MinimumVersion 1.22.0 -MaximumVersion 1.99.99
    $findings = @()
    $findings += @(Invoke-ScriptAnalyzer -Path (Join-Path $script:RepoRoot 'src\Watchdog') -Recurse -Settings $script:SettingsPath -Severity @('Error', 'Warning'))
    $findings += @(Invoke-ScriptAnalyzer -Path (Join-Path $script:RepoRoot 'watchdog.ps1') -Settings $script:SettingsPath -Severity @('Error', 'Warning'))
    $findings += @(Invoke-ScriptAnalyzer -Path $script:VerifyPath -Settings $script:SettingsPath -Severity @('Error', 'Warning'))
    $findings.Count | Should -Be 0 -Because (($findings | ForEach-Object { "$($_.ScriptName):$($_.Line) $($_.RuleName): $($_.Message)" }) -join '; ')

    $badScript = Join-Path $TestDrive 'bad-lint-fixture.ps1'
    @'
function Invoke-BadFixture {
  param([string]$InputCommand)
  Invoke-Expression $InputCommand
}
'@ | Set-Content -LiteralPath $badScript
    $badFindings = @(Invoke-ScriptAnalyzer -Path $badScript -Settings $script:SettingsPath -Severity @('Error', 'Warning'))
    ($badFindings | ForEach-Object { $_.RuleName }) | Should -Contain 'PSAvoidUsingInvokeExpression'
  }
}
