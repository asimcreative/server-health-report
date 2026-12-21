#!/usr/bin/env bats
#
# Tests for server-health-report.sh. No real server is inspected: /proc is
# replaced by files in test/fixtures and system commands by the stubs in
# test/stubs (put first on PATH).
#
# Run: npx bats test/        (or: bats test/)

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    SCRIPT="$REPO/server-health-report.sh"
    FIX="$REPO/test/fixtures"
    T="$BATS_TEST_TMPDIR"

    # Copy stubs and mark them executable: a Windows checkout may not keep the bit.
    STUBS="$T/stubs"
    mkdir -p "$STUBS"
    cp "$REPO/test/stubs/"* "$STUBS/"
    chmod +x "$STUBS"/*
    export PATH="$STUBS:$PATH"

    export HEALTH_PROC_DIR="$FIX/proc"
    export HEALTH_OS_RELEASE="$FIX/os-release"
    export HEALTH_HOSTNAME="web1.example.com"
    export HEALTH_NOW=1797415200 # 2026-12-16 10:00:00 UTC
    export TZ=UTC
    export HEALTH_CONFIG="$T/none.conf"
    : >"$HEALTH_CONFIG"
    export STUB_DF_K="$FIX/df-k.txt"
    export STUB_DF_I="$FIX/df-i.txt"
    export STUB_PS="$FIX/ps.txt"
    export STUB_APT_SIM="$FIX/apt-upgrade-sim.txt"
    export HEALTH_APT_CHECK="$T/no-apt-check"
    export HEALTH_REBOOT_FILE="$T/reboot-required"
    export STUB_LOG="$T/stub.log"
    : >"$STUB_LOG"
}

write_config() {
    printf '%s\n' "$@" >"$T/test.conf"
    chmod 600 "$T/test.conf"
}

@test "script has valid bash syntax" {
    run bash -n "$SCRIPT"
    [ "$status" -eq 0 ]
}

@test "--help and --version" {
    run bash "$SCRIPT" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: server-health-report"* ]]
    run bash "$SCRIPT" --version
    [ "$status" -eq 0 ]
    [ "$output" = "server-health-report 1.0.1" ]
}

@test "system and memory on a healthy host" {
    run bash "$SCRIPT" --checks system,memory
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == "Server health report: web1.example.com" ]]
    [[ "${lines[1]}" == "Status: OK" ]]
    [[ "${lines[2]}" == "Checked: 2026-12-16 10:00:00 +0000" ]]
    [[ "$output" == *"       OS                   Ubuntu 24.04.1 LTS"* ]]
    [[ "$output" == *"       Kernel               Linux 6.8.0-49-generic"* ]]
    [[ "$output" == *"       Uptime               14d 6h 56m"* ]]
    [[ "$output" == *"       CPUs                 4"* ]]
    [[ "$output" == *"[ OK ] Load average         0.52 0.61 0.70 (5 min: 0.15 per CPU)"* ]]
    [[ "$output" == *"[ OK ] RAM                  50% used (3.8G of 7.7G, 3.8G available)"* ]]
    [[ "$output" == *"[ OK ] Swap                 0% used (0K of 2.0G)"* ]]
    [[ "$output" != *"Problems:"* ]]
}

@test "busy host: load, RAM (no MemAvailable) and swap are critical" {
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    run bash "$SCRIPT" --checks system,memory
    [ "$status" -eq 2 ]
    [[ "${lines[1]}" == "Status: CRIT (3 critical, 0 warning)" ]]
    [[ "$output" == *"[CRIT] Load average         9.10 8.40 7.95 (5 min: 2.10 per CPU)"* ]]
    [[ "$output" == *"[CRIT] RAM                  95% used"* ]]
    [[ "$output" == *"[CRIT] Swap                 90% used"* ]]
    [[ "$output" == *"Problems:"* ]]
    [[ "$output" == *"  - CRIT RAM: 95% used"* ]]
}

@test "thresholds from the config file, environment and flags" {
    write_config '# comment' 'MEM_WARN=40   # inline comment' 'MEM_CRIT="60"' "REPORT_TITLE='Nightly check'"
    run bash "$SCRIPT" -c "$T/test.conf" --checks memory
    [ "$status" -eq 1 ]
    [[ "${lines[0]}" == "Nightly check: web1.example.com" ]]
    [[ "$output" == *"[WARN] RAM"* ]]

    HEALTH_MEM_WARN=90 HEALTH_MEM_CRIT=99 run bash "$SCRIPT" -c "$T/test.conf" --checks memory
    [ "$status" -eq 0 ]
}

@test "config errors exit 3 with the line number" {
    write_config 'MEM_WARN=80' 'MEM_WRAN=90'
    run bash "$SCRIPT" -c "$T/test.conf"
    [ "$status" -eq 3 ]
    [[ "$output" == *"line 2: unknown setting MEM_WRAN"* ]]

    write_config 'this is not a setting'
    run bash "$SCRIPT" -c "$T/test.conf"
    [ "$status" -eq 3 ]
    [[ "$output" == *"line 1: expected KEY=VALUE"* ]]

    write_config 'MEM_WARN=90' 'MEM_CRIT=80'
    run bash "$SCRIPT" -c "$T/test.conf"
    [ "$status" -eq 3 ]
    [[ "$output" == *"MEM_WARN (90) must not be above MEM_CRIT (80)"* ]]
}

@test "the config file is read, never executed" {
    write_config 'REPORT_TITLE=$(touch '"$T"'/pwned)' 'MEM_WARN=80'
    run bash "$SCRIPT" -c "$T/test.conf" --checks system
    [ "$status" -eq 0 ]
    [ ! -e "$T/pwned" ]
    [[ "${lines[0]}" == *'$(touch'* ]]
}

@test "usage errors exit 3" {
    run bash "$SCRIPT" --bogus
    [ "$status" -eq 3 ]
    [[ "$output" == *"unknown option '--bogus'"* ]]
    run bash "$SCRIPT" --format pdf
    [ "$status" -eq 3 ]
    run bash "$SCRIPT" --checks system,nonsense
    [ "$status" -eq 3 ]
    [[ "$output" == *"unknown check 'nonsense'"* ]]
}

@test "--quiet prints nothing when OK and the full report otherwise" {
    run bash "$SCRIPT" --quiet --checks memory
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    run bash "$SCRIPT" --quiet --checks memory
    [ "$status" -eq 2 ]
    [[ "$output" == *"[CRIT] RAM"* ]]
}

@test "--output writes the report to a file" {
    run bash "$SCRIPT" --checks system -o "$T/report.txt"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    grep -q '^Server health report: web1.example.com$' "$T/report.txt"
}

@test "disks: pseudo filesystems skipped, duplicates removed, thresholds applied" {
    run bash "$SCRIPT" --checks disks
    [ "$status" -eq 2 ]
    [[ "$output" == *"[ OK ] /                    45% used (20G of 48G, 25G free) on /dev/sda1"* ]]
    [[ "$output" == *"[CRIT] /var/lib/mysql       95% used (88G of 98G, 4.8G free) on /dev/sdb1"* ]]
    [[ "$output" == *"[WARN] /srv/backup files    87% used"* ]]
    [[ "$output" != *"/dev/shm"* ]]
    [[ "$output" != *"/snap/"* ]]
    [[ "$output" != *"overlay"* ]]
    [ "$(grep -c ' on /dev/sda1$' <<<"$output")" -eq 1 ]
}

@test "disks: per-mount thresholds override the defaults" {
    write_config 'DISK_THRESHOLDS="/var/lib/mysql=96:99 /=40:50"'
    run bash "$SCRIPT" -c "$T/test.conf" --checks disks
    [ "$status" -eq 1 ]
    [[ "$output" == *"[ OK ] /var/lib/mysql"* ]]
    [[ "$output" == *"[WARN] /                    45% used"* ]]
    write_config 'DISK_THRESHOLDS="/var/lib/mysql=96:99"' 'DISK_WARN=95' 'DISK_CRIT=99'
    run bash "$SCRIPT" -c "$T/test.conf" --checks disks
    [ "$status" -eq 0 ]
    write_config 'DISK_THRESHOLDS="mysql=1:2"'
    run bash "$SCRIPT" -c "$T/test.conf" --checks disks
    [ "$status" -eq 3 ]
    [[ "$output" == *"must look like /mount=WARN:CRIT"* ]]
    write_config 'DISK_THRESHOLDS="/backup=95:80"'
    run bash "$SCRIPT" -c "$T/test.conf" --checks disks
    [ "$status" -eq 3 ]
    [[ "$output" == *"DISK_THRESHOLDS entry '/backup=95:80': WARN (95) must not be above CRIT (80)"* ]]
}

@test "inodes: filesystems without inode counts are skipped" {
    run bash "$SCRIPT" --checks inodes
    [ "$status" -eq 2 ]
    [[ "$output" == *"[ OK ] /                    10% used (312.3K of 3.2M inodes)"* ]]
    [[ "$output" == *"[CRIT] /var/lib/mysql       92% used (6.0M of 6.6M inodes)"* ]]
    [[ "$output" != *"/srv/backup files"* ]]
}

@test "a failing df is reported instead of crashing" {
    STUB_DF_FAIL=1 run bash "$SCRIPT" --checks disks
    [ "$status" -eq 1 ]
    [[ "$output" == *"[WARN] Disks                df returned no usable filesystems"* ]]
}

@test "top processes by CPU and by memory" {
    run bash "$SCRIPT" --checks processes
    [ "$status" -eq 0 ]
    [[ "$output" == *"== Top processes by CPU =="* ]]
    cpu_first=$(grep -A1 'by CPU ==' <<<"$output" | tail -n 1)
    [[ "$cpu_first" == *"node                 88.0% CPU, 3.1% MEM (pid 2001, deploy)"* ]]
    mem_first=$(grep -A1 'by memory ==' <<<"$output" | tail -n 1)
    [[ "$mem_first" == *"java                 41.0% MEM, 0.0% CPU (pid 3100, root)"* ]]
    [ "$(grep -c '% CPU, ' <<<"$output")" -eq 5 ]
    HEALTH_TOP_N=2 run bash "$SCRIPT" --checks processes
    [ "$(grep -c '% CPU, ' <<<"$output")" -eq 2 ]
}

@test "systemd: failed units are warnings, a clean host is OK" {
    STUB_FAILED_UNITS="$FIX/systemctl-failed.txt" run bash "$SCRIPT" --checks systemd
    [ "$status" -eq 1 ]
    [[ "$output" == *"[WARN] certbot.service      failed"* ]]
    [[ "$output" == *"[WARN] php8.3-fpm.service   failed"* ]]
    run bash "$SCRIPT" --checks systemd
    [ "$status" -eq 0 ]
    [[ "$output" == *"[ OK ] Failed units         none"* ]]
    STUB_NO_PLAIN=1 STUB_FAILED_UNITS="$FIX/systemctl-failed.txt" run bash "$SCRIPT" --checks systemd
    [[ "$output" == *"[WARN] certbot.service"* ]]
}

@test "systemd: missing or not running is information, not an error" {
    STUB_SYSTEMD_DOWN=1 run bash "$SCRIPT" --checks systemd
    [ "$status" -eq 0 ]
    [[ "$output" == *"Failed units         systemd not available: System has not been booted"* ]]
    HEALTH_SYSTEMCTL=/nonexistent/systemctl run bash "$SCRIPT" --checks systemd
    [ "$status" -eq 0 ]
    [[ "$output" == *"systemctl not found"* ]]
}

@test "services: auto-detects MySQL/MariaDB, Nginx and PHP-FPM units" {
    export STUB_UNIT_FILES="cron.service mariadb.service mysql.service:alias mysqld.service:alias nginx.service php8.3-fpm.service php8.1-fpm.service:disabled ssh.service"
    export STUB_ACTIVE_UNITS="mariadb nginx cron"
    run bash "$SCRIPT" --checks services
    [ "$status" -eq 2 ]
    [[ "$output" == *"[ OK ] mariadb              active"* ]]
    [[ "$output" == *"[ OK ] nginx                active"* ]]
    [[ "$output" == *"[CRIT] php8.3-fpm           inactive"* ]]
    [[ "$output" == *"       php8.1-fpm           inactive (disabled)"* ]]
    [[ "$output" != *"mysql "* ]]
    [[ "$output" != *"cron"* ]]
}

@test "services: explicit list, and process fallback without systemd" {
    export STUB_UNIT_FILES="nginx.service redis-server.service"
    export STUB_ACTIVE_UNITS="nginx"
    HEALTH_SERVICES="nginx,redis-server" run bash "$SCRIPT" --checks services
    [ "$status" -eq 2 ]
    [[ "$output" == *"[ OK ] nginx                active"* ]]
    [[ "$output" == *"[CRIT] redis-server         inactive"* ]]

    export STUB_SYSTEMD_DOWN=1
    STUB_PROCS="nginx php-fpm:master" run bash "$SCRIPT" --checks services
    [ "$status" -eq 0 ]
    [[ "$output" == *"[ OK ] nginx                running"* ]]
    [[ "$output" == *"[ OK ] php-fpm              running"* ]]
    STUB_PROCS="" run bash "$SCRIPT" --checks services
    [[ "$output" == *"no MySQL/MariaDB, Nginx or PHP-FPM found"* ]]
    STUB_PROCS="nginx" HEALTH_SERVICES="nginx mysqld" run bash "$SCRIPT" --checks services
    [ "$status" -eq 2 ]
    [[ "$output" == *"[CRIT] mysqld               not running"* ]]
}

@test "ssl: days left, warning and critical windows, expired and unreachable" {
    export STUB_SSL_DATES="$FIX/ssl-dates.txt"
    run bash "$SCRIPT" --checks ssl --ssl "ok.example.com,soon.example.com urgent.example.com:8443,old.example.com,down.example.com,weird.example.com"
    [ "$status" -eq 2 ]
    [[ "$output" == *"== TLS certificates =="* ]]
    [[ "$output" == *"[ OK ] ok.example.com          expires in 90 days (2027-03-16)"* ]]
    [[ "$output" == *"[WARN] soon.example.com        expires in 14 days (2026-12-30)"* ]]
    [[ "$output" == *"[CRIT] urgent.example.com:8443 expires in 3 days (2026-12-19)"* ]]
    [[ "$output" == *"[CRIT] old.example.com         EXPIRED on 2026-12-01"* ]]
    [[ "$output" == *"[WARN] down.example.com        could not fetch the certificate"* ]]
    [[ "$output" == *"[WARN] weird.example.com       cannot parse the expiry date 'sometime next year'"* ]]
    grep -q -- '-servername urgent.example.com -connect urgent.example.com:8443' "$STUB_LOG"
}

@test "text: the label column widens for long labels, up to 40 characters" {
    export STUB_SSL_DATES="$FIX/ssl-dates.txt"
    long="a-very-long-subdomain-name-for-testing.example.com"
    run bash "$SCRIPT" --checks memory,ssl --ssl "ok.example.com,$long"
    # other sections keep the 20 column default
    [[ "$output" == *"[ OK ] RAM                  50% used"* ]]
    # the longest label is wider than 40, so the column stops at 40
    [[ "$output" == *"[ OK ] ok.example.com                           expires in 90 days"* ]]
    [[ "$output" == *"[WARN] $long could not fetch the certificate"* ]]
}

@test "ssl: thresholds from config, no domains means no section, bad entries rejected" {
    export STUB_SSL_DATES="$FIX/ssl-dates.txt"
    write_config 'SSL_DOMAINS="soon.example.com"' 'SSL_WARN_DAYS=10' 'SSL_CRIT_DAYS=5'
    run bash "$SCRIPT" -c "$T/test.conf" --checks ssl
    [ "$status" -eq 0 ]
    [[ "$output" == *"[ OK ] soon.example.com"* ]]
    run bash "$SCRIPT" --checks ssl
    [ "$status" -eq 0 ]
    [[ "$output" != *"TLS certificates"* ]]
    run bash "$SCRIPT" --checks ssl --ssl "https://example.com/"
    [ "$status" -eq 3 ]
    [[ "$output" == *"is not a host or host:port"* ]]
}

@test "updates: off by default, counted from an apt-get simulation when enabled" {
    run bash "$SCRIPT"
    [[ "$output" != *"== Updates =="* ]]
    run bash "$SCRIPT" --checks updates
    [ "$status" -eq 1 ]
    [[ "$output" == *"[WARN] Security updates     2 pending"* ]]
    [[ "$output" == *"       All updates          4 pending"* ]]
    grep -q 'apt-get -s -o Debug::NoLocking=true upgrade' "$STUB_LOG"
    write_config 'UPDATES_WARN=3'
    run bash "$SCRIPT" -c "$T/test.conf" --checks updates
    [ "$status" -eq 0 ]
    [[ "$output" == *"[ OK ] Security updates     2 pending"* ]]
}

@test "updates: a package named ...security... is not a security update" {
    cat >"$T/sim.txt" <<'SIM'
Inst libmodsecurity3 [3.0.9-1] (3.0.9-1+deb12u1 Debian:12.8/stable [amd64])
Inst openssl [3.0.11-1~deb12u2] (3.0.15-1~deb12u1 Debian-Security:12/stable-security [amd64])
Inst curl [8.5.0-2ubuntu10.5] (8.5.0-2ubuntu10.6 Ubuntu:24.04/noble-updates, Ubuntu:24.04/noble-security [amd64])
SIM
    STUB_APT_SIM="$T/sim.txt" run bash "$SCRIPT" --checks updates
    [ "$status" -eq 1 ]
    [[ "$output" == *"[WARN] Security updates     2 pending"* ]]
    [[ "$output" == *"       All updates          3 pending"* ]]
}

@test "updates: Ubuntu apt-check, reboot-required flag and failures" {
    cp "$STUBS/apt-check" "$T/no-apt-check"
    touch "$HEALTH_REBOOT_FILE"
    STUB_APT_CHECK='17;0' run bash "$SCRIPT" --check-updates --checks updates
    [ "$status" -eq 1 ]
    [[ "$output" == *"[ OK ] Security updates     0 pending"* ]]
    [[ "$output" == *"       All updates          17 pending"* ]]
    [[ "$output" == *"[WARN] Reboot               required to finish installed updates"* ]]
    rm -f "$T/no-apt-check" "$HEALTH_REBOOT_FILE"
    STUB_APT_FAIL=1 run bash "$SCRIPT" --checks updates
    [ "$status" -eq 1 ]
    [[ "$output" == *"apt-get -s upgrade failed"* ]]
    write_config 'CHECK_UPDATES=1'
    run bash "$SCRIPT" -c "$T/test.conf" --checks system,updates
    [[ "$output" == *"== Updates =="* ]]
}

@test "html: a complete, escaped email body with status colours" {
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    export HEALTH_HOSTNAME='web<1>&"co"'
    run bash "$SCRIPT" --format html --checks system,memory,disks
    [ "$status" -eq 2 ]
    [[ "${lines[0]}" == "<!DOCTYPE html>" ]]
    [[ "$output" == *"</body></html>" ]]
    [[ "$output" == *"Server health report: web&lt;1&gt;&amp;&quot;co&quot;</div>"* ]]
    [[ "$output" != *"web<1>"* ]]
    [[ "$output" == *"background:#cf222e;color:#ffffff;"* ]]
    [[ "$output" == *"Status: CRIT (4 critical, 1 warning)"* ]]
    [[ "$output" == *"<li>CRIT /var/lib/mysql: 95% used"* ]]
    [[ "$output" == *">Swap</td><td"*"90% used (922M of 1.0G)</td>"* ]]
    [ "$(grep -o '<table ' <<<"$output" | wc -l)" -eq 3 ]
    [ "$(grep -o '<tr>' <<<"$output" | wc -l)" -eq 11 ]
}

@test "html: a healthy host gets a green header and no problem list" {
    HEALTH_FORMAT=html run bash "$SCRIPT" --checks memory
    [ "$status" -eq 0 ]
    [[ "$output" == *"background:#1a7f37;color:#ffffff;"* ]]
    [[ "$output" == *"Status: OK</div>"* ]]
    [[ "$output" != *"Problems"* ]]
}

@test "alert: runs ALERT_CMD with the report and status variables" {
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    cat >"$T/alert.sh" <<'SH'
cat >"$OUT/alert-body.txt"
printf '%s|%s|%s|%s\n' "$HEALTH_STATUS" "$HEALTH_HOST" "$HEALTH_SUMMARY" "$HEALTH_REPORT_FORMAT" >"$OUT/alert-env.txt"
printf '%s\n' "$HEALTH_PROBLEMS" >"$OUT/alert-problems.txt"
test -f "$HEALTH_REPORT_FILE" && echo "$HEALTH_REPORT_FILE" >"$OUT/alert-file.txt"
SH
    export OUT="$T"
    write_config "ALERT_CMD=\"sh $T/alert.sh\""
    run bash "$SCRIPT" -c "$T/test.conf" --checks system,memory
    [ "$status" -eq 2 ]
    [ "$(cat "$T/alert-env.txt")" = "CRIT|web1.example.com|CRIT (3 critical, 0 warning)|text" ]
    grep -q '^Server health report: web1.example.com$' "$T/alert-body.txt"
    grep -q "^CRIT RAM: " "$T/alert-problems.txt"
    [ "$(wc -l <"$T/alert-problems.txt")" -eq 3 ]
    # the temporary report file is removed afterwards
    [ ! -e "$(cat "$T/alert-file.txt")" ]
}

@test "alert: ALERT_ON decides the level, a healthy host never alerts" {
    export HEALTH_ALERT_CMD="echo fired >> \"$T/fired.txt\""
    run bash "$SCRIPT" --checks memory
    [ "$status" -eq 0 ]
    [ ! -e "$T/fired.txt" ]

    HEALTH_MEM_WARN=40 run bash "$SCRIPT" --checks memory
    [ "$status" -eq 1 ]
    [ "$(cat "$T/fired.txt")" = "fired" ]

    rm -f "$T/fired.txt"
    HEALTH_MEM_WARN=40 HEALTH_ALERT_ON=crit run bash "$SCRIPT" --checks memory
    [ "$status" -eq 1 ]
    [ ! -e "$T/fired.txt" ]

    HEALTH_ALERT_ON=sometimes run bash "$SCRIPT" --checks memory
    [ "$status" -eq 3 ]
    [[ "$output" == *"ALERT_ON must be warn or crit"* ]]
}

@test "alert: a failing command is reported but keeps the check's exit code" {
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    HEALTH_ALERT_CMD='echo "mail server down" >&2; exit 4' run bash "$SCRIPT" --checks memory
    [ "$status" -eq 2 ]
    [[ "$output" == *"mail server down"* ]]
    [[ "$output" == *"alert command failed with exit code 4"* ]]
}

@test "alert: is still sent when the report cannot be written to disk" {
    write_config "ALERT_CMD='cat >$T/alert-body.txt; echo \"file=[\$HEALTH_REPORT_FILE]\" >$T/alert-file.txt'"
    export HEALTH_PROC_DIR="$FIX/proc-busy"

    # No usable temporary directory.
    TMPDIR="$T/missing" run bash "$SCRIPT" -c "$T/test.conf" --checks memory
    [ "$status" -eq 2 ]
    [[ "$output" == *"HEALTH_REPORT_FILE is empty"* ]]
    grep -q '^Server health report: web1.example.com$' "$T/alert-body.txt"
    [ "$(cat "$T/alert-file.txt")" = "file=[]" ]

    # --output cannot be written: exit 3, but the alert goes out first.
    rm "$T/alert-body.txt"
    run bash "$SCRIPT" -c "$T/test.conf" --checks memory --output "$T/missing/report.txt"
    [ "$status" -eq 3 ]
    [[ "$output" == *"cannot write $T/missing/report.txt"* ]]
    grep -q '^Server health report: web1.example.com$' "$T/alert-body.txt"
}

@test "--dry-run prints the report but skips --output and the alert" {
    export HEALTH_PROC_DIR="$FIX/proc-busy"
    export HEALTH_ALERT_CMD="echo fired > \"$T/fired.txt\""
    run bash "$SCRIPT" --dry-run --checks memory -o "$T/report.txt"
    [ "$status" -eq 2 ]
    [ ! -e "$T/fired.txt" ]
    [ ! -e "$T/report.txt" ]
    [[ "$output" == *"Status: CRIT"* ]]
    [[ "$output" == *"dry run: printing instead of writing $T/report.txt"* ]]
    [[ "$output" == *"dry run: status CRIT, would run alert command"* ]]
}

@test "the example config file is valid and matches the defaults" {
    cp "$REPO/server-health-report.conf.example" "$T/example.conf"
    chmod 600 "$T/example.conf"
    run bash "$SCRIPT" -c "$T/example.conf" --checks system,memory,disks
    [ "$status" -eq 2 ]
    default_output=$(bash "$SCRIPT" --checks system,memory,disks || true)
    [ "$output" = "$default_output" ]
    # every setting in the script is documented in the example
    keys=$(sed -n '/^CONFIG_KEYS=(/,/^)/p' "$SCRIPT" | sed '1d;$d' | tr -s ' \n' '\n' | sed '/^$/d')
    [ "$(wc -w <<<"$keys")" -eq 26 ]
    for key in $keys; do
        grep -Eq "^#? ?$key=" "$T/example.conf" || { echo "missing $key"; return 1; }
    done
}
