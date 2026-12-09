BeforeAll {
  . (Join-Path $PSScriptRoot 'Helpers.ps1')
}

Describe 'Parse-GpuSample' {
  It 'parses a clean csv line' {
    $raw = Get-Content (Join-Path $PSScriptRoot 'fixtures\nvidia-smi-ok.txt')
    $g = Parse-GpuSample $raw
    $g.Temp | Should -Be 74
    $g.Power | Should -Be '220.12'
    $g.Vram | Should -Be 20480
  }

  It 'skips warning lines and takes the first shaped temp,power,vram line (2026-06-12)' {
    $raw = Get-Content (Join-Path $PSScriptRoot 'fixtures\nvidia-smi-warning-then-ok.txt')
    $g = Parse-GpuSample $raw
    $g.Temp | Should -Be 75
    $g.Vram | Should -Be 8192
  }

  It 'throws on the malformed multi-line output that killed the loop on 2026-06-12' {
    $raw = Get-Content (Join-Path $PSScriptRoot 'fixtures\nvidia-smi-malformed.txt')
    { Parse-GpuSample $raw } | Should -Throw -ExpectedMessage '*no parseable GPU line*'
  }

  It 'throws when nvidia-smi stringifies as Object[] with no shaped line' {
    $raw = @('foo', 'bar', 12)
    { Parse-GpuSample $raw } | Should -Throw -ExpectedMessage '*no parseable GPU line*'
  }

  It 'accepts whitespace around fields' {
    $g = Parse-GpuSample @('  87 ,  99.0 ,  31200  ')
    $g.Temp | Should -Be 87
    $g.Vram | Should -Be 31200
  }

  It 'parses decimal GPU temperature from driver 621.47 (29.30 -> 30 ceiling)' {
    $g = Parse-GpuSample @('29.30, 14.23, 2267')
    $g.Temp | Should -Be 30
    $g.Power | Should -Be '14.23'
    $g.Vram | Should -Be 2267
  }

  It 'preserves exact values for .00 decimals' {
    $g = Parse-GpuSample @('74.00, 220.12, 20480.00')
    $g.Temp | Should -Be 74
    $g.Power | Should -Be '220.12'
    $g.Vram | Should -Be 20480
  }

  It 'conservatively ceilings fractional temp and VRAM near kill thresholds' {
    $g = Parse-GpuSample @('86.10, 410.5, 31199.2')
    $g.Temp | Should -Be 87
    $g.Vram | Should -Be 31200
  }
}
