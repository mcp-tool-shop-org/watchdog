BeforeAll {
  $script:RepoRoot = Split-Path $PSScriptRoot -Parent
  $script:SiteDir = Join-Path $script:RepoRoot 'site'
  $script:DistDir = Join-Path $script:SiteDir 'dist'
  $script:PkgPath = Join-Path $script:SiteDir 'package.json'
  $script:AstroConfigPath = Join-Path $script:SiteDir 'astro.config.mjs'
  $script:GlobalCssPath = Join-Path $script:SiteDir 'src\styles\global.css'
  $script:StarlightCssPath = Join-Path $script:SiteDir 'src\styles\starlight-custom.css'
  $script:IndexAstroPath = Join-Path $script:SiteDir 'src\pages\index.astro'
  $script:SearchAstroPath = Join-Path $script:SiteDir 'src\components\Search.astro'
  $script:MarkdownContentPath = Join-Path $script:SiteDir 'src\components\MarkdownContent.astro'

  function Get-RelativeLuminance([string]$Hex) {
    $h = $Hex.TrimStart('#')
    if ($h.Length -eq 3) {
      $h = "$($h[0])$($h[0])$($h[1])$($h[1])$($h[2])$($h[2])"
    }
    $linear = @()
    foreach ($offset in @(0, 2, 4)) {
      $c = ([double][Convert]::ToInt32($h.Substring($offset, 2), 16)) / 255.0
      if ($c -le 0.03928) {
        $linear += ($c / 12.92)
      } else {
        $linear += [math]::Pow(($c + 0.055) / 1.055, 2.4)
      }
    }
    return 0.2126 * $linear[0] + 0.7152 * $linear[1] + 0.0722 * $linear[2]
  }

  function Get-ContrastRatio([string]$FgHex, [string]$BgHex) {
    $l1 = Get-RelativeLuminance $FgHex
    $l2 = Get-RelativeLuminance $BgHex
    $hi = [math]::Max($l1, $l2)
    $lo = [math]::Min($l1, $l2)
    return ($hi + 0.05) / ($lo + 0.05)
  }

  function Get-CssTokenMap([string]$Block) {
    $map = @{}
    foreach ($m in [regex]::Matches($Block, '(--[a-z0-9-]+)\s*:\s*(#[0-9a-fA-F]{3,6})\s*;')) {
      $map[$m.Groups[1].Value] = $m.Groups[2].Value.ToLowerInvariant()
    }
    return $map
  }
}

Describe 'Site dependencies and overrides' {
  It 'pins @mcptoolshop/site-theme to >= 2.4.1 and overrides vulnerable transitives' {
    $pkg = Get-Content -LiteralPath $script:PkgPath -Raw | ConvertFrom-Json
    $themeRange = $pkg.dependencies.'@mcptoolshop/site-theme'
    $themeRange | Should -Match '^\^?2\.([4-9]|[1-9]\d)\.'
    if ($themeRange -match '2\.4\.(\d+)') {
      [int]$Matches[1] | Should -BeGreaterOrEqual 1
    }
    $pkg.overrides.'postcss-selector-parser' | Should -Be '^7.2.1'
    $pkg.overrides.'css-what' | Should -Be '^8.1.0'
    $pkg.overrides.'domutils' | Should -Be '^4.1.2'
  }
}

Describe 'Site accessibility configuration and component wiring' {
  It 'uses empty logo.alt, registers Search & MarkdownContent overrides, and enables focusableCodeBlocksPlugin' {
    $cfg = Get-Content -LiteralPath $script:AstroConfigPath -Raw
    $cfg | Should -Match "logo\s*:\s*\{[^}]*alt\s*:\s*''"
    $cfg | Should -Match "Search\s*:\s*'\./src/components/Search\.astro'"
    $cfg | Should -Match "MarkdownContent\s*:\s*'\./src/components/MarkdownContent\.astro'"
    $cfg | Should -Match 'focusableCodeBlocksPlugin'
  }

  It 'configures Search.astro with Icon import, aria-hidden kbd shortcut, hairline borders, and status live region' {
    $search = Get-Content -LiteralPath $script:SearchAstroPath -Raw
    $search | Should -Match "import\s*\{\s*Icon\s*\}\s*from\s*'@astrojs/starlight/components'"
    $search | Should -Match '<kbd[^>]*aria-hidden="true"'
    $search | Should -Match 'button\[data-open-modal\][\s\S]*?var\(--sl-color-hairline\)'
    $search | Should -Match 'border:\s*1px solid var\(--sl-color-hairline\);'
    $search | Should -Match 'MutationObserver'
    $search | Should -Match 'disconnectedCallback'
    $search | Should -Match '\.pagefind-ui__message'
    $search | Should -Match 'role="status"'
    $search | Should -Match 'aria-live="polite"'
    $search | Should -Match 'aria-atomic="true"'
    $search | Should -Match 'data-search-status'
  }

  It 'configures MarkdownContent.astro to wrap tables in unique focusable regions and deduplicate pre labels' {
    $md = Get-Content -LiteralPath $script:MarkdownContentPath -Raw
    $md | Should -Match 'sl-table-scroll'
    $md | Should -Match 'tabindex="0"'
    $md | Should -Match 'role="region"'
    $md | Should -Match 'usedTableLabels'
    $md | Should -Match 'usedPreLabels'
  }

  It 'wires ResizeObserver scroll-region management on the landing page' {
    $idx = Get-Content -LiteralPath $script:IndexAstroPath -Raw
    $idx | Should -Match 'ResizeObserver'
    $idx | Should -Match 'data-a11y-scroll'
    $idx | Should -Match "setAttribute\('tabindex', '0'\)"
    $idx | Should -Match "setAttribute\('role', 'region'\)"
    $idx | Should -Match "setAttribute\('aria-label'"
  }
}

Describe 'Site WCAG 2.2 AA CSS and contrast ratios' {
  It 'raises landing edge borders to >= 3.0:1 and enforces 320px reflow and 24px targets in global.css' {
    $css = Get-Content -LiteralPath $script:GlobalCssPath -Raw
    $tokens = Get-CssTokenMap $css
    $tokens['--color-edge'] | Should -Be '#71717a'
    $tokens['--color-edge-interactive'] | Should -Be '#71717a'
    (Get-ContrastRatio $tokens['--color-edge'] '#09090b') | Should -BeGreaterOrEqual 3.0
    (Get-ContrastRatio $tokens['--color-edge'] '#18181b') | Should -BeGreaterOrEqual 3.0
    (Get-ContrastRatio $tokens['--color-edge'] '#ffffff') | Should -BeGreaterOrEqual 3.0
    $css | Should -Match 'overflow-x:\s*clip'
    $css | Should -Match 'flex-wrap:\s*wrap'
    $css | Should -Match 'overflow-wrap:\s*anywhere'
    $css | Should -Match '@layer components'
    $css | Should -Match 'min-height:\s*24px'
    $css | Should -Match 'min-width:\s*24px'
    $css | Should -Match ':focus-visible'
  }

  It 'scopes Starlight dark tokens away from bare :root and provides WCAG 2.2 AA dark and light palettes' {
    $css = Get-Content -LiteralPath $script:StarlightCssPath -Raw
    $css | Should -Not -Match '(?m)^:root\s*\{'
    $css | Should -Match ":root:not\(\[data-theme='light'\]\)"
    $css | Should -Match ":root\[data-theme='light'\]"

    $darkMatch = [regex]::Match($css, ":root:not\(\[data-theme='light'\]\)[^{]*\{([^}]*)\}")
    $lightMatch = [regex]::Match($css, ":root\[data-theme='light'\][^{]*\{([^}]*)\}")
    $darkMatch.Success | Should -BeTrue
    $lightMatch.Success | Should -BeTrue

    $dark = Get-CssTokenMap $darkMatch.Groups[1].Value
    $light = Get-CssTokenMap $lightMatch.Groups[1].Value

    # Dark palette checks
    (Get-ContrastRatio $dark['--sl-color-text'] $dark['--sl-color-bg']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $dark['--sl-color-text'] $dark['--sl-color-bg-nav']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $dark['--sl-color-text-accent'] $dark['--sl-color-bg']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $dark['--sl-color-accent-high'] $dark['--sl-color-accent-low']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $dark['--sl-color-text-invert'] $dark['--sl-color-bg-accent']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $dark['--sl-color-hairline'] $dark['--sl-color-bg']) | Should -BeGreaterOrEqual 3.0
    (Get-ContrastRatio $dark['--sl-color-hairline'] $dark['--sl-color-bg-nav']) | Should -BeGreaterOrEqual 3.0

    # Light palette checks on #ffffff and #f4f4f5
    (Get-ContrastRatio $light['--sl-color-text'] '#ffffff') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-text'] '#f4f4f5') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-text-accent'] '#ffffff') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-text-accent'] '#f4f4f5') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-accent-high'] '#ffffff') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-accent-high'] '#f4f4f5') | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-accent-high'] $light['--sl-color-accent-low']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-text-invert'] $light['--sl-color-bg-accent']) | Should -BeGreaterOrEqual 4.5
    (Get-ContrastRatio $light['--sl-color-hairline'] '#ffffff') | Should -BeGreaterOrEqual 3.0
    (Get-ContrastRatio $light['--sl-color-hairline'] '#f4f4f5') | Should -BeGreaterOrEqual 3.0

    # SC 2.1.1: inner table must use display: table so focusable .sl-table-scroll owns horizontal scroll
    $css | Should -Match '\.sl-table-scroll\s*>\s*table\s*\{[^}]*display:\s*table;'
    $css | Should -Match '\.sl-table-scroll\s*>\s*table\s*\{[^}]*overflow:\s*visible;'
  }
}

Describe 'CI docs site build and HTML gate wiring' {
  It 'triggers CI on site/**, scopes cancel-in-progress to PRs, and builds site/dist before Pester HTML checks' {
    $ciPath = Join-Path $script:RepoRoot '.github\workflows\ci.yml'
    $ci = Get-Content -LiteralPath $ciPath -Raw
    $ci | Should -Match "'site/\*\*'"
    $ci | Should -Match "cancel-in-progress:\s*\$\{\{\s*github\.event_name\s*==\s*'pull_request'\s*\}\}"
    $ci | Should -Not -Match 'cancel-in-progress:\s*true'
    $buildIdx = $ci.IndexOf('npm run build')
    $pesterIdx = $ci.IndexOf('./verify.ps1')
    $buildIdx | Should -BeGreaterThan -1
    $pesterIdx | Should -BeGreaterThan $buildIdx
  }
}

Describe 'Built site HTML accessibility verification' -Skip:((-not $env:CI) -and (-not (Test-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'site\dist')))) {
  It 'renders empty alt on Starlight logo img, unique table region labels, and focusable unique pre regions' {
    (Test-Path -LiteralPath $script:DistDir) | Should -BeTrue -Because 'site/dist must be built before running HTML accessibility verification'
    $htmlFiles = Get-ChildItem -LiteralPath $script:DistDir -Filter '*.html' -Recurse
    $htmlFiles.Count | Should -BeGreaterThan 0

    $cssFiles = Get-ChildItem -LiteralPath (Join-Path $script:DistDir '_astro') -Filter '*.css' -ErrorAction SilentlyContinue
    $combinedCss = ($cssFiles | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
    $combinedCss | Should -Match '\.sl-table-scroll>table\{[^}]*display:table'

    $jsFiles = Get-ChildItem -LiteralPath (Join-Path $script:DistDir '_astro') -Filter '*.js' -ErrorAction SilentlyContinue
    $combinedJs = ($jsFiles | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
    $combinedJs | Should -Match 'MutationObserver'
    $combinedJs | Should -Match 'pagefind-ui__message'
    $combinedJs | Should -Match 'aria-live'
    $combinedJs | Should -Match 'aria-atomic'

    foreach ($file in $htmlFiles) {
      $html = Get-Content -LiteralPath $file.FullName -Raw
      if ($html -match 'class="site-title') {
        $logoMatch = [regex]::Match($html, '<a[^>]*class="site-title[^"]*"[^>]*>[\s\S]*?(<img[^>]*>)')
        $logoMatch.Success | Should -BeTrue
        $logoMatch.Groups[1].Value | Should -Match '\balt(?:="")?(?=[\s>/])'
        $logoMatch.Groups[1].Value | Should -Not -Match '\balt="[^"]+"'
        $html | Should -Match '<kbd[^>]*aria-hidden="true"'
      }

      $tableRegions = [regex]::Matches($html, '<div[^>]*class="[^"]*sl-table-scroll[^"]*"[^>]*aria-label="([^"]+)"')
      if ($tableRegions.Count -gt 0) {
        $labels = @($tableRegions | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        ($labels | Select-Object -Unique).Count | Should -Be $labels.Count
      }

      $preMatches = [regex]::Matches($html, '<pre\b([^>]*role="region"[^>]*)>')
      if ($preMatches.Count -gt 0) {
        $preLabels = @()
        foreach ($pm in $preMatches) {
          $pm.Groups[1].Value | Should -Match 'tabindex="0"'
          $lm = [regex]::Match($pm.Groups[1].Value, 'aria-label="([^"]+)"')
          $lm.Success | Should -BeTrue
          $preLabels += $lm.Groups[1].Value.ToLowerInvariant()
        }
        ($preLabels | Select-Object -Unique).Count | Should -Be $preLabels.Count
      }
    }
  }
}
