# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## 1.0.2 - 2026-12-21

### Fixed

- A `DISK_THRESHOLDS` entry with WARN above CRIT (such as `/backup=95:80`) is now rejected with exit code 3, as the global `DISK_WARN`/`DISK_CRIT` pair already was. Before, it was accepted and the mount went straight to CRIT without ever showing WARN.
- The alert was not sent when the temporary copy of the report could not be created, or when `--output` could not be written, for example on a full disk. That is when an alert matters most. The alert command now always runs and gets the report on stdin; without a temporary file `HEALTH_REPORT_FILE` is empty.
- `updates` without Ubuntu's `apt-check`: a normal update of a package with "security" in its name, such as `libmodsecurity3`, was counted as a security update and gave a WARN. Only the archive the update comes from counts now.

## 1.0.1 - 2026-12-16

### Changed

- The repository description promised Markdown output, which the script never had. It now says text or HTML, and the README states that there is no Markdown output.
- README: the static "tests" badge is replaced by a plain note on how to run the tests.

## 1.0.0 - 2026-12-16

First release.

### Added

- Text report and self-contained HTML email body (`--format text|html`), with every value HTML-escaped.
- Checks: uptime, load per CPU, CPU count, OS and kernel; RAM and swap from `/proc/meminfo` (with a fallback for kernels without `MemAvailable`); disk use and inodes per mount with per-mount thresholds and exclusions; top processes by CPU and memory; failed systemd units; MySQL/MariaDB, Nginx and PHP-FPM service status (auto-detected, or an explicit list, with a `pgrep` fallback without systemd); TLS certificate expiry through `openssl s_client`; optional pending apt security updates and the reboot-required flag.
- Settings from defaults, a `KEY=VALUE` config file (parsed, never sourced), `HEALTH_<KEY>` environment variables and flags, in that order.
- Alert hook (`ALERT_CMD`, `ALERT_ON`) that gets the report on stdin and the status in `HEALTH_*` variables.
- `--quiet` for cron, `--output`, `--dry-run`, `--checks`, `--ssl`, `--services` and `--check-updates`.
- Nagios-style exit codes: 0 OK, 1 WARN, 2 CRIT, 3 UNKNOWN.
- Commented example config and a bats test suite with fixture `/proc` files and stub commands.
