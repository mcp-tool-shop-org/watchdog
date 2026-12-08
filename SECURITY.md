# Security Policy

## Supported Versions

| Version | Supported |
|---------|-----------|
| 1.x     | Yes       |

## Reporting a Vulnerability

If you discover a security vulnerability in `watchdog`, please report it privately:

1. **Do not** open a public issue.
2. Report privately via [GitHub Security Advisories](https://github.com/mcp-tool-shop-org/watchdog/security/advisories/new) or by email at **64996768+mcp-tool-shop@users.noreply.github.com**.
3. Include:
   - Description of the vulnerability
   - Steps to reproduce
   - Version affected
   - Potential impact (especially: unexpected process kill, write outside `Root`, config that enables kill without consent)

### Response timeline

| Action | Target |
|--------|--------|
| Acknowledge report | 48 hours |
| Assess severity | 7 days |
| Release fix (critical issues expedited) | 30 days |
| Coordinated public disclosure | Within 90 days (or upon fix release) |

### Disclosure policy

- Please allow up to 90 days for a coordinated fix and advisory before public disclosure.
- Reporters are credited in the changelog/advisory unless anonymity is requested.
- We will not pursue legal action against good-faith security researchers.

## Scope

Watchdog is a **local Windows** PowerShell module. It samples NVIDIA GPU temp/power/VRAM and system RAM, and on a sustained breach it **kills configured interpreter processes**.

- **Data touched:** files under the configured `Root` (heartbeat, CSV telemetry, kill log, console/crash logs, STOP/TRIPPED/DEAD/NO_TARGET sentinels); process list and GPU counters; optional WSL `pkill` of a configured pattern; optional WSL page-cache drop (`WslCacheRelease`, off by default): `sync` and `echo 1 > /proc/sys/vm/drop_caches` as root in `WslDistro`, only while that distro is already running. The drop never kills a process and never starts a stopped VM or distro.
- **Data NOT touched:** source trees, model weights, training checkpoints, credentials, cloud APIs.
- **No network egress.** nvidia-smi and WDDM counters are local. WSL interop is local.
- **No secrets handling.** Config is a PowerShell data file of paths and integers.
- **No telemetry** is collected or sent anywhere off-box.
- **Kill consent:** `Start-Watchdog` requires `-AllowKill` (or `AllowKill = $true` in config). The poller detects death; it never restarts and never kills.
- **Writes** are constrained to `Root`. Relative `Root` / `Targets` paths are rejected.

## Threat model (summary)

The irreversible action is an ABORT. A false positive destroys in-flight GPU work with unsaved state. A false negative (dead watchdog, empty kill list, heartbeat check someone hand-rolled) leaves the host unprotected. See [docs/compensators.md](docs/compensators.md).
