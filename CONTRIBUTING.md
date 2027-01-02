# Contributing to watchdog

Thank you for contributing to `mcp-tool-shop-org/watchdog`.

## Development Setup

### Prerequisites

- **Windows** with **PowerShell 7+** (`pwsh`)
- **Pester 6.x** and **PSScriptAnalyzer 1.22+** (`verify.ps1` installs bounded versions for `CurrentUser` if missing)
- **Node.js 22+** (for Atlas boundary checks and the `site/` Astro documentation build)

### Local Verification

1. Run the offline unit test suite (all process kills, detached launches, `nvidia-smi`, and Task Scheduler calls are mocked):

   ```powershell
   pwsh -File .\verify.ps1
   ```

2. Run the full suite with line coverage (CI fails below 90% across `src/Watchdog/Private` and `src/Watchdog/Public`):

   ```powershell
   pwsh -File .\verify.ps1 -Coverage -MinCoverage 90
   ```

3. Verify architecture boundary rules with Atlas:

   ```bash
   npx --yes @dogfood-lab/atlas@1.28.0 check
   ```

4. If modifying the landing site or handbook under `site/`:

   ```bash
   npm ci --prefix site
   npm audit --audit-level=moderate --prefix site
   npm run build --prefix site
   ```

### Testing & Safety Rules

- Unit tests under `tests/` must stay **100% offline and mocked**: never touch real host processes, live GPUs, or Task Scheduler state.
- Live GPU abort verification belongs only in `tests/dogfood/` (excluded from `verify.ps1` via `-ExcludeTag @('dogfood')`).
- Never weaken consent checks (`-AllowKill` / `AllowKill = $true`) or `Root` write-confinement guards.

## Pull Request Guidelines

- Keep changes focused and ensure `pwsh -File .\verify.ps1 -Coverage -MinCoverage 90` and `npx --yes @dogfood-lab/atlas@1.28.0 check` pass.
- Do not include personal names, local home paths, tokens, or secrets in code, tests, or fixtures.
- Update `atlas/` via `npx --yes @dogfood-lab/atlas@1.28.0 map` if module boundaries or source layout change.
- Report security vulnerabilities privately per [SECURITY.md](SECURITY.md) rather than opening a public issue.
