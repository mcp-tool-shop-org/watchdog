@{
  Severity     = @('Error', 'Warning')
  ExcludeRules = @(
    # PowerShell 7+ (CompatiblePSEditions = 'Core') reads UTF-8 without BOM natively.
    'PSUseBOMForUnicodeEncodedFile'
    # Public lifecycle commands enforce explicit -AllowKill/-Force consent contracts rather than -WhatIf/-Confirm.
    'PSUseShouldProcessForStateChangingFunctions'
    # Internal Private helpers intentionally use plural nouns for multi-item return values.
    'PSUseSingularNouns'
    # Best-effort non-fatal cleanup/probe fallbacks intentionally swallow secondary errors without adding uncovered lines.
    'PSAvoidUsingEmptyCatchBlock'
  )
}
