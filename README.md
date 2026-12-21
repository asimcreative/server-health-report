# Server Health Report: Linux server health check script for cron and email

Server Health Report is a free, open-source bash script for developers and sysadmins that checks a Linux server in one report: load, memory, swap, disks, inodes, top processes, failed systemd units, MySQL/MariaDB, Nginx and PHP-FPM status, TLS certificate expiry and pending security updates. It prints plain text for the terminal or a self-contained HTML body for email, and exits with Nagios-style codes, so it is easy to call from cron, a monitoring agent or a deploy script. Built by [Muhammad Asim Saleem](https://www.asimsaleem.dev).

```sh
sudo curl -fsSL -o /usr/local/bin/server-health-report https://raw.githubusercontent.com/asimcreative/server-health-report/main/server-health-report.sh && sudo chmod 755 /usr/local/bin/server-health-report
```

[![CI](https://github.com/asimcreative/server-health-report/actions/workflows/ci.yml/badge.svg)](https://github.com/asimcreative/server-health-report/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Bash 4.2+](https://img.shields.io/badge/bash-4.2%2B-4EAA25.svg) ![Platform: Linux](https://img.shields.io/badge/platform-Linux-lightgrey.svg) ![Dependencies: none](https://img.shields.io/badge/dependencies-none-brightgreen.svg)

## Features

Output formats: plain text and HTML (there is no Markdown output).

- **No agent, no daemon, no dependencies.** It is one file. It reads `/proc` and calls `df`, `ps`, `systemctl`, `openssl` and `apt-get` only if they are present.
- **Cron friendly.** `--quiet` prints nothing when all checks pass, so cron only sends mail when something is wrong. The exit codes tell scripts how bad it is.
- **Safe by default.** It only reads: no root needed for most checks, and nothing is installed or restarted. The config file is parsed, never `source`d.
- **Alert hook.** It runs any command (mail, chat webhook, pager) when the status reaches WARN or CRIT.

## Contents

- [Features](#features)
- [Install](#install)
- [Usage](#usage)
- [What is checked](#what-is-checked)
- [Options](#options)
- [Configuration](#configuration)
- [Alert hook](#alert-hook)
- [Recipes](#recipes)
- [Exit codes](#exit-codes)
- [Security notes](#security-notes)
- [Troubleshooting](#troubleshooting)
- [FAQ](#faq)
- [Development](#development)
- [License](#license)

## Install

```sh
sudo curl -fsSL -o /usr/local/bin/server-health-report \
  https://raw.githubusercontent.com/asimcreative/server-health-report/main/server-health-report.sh
sudo chmod 755 /usr/local/bin/server-health-report
server-health-report --version
```

Or from a clone:

```sh
git clone https://github.com/asimcreative/server-health-report.git
sudo install -m 755 server-health-report/server-health-report.sh /usr/local/bin/server-health-report
sudo install -m 600 server-health-report/server-health-report.conf.example /etc/server-health-report.conf
```

Requirements: Linux, bash 4.2 or newer, GNU coreutils (`df`, `date -d`) and procps `ps`. Optional: `systemctl`, `openssl` (certificates), `timeout`, and `apt-get` (updates). It is written for Debian/Ubuntu and RHEL-family servers with systemd (the `updates` check is apt only). Busybox `ps` works, but busybox `date` cannot parse certificate dates.

## Usage

```sh
server-health-report                         # text report on stdout
server-health-report --format html -o /tmp/health.html
server-health-report --ssl example.com,mail.example.com:993
server-health-report --checks disks,inodes   # just the disks
server-health-report --quiet                 # silent unless WARN/CRIT
server-health-report --dry-run               # show what an alert run would do
```

Sample output from a real run against this repository's test fixtures (fake `/proc` files and stubbed `df`, `ps`, `systemctl` and `openssl`, so no real server or certificate is shown). The script exited with code `2` (CRIT):

```text
$ server-health-report --ssl ok.example.com,soon.example.com,urgent.example.com:8443
Server health report: web1.example.com
Status: CRIT (4 critical, 4 warning)
Checked: 2026-12-16 10:00:00 +0000

== System ==
       Host                 web1.example.com
       OS                   Ubuntu 24.04.1 LTS
       Kernel               Linux 6.8.0-49-generic
       Uptime               14d 6h 56m
       CPUs                 4
[ OK ] Load average         0.52 0.61 0.70 (5 min: 0.15 per CPU)

== Memory ==
[ OK ] RAM                  50% used (3.8G of 7.7G, 3.8G available)
[ OK ] Swap                 0% used (0K of 2.0G)

== Disks ==
[ OK ] /                    45% used (20G of 48G, 25G free) on /dev/sda1
[CRIT] /var/lib/mysql       95% used (88G of 98G, 4.8G free) on /dev/sdb1
[WARN] /srv/backup files    87% used (40G of 49G, 6.3G free) on /dev/sdc1

== Inodes ==
[ OK ] /                    10% used (312.3K of 3.2M inodes)
[CRIT] /var/lib/mysql       92% used (6.0M of 6.6M inodes)

== Top processes by CPU ==
       node                 88.0% CPU, 3.1% MEM (pid 2001, deploy)
       mysqld               35.2% CPU, 22.4% MEM (pid 812, mysql)
       php-fpm8.3           12.8% CPU, 1.3% MEM (pid 902, www-data)
       php-fpm8.3           4.1% CPU, 1.2% MEM (pid 901, www-data)
       gzip                 2.0% CPU, 0.5% MEM (pid 4500, backup)

== Top processes by memory ==
       java                 41.0% MEM, 0.0% CPU (pid 3100, root)
       mysqld               22.4% MEM, 35.2% CPU (pid 812, mysql)
       node                 3.1% MEM, 88.0% CPU (pid 2001, deploy)
       php-fpm8.3           1.3% MEM, 12.8% CPU (pid 902, www-data)
       php-fpm8.3           1.2% MEM, 4.1% CPU (pid 901, www-data)

== Systemd ==
[WARN] certbot.service      failed
[WARN] php8.3-fpm.service   failed

== Services ==
[ OK ] nginx                active
[ OK ] mysql                active
[CRIT] php8.3-fpm           inactive

== TLS certificates ==
[ OK ] ok.example.com          expires in 90 days (2027-03-16)
[WARN] soon.example.com        expires in 14 days (2026-12-30)
[CRIT] urgent.example.com:8443 expires in 3 days (2026-12-19)

Problems:
  - CRIT /var/lib/mysql: 95% used (88G of 98G, 4.8G free) on /dev/sdb1
  - WARN /srv/backup files: 87% used (40G of 49G, 6.3G free) on /dev/sdc1
  - CRIT /var/lib/mysql: 92% used (6.0M of 6.6M inodes)
  - WARN certbot.service: failed
  - WARN php8.3-fpm.service: failed
  - CRIT php8.3-fpm: inactive
  - WARN soon.example.com: expires in 14 days (2026-12-30)
  - CRIT urgent.example.com:8443: expires in 3 days (2026-12-19)
```

With `--format html` the same report becomes a complete HTML document with inline styles only (no external CSS, images or scripts). It has a coloured status banner, a problem list and one table per section, kept simple so mail clients such as Gmail and Outlook can render it. All values are HTML-escaped.

## What is checked

| Check | Source | WARN / CRIT when |
| --- | --- | --- |
| `system` | `/proc/uptime`, `/proc/loadavg`, `/proc/cpuinfo`, `/etc/os-release`, `uname` | 5-minute load per CPU is at least `LOAD_WARN` / `LOAD_CRIT` |
| `memory` | `/proc/meminfo` (`MemAvailable`, with a fallback for old kernels) | RAM or swap use is at least `MEM_*` / `SWAP_*` percent |
| `disks` | `df -kP` | use per mount is at least `DISK_*`, or the mount's own `DISK_THRESHOLDS` |
| `inodes` | `df -iP` | inode use is at least `INODE_*` (filesystems without inodes, like btrfs, are skipped) |
| `processes` | `ps -eo pid,user,pcpu,pmem,comm` | information only: top `TOP_N` by CPU and by memory |
| `systemd` | `systemctl --failed` | any failed unit is a WARN |
| `services` | `systemctl list-unit-files` / `is-active`, or `pgrep` without systemd | an enabled MySQL/MariaDB, Nginx or PHP-FPM unit is not active (CRIT) |
| `ssl` | `openssl s_client` + `openssl x509 -enddate` | fewer than `SSL_WARN_DAYS` / `SSL_CRIT_DAYS` days left, expired (CRIT) or unreachable (WARN) |
| `updates` | Ubuntu `apt-check`, else `apt-get -s upgrade` | at least `UPDATES_WARN` security updates pending; `/var/run/reboot-required` exists |

Pseudo filesystems (tmpfs, overlay, squashfs, ...) and `/dev`, `/proc`, `/sys`, `/run`, `/snap` and Docker's layers are skipped. Bind mounts that show the same device twice are listed once. Units that are disabled are reported as information rather than failures.

## Options

| Option | Description |
| --- | --- |
| `-f`, `--format text\|html` | Output format. Default `text`. |
| `-c`, `--config FILE` | Settings file. Default `/etc/server-health-report.conf` if it exists. |
| `--checks LIST` | Comma separated checks to run (see the table above). Default: all except `updates`. |
| `--ssl LIST` | Certificates to check, `host` or `host:port`, comma or space separated. Overrides `SSL_DOMAINS`. |
| `--services LIST` | Units or process names to check instead of auto-detection. Overrides `SERVICES`. |
| `--check-updates` | Add the `updates` check. |
| `-o`, `--output FILE` | Write the report to `FILE` instead of stdout. |
| `-q`, `--quiet` | Print nothing when every check is OK. |
| `-n`, `--dry-run` | Run every check and print the report. Do not write `--output` and do not run `ALERT_CMD`; say on stderr what would have happened. |
| `-h`, `--help` | Show help. |
| `-V`, `--version` | Show the version. |

## Configuration

Every setting has a default. You can override it in a config file, then in an environment variable named `HEALTH_<KEY>`, then with a flag (that order: the last one wins). A commented example covering every key is in [`server-health-report.conf.example`](server-health-report.conf.example).

```sh
# /etc/server-health-report.conf  (chmod 600)
FORMAT=html
DISK_THRESHOLDS="/var/lib/mysql=75:90 /backup=92:97"
SSL_DOMAINS="example.com www.example.com mail.example.com:993"
SERVICES="nginx mariadb php8.3-fpm redis-server"
ALERT_CMD='/usr/sbin/sendmail -t'
```

```sh
HEALTH_DISK_WARN=70 HEALTH_TOP_N=0 server-health-report --checks disks,processes
```

| Key | Default | Meaning |
| --- | --- | --- |
| `FORMAT` | `text` | `text` or `html` |
| `REPORT_TITLE` | `Server health report` | First line / email heading |
| `CHECKS` | all but `updates` | Comma separated list of checks |
| `LOAD_WARN`, `LOAD_CRIT` | `1.0`, `2.0` | 5-minute load average per CPU |
| `MEM_WARN`, `MEM_CRIT` | `85`, `95` | % of RAM in use, page cache not counted |
| `SWAP_WARN`, `SWAP_CRIT` | `50`, `80` | % of swap in use |
| `DISK_WARN`, `DISK_CRIT` | `80`, `90` | % used per mount |
| `DISK_THRESHOLDS` | empty | Per mount overrides: `"/var/lib/mysql=75:90 /backup=92:97"` |
| `DISK_EXCLUDE_FS` | tmpfs, overlay, ... | Extended regex of filesystem types to skip |
| `DISK_EXCLUDE_MOUNTS` | `/dev`, `/proc`, ... | Extended regex of mount points to skip |
| `INODE_WARN`, `INODE_CRIT` | `80`, `90` | % of inodes used |
| `TOP_N` | `5` | Processes listed by CPU and by memory; `0` hides them |
| `SERVICES` | `auto` | `auto`, or units / process names to check |
| `SSL_DOMAINS` | empty | `host` or `host:port` entries |
| `SSL_WARN_DAYS`, `SSL_CRIT_DAYS` | `21`, `7` | Days before expiry |
| `SSL_TIMEOUT` | `10` | Seconds per certificate (needs `timeout`) |
| `CHECK_UPDATES` | `0` | `1` adds the `updates` check |
| `UPDATES_WARN` | `1` | Pending security updates that make a WARN; `0` never warns |
| `ALERT_CMD` | empty | Command to run when the status reaches `ALERT_ON` |
| `ALERT_ON` | `warn` | `warn` or `crit` |

The file format is `KEY=VALUE`, one per line. Values may be wrapped in single or double quotes, and `#` starts a comment. Unknown keys and malformed lines stop the script with exit code 3 and the line number, so a typo does not quietly fall back to a default.

## Alert hook

When the overall status is at least `ALERT_ON`, the script runs `ALERT_CMD` with `sh -c` after printing the report. The command receives:

| Input | Content |
| --- | --- |
| stdin | the full report, in the selected format |
| `HEALTH_STATUS` | `WARN` or `CRIT` |
| `HEALTH_HOST` | host name |
| `HEALTH_SUMMARY` | e.g. `CRIT (2 critical, 1 warning)` |
| `HEALTH_PROBLEMS` | one `STATUS label: value` line per problem |
| `HEALTH_REPORT_FILE` | path of a temporary copy of the report (mode 600, deleted afterwards); empty when it could not be written, for example on a full disk |
| `HEALTH_REPORT_FORMAT` | `text` or `html` |

The hook's output goes to stderr, so stdout only carries the report. If the hook fails, the script prints a warning but keeps the exit code of the checks.

```sh
# Plain mail
ALERT_CMD='mail -s "[$HEALTH_STATUS] $HEALTH_HOST health" ops@example.com'

# Slack or Mattermost style webhook (the URL lives in a root-only file)
ALERT_CMD='curl -fsS -m 10 -H "Content-Type: application/json" --data "{\"text\":\"$HEALTH_HOST: $HEALTH_SUMMARY\"}" "$(cat /etc/health-webhook-url)"'

# Only page someone for critical problems
ALERT_ON=crit
ALERT_CMD='/usr/local/bin/page-oncall "$HEALTH_HOST" "$HEALTH_SUMMARY"'
```

Check the configuration without sending anything:

```sh
server-health-report --dry-run
# server-health-report: dry run: status WARN, would run alert command: mail -s ...
```

## Recipes

**Daily report by mail from cron (cron mails any output to `MAILTO`):**

```cron
MAILTO=ops@example.com
0 7 * * * /usr/local/bin/server-health-report
```

**Mail only when something is wrong, checking every 15 minutes:**

```cron
MAILTO=ops@example.com
*/15 * * * * /usr/local/bin/server-health-report --quiet
```

**HTML email with sendmail.** The report goes after the mail headers:

```sh
#!/bin/sh
# /usr/local/bin/health-mail
{
  printf 'To: ops@example.com\n'
  printf 'Subject: [%s] Health report for %s\n' "$(hostname)" "$(date +%F)"
  printf 'MIME-Version: 1.0\nContent-Type: text/html; charset=UTF-8\n\n'
  /usr/local/bin/server-health-report --format html
} | /usr/sbin/sendmail -t
```

```cron
30 6 * * 1-5 /usr/local/bin/health-mail
```

Or let the alert hook do it, so a mail goes out only when needed:

```sh
FORMAT=html
ALERT_CMD='{ printf "To: ops@example.com\nSubject: [%s] %s\nMIME-Version: 1.0\nContent-Type: text/html; charset=UTF-8\n\n" "$HEALTH_STATUS" "$HEALTH_HOST"; cat; } | /usr/sbin/sendmail -t'
```

**Weekly certificate report for several domains:**

```cron
0 8 * * 1 /usr/local/bin/server-health-report --checks ssl --ssl example.com,shop.example.com,mail.example.com:993 --quiet
```

**Keep the latest HTML report on an internal status page:**

```cron
*/10 * * * * /usr/local/bin/server-health-report -f html -o /var/www/status/health.html.tmp; mv /var/www/status/health.html.tmp /var/www/status/health.html
```

**As a Nagios / Icinga / Zabbix check.** The exit codes follow the plugin convention:

```sh
/usr/local/bin/server-health-report --quiet --checks disks,inodes,services
```

**Before and after a deploy:**

```sh
server-health-report --checks services,systemd,disks --quiet || {
  echo "server not healthy, not deploying" >&2; exit 1; }
```

**systemd timer instead of cron:**

```ini
# /etc/systemd/system/health-report.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/server-health-report --quiet
SuccessExitStatus=1 2

# /etc/systemd/system/health-report.timer
[Timer]
OnCalendar=*:0/15
[Install]
WantedBy=timers.target
```

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | OK: every check passed |
| `1` | WARN: at least one warning, nothing critical |
| `2` | CRIT: at least one critical problem |
| `3` | UNKNOWN: bad option, unreadable or invalid config, output file not writable |

The exit code reflects the checks even when `--quiet` hides the report or an alert hook fails.

## Security notes

- **Read-only.** The script runs `df`, `ps`, `systemctl --failed`, `systemctl is-active`, `openssl s_client` and `apt-get -s`. It does not restart, install or change anything. `apt-get -s` only simulates an upgrade.
- **No root needed** for most checks. Run it as an unprivileged user when you can. Some `df` mounts and process owners may be hidden from unprivileged users.
- **The config file is never executed.** It is parsed line by line as `KEY=VALUE`. Unknown keys are rejected. A world-writable config file is refused, because `ALERT_CMD` runs whatever it contains. Keep it `root:root` and mode `600`, and keep webhook URLs or tokens in it (or in a separate root-only file) rather than on the command line, where `ps` can show them.
- **`ALERT_CMD` is a shell command** run by the same user as the script. Anyone who can set it (config file, `HEALTH_ALERT_CMD` in the environment) can run commands as that user. Do not let untrusted users set the environment of a privileged cron job.
- **Reports can reveal details** such as process names, users, mount points and host names. Treat emailed reports as internal, and do not publish the HTML file on a public web server.
- **Certificate checks connect out** to each listed host and port with `openssl s_client`, with SNI and a timeout. No data is sent beyond the TLS handshake.
- **Temporary files.** The alert copy of the report is created with `mktemp` (mode 600) in `$TMPDIR` and deleted after the hook finishes.

## Troubleshooting

**Every certificate says "could not fetch the certificate".** Run `openssl s_client -connect example.com:443 -servername example.com </dev/null` by hand. Common causes: outbound 443 blocked by a firewall, DNS not resolving on the server, or a port that needs STARTTLS (25, 587, 143). STARTTLS is not supported, so use the implicit TLS ports instead (465, 993, 995).

**"cannot parse the expiry date".** Certificate dates are parsed with GNU `date -d`. Busybox and BSD `date` cannot do it. Install coreutils.

**Services says "no MySQL/MariaDB, Nginx or PHP-FPM found" but they are installed.** Auto-detection looks for `mysql`, `mysqld`, `mariadb`, `nginx` and `php*-fpm` service units. For other names, list them: `SERVICES="nginx percona-server php-fpm"`.

**A service shows CRIT although it is intentionally stopped.** Disable it (`systemctl disable ...`) and it is shown as information. Or list only the services you care about in `SERVICES`.

**A mount I do not care about keeps warning.** Give it its own thresholds in `DISK_THRESHOLDS`, or exclude it with `DISK_EXCLUDE_MOUNTS`, for example `'^/(dev|proc|sys|run|snap)(/|$)|^/media/'`.

**Cron runs it but nothing arrives.** Cron uses a minimal `PATH`. Use the full path to the script, set `MAILTO`, and check that local mail works (`echo test | mail -s test you@example.com`). With `--quiet`, a healthy run prints nothing, which is expected.

**Load is CRIT on a big machine that feels fine.** Thresholds are per CPU (load / CPU count). Raise `LOAD_WARN`/`LOAD_CRIT` for batch servers that run hot by design.

**"refusing to use world-writable config file".** `chmod 600` the config file.

**"unknown setting X".** The key is misspelled or not supported. See the configuration table above.

## FAQ

### Is Server Health Report free?

Yes. It is a single bash file under the MIT licence, with no agent, no daemon and no dependencies beyond standard Linux tools.

### Which Linux distributions does it support?

It is written for Debian/Ubuntu and RHEL-family servers with systemd and needs bash 4.2 or newer, GNU coreutils and procps `ps`. The `updates` check uses apt, so it only works on Debian and Ubuntu.

### Does it need root?

No, not for most checks. It only reads system information and never restarts, installs or changes anything; some `df` mounts and process owners may be hidden from unprivileged users.

### How do I get an email only when something is wrong?

Run it from cron with `--quiet`: it prints nothing when every check passes, so cron only mails a report when there is a WARN or CRIT. You can also set `ALERT_CMD` to run mail, a chat webhook or a pager command. See [Alert hook](#alert-hook) and [Recipes](#recipes).

### Can it check SSL certificate expiry?

Yes. Pass `--ssl example.com,mail.example.com:993` (or set `SSL_DOMAINS`) and it warns or goes critical when a certificate is close to expiry, expired or unreachable. STARTTLS ports are not supported; use the implicit TLS ports.

### Does it work with Nagios or other monitoring tools?

It uses Nagios-style exit codes: `0` OK, `1` WARN, `2` CRIT and `3` UNKNOWN, so a monitoring agent or a deploy script can act on the result. See [Exit codes](#exit-codes).

## Development

Tests use [bats](https://github.com/bats-core/bats-core) and never touch the host they run on. `/proc` is replaced with fixture files under `test/fixtures`. `df`, `ps`, `systemctl`, `pgrep`, `openssl`, `apt-get` and `apt-check` are replaced with stubs from `test/stubs`, placed first on `PATH`. Time and host name are fixed through `HEALTH_NOW` and `HEALTH_HOSTNAME`.

```sh
npx bats test/                 # or: bats test/
npx bats -f "ssl" test/        # one group of tests
bash -n server-health-report.sh
shellcheck server-health-report.sh test/stubs/*
```

## License

[MIT](LICENSE) (c) 2026 Muhammad Asim Saleem. https://www.asimsaleem.dev
