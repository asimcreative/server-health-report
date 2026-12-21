#!/usr/bin/env bash
#
# server-health-report: a one-shot health report for Linux servers.
# Load, memory, disks, inodes, processes, systemd, updates, TLS certificates
# and service status, as plain text or an HTML email body. Cron friendly.
#
# https://github.com/asimcreative/server-health-report  (MIT License)

set -u
set -o pipefail
# Parseable output from ps, df, sort and awk (decimal point, English words).
export LC_ALL=C

VERSION="1.0.2"
PROG="server-health-report"

# Exit codes follow the Nagios plugin convention.
EXIT_OK=0
EXIT_WARN=1
EXIT_CRIT=2
EXIT_UNKNOWN=3

# Settings accepted in the config file (KEY=VALUE) and as HEALTH_<KEY>
# environment variables. Precedence: defaults < config file < environment < flags.
CONFIG_KEYS=(
    FORMAT REPORT_TITLE CHECKS
    LOAD_WARN LOAD_CRIT MEM_WARN MEM_CRIT SWAP_WARN SWAP_CRIT
    DISK_WARN DISK_CRIT DISK_THRESHOLDS DISK_EXCLUDE_FS DISK_EXCLUDE_MOUNTS
    INODE_WARN INODE_CRIT TOP_N SERVICES
    SSL_DOMAINS SSL_WARN_DAYS SSL_CRIT_DAYS SSL_TIMEOUT
    CHECK_UPDATES UPDATES_WARN ALERT_CMD ALERT_ON
)

usage() {
    cat <<EOF
$PROG $VERSION
One-shot health report for a Linux server, as text or an HTML email body.

Usage: $PROG [options]

Options:
  -f, --format text|html   output format (default: text)
  -c, --config FILE        KEY=VALUE settings file
                           (default: /etc/server-health-report.conf if present)
      --checks LIST        checks to run, comma separated (default: all but updates):
                           $ALL_CHECKS
      --ssl LIST           certificates to check: "example.com,api.example.com:8443"
      --services LIST      services to check (default: auto-detect)
      --check-updates      also count pending apt (security) updates
  -o, --output FILE        write the report to FILE instead of stdout
  -q, --quiet              print nothing when every check is OK
  -n, --dry-run            run the checks and print the report, but do not
                           write --output or run ALERT_CMD
  -h, --help               show this help
  -V, --version            show the version

Exit codes: 0 OK, 1 WARN, 2 CRIT, 3 UNKNOWN (usage or config error).
EOF
}

die() {
    printf '%s: %s\n' "$PROG" "$*" >&2
    exit "$EXIT_UNKNOWN"
}

warn() {
    printf '%s: %s\n' "$PROG" "$*" >&2
}

# ---------------------------------------------------------------- settings

ALL_CHECKS="system,memory,disks,inodes,processes,systemd,services,ssl,updates"
DEFAULT_CHECKS="system,memory,disks,inodes,processes,systemd,services,ssl"

set_defaults() {
    FORMAT=text
    REPORT_TITLE="Server health report"
    CHECKS=$DEFAULT_CHECKS
    LOAD_WARN=1.0 # 5-minute load average per CPU
    LOAD_CRIT=2.0
    MEM_WARN=85 # percent of RAM in use (excluding cache)
    MEM_CRIT=95
    SWAP_WARN=50
    SWAP_CRIT=80
    DISK_WARN=80 # percent used per mount
    DISK_CRIT=90
    DISK_THRESHOLDS="" # per mount: "/var/lib/mysql=70:85 /backup=95:98"
    DISK_EXCLUDE_FS='^(tmpfs|devtmpfs|udev|overlay|shm|none|squashfs|efivarfs|cgroup2?)$'
    DISK_EXCLUDE_MOUNTS='^/(dev|proc|sys|run|snap)(/|$)|^/var/lib/docker/'
    INODE_WARN=80
    INODE_CRIT=90
    TOP_N=5 # processes listed by CPU and by memory
    # "auto" finds MySQL/MariaDB, Nginx and PHP-FPM; or list units/process
    # names to check, e.g. "nginx mysql php8.3-fpm redis-server"
    SERVICES=auto
    SSL_DOMAINS="" # "example.com www.example.com mail.example.com:993"
    SSL_WARN_DAYS=21
    SSL_CRIT_DAYS=7
    SSL_TIMEOUT=10 # seconds per certificate
    CHECK_UPDATES=0 # 1 adds the apt "updates" check to the default checks
    UPDATES_WARN=1  # pending security updates that make it a warning (0: never)
    ALERT_CMD=""    # shell command run when the status reaches ALERT_ON
    ALERT_ON=warn   # warn or crit
}

is_config_key() {
    local k
    for k in "${CONFIG_KEYS[@]}"; do [[ $k == "$1" ]] && return 0; done
    return 1
}

# Reads KEY=VALUE lines without executing anything (the file is never
# sourced). Values may be wrapped in single or double quotes; unquoted
# values may carry a trailing " # comment". Unknown keys are an error so
# that typos do not silently fall back to defaults.
load_config() {
    local file=$1 line key value n=0
    local re_kv='^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$'
    local re_dq='^"(.*)"[[:space:]]*(#.*)?$'
    local re_sq="^'(.*)'[[:space:]]*(#.*)?\$"
    [[ -f $file && -r $file ]] || die "cannot read config file $file"
    # A world-writable config would let any user choose ALERT_CMD.
    if [[ -n $(find "$file" -maxdepth 0 -perm -0002 2>/dev/null) ]]; then
        die "refusing to use world-writable config file $file"
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        [[ $line =~ $re_kv ]] || die "$file line $n: expected KEY=VALUE"
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}
        is_config_key "$key" || die "$file line $n: unknown setting $key"
        if [[ $value =~ $re_dq ]]; then
            value=${BASH_REMATCH[1]}
        elif [[ $value =~ $re_sq ]]; then
            value=${BASH_REMATCH[1]}
        else
            value=${value%%[[:space:]]#*}
            value=${value%"${value##*[![:space:]]}"}
        fi
        printf -v "$key" '%s' "$value"
    done <"$file"
}

apply_env() {
    local k v
    for k in "${CONFIG_KEYS[@]}"; do
        v="HEALTH_$k"
        if [[ -n ${!v+x} ]]; then printf -v "$k" '%s' "${!v}"; fi
    done
}

is_number() {
    [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]
}

validate_settings() {
    local pair w c
    case $FORMAT in text | html) ;; *) die "format must be text or html, not '$FORMAT'" ;; esac
    for pair in LOAD MEM SWAP DISK INODE; do
        w="${pair}_WARN"
        c="${pair}_CRIT"
        is_number "${!w}" || die "$w must be a number, not '${!w}'"
        is_number "${!c}" || die "$c must be a number, not '${!c}'"
        awk -v w="${!w}" -v c="${!c}" 'BEGIN { exit !(w <= c) }' || die "$w (${!w}) must not be above $c (${!c})"
    done
    [[ $TOP_N =~ ^[0-9]+$ ]] || die "TOP_N must be a whole number, not '$TOP_N'"
    [[ $UPDATES_WARN =~ ^[0-9]+$ ]] || die "UPDATES_WARN must be a whole number, not '$UPDATES_WARN'"
    [[ $CHECK_UPDATES == [01] ]] || die "CHECK_UPDATES must be 0 or 1, not '$CHECK_UPDATES'"
    case $ALERT_ON in warn | crit) ;; *) die "ALERT_ON must be warn or crit, not '$ALERT_ON'" ;; esac
    local key
    for key in SSL_WARN_DAYS SSL_CRIT_DAYS SSL_TIMEOUT; do
        [[ ${!key} =~ ^[0-9]+$ ]] || die "$key must be a whole number, not '${!key}'"
    done
    ((SSL_CRIT_DAYS <= SSL_WARN_DAYS)) || die "SSL_CRIT_DAYS ($SSL_CRIT_DAYS) must not be above SSL_WARN_DAYS ($SSL_WARN_DAYS)"
    local domain re_domain='^[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
    for domain in ${SSL_DOMAINS//,/ }; do
        [[ $domain =~ $re_domain ]] || die "SSL_DOMAINS entry '$domain' is not a host or host:port"
    done
    local item re_item='^/[^=]*=[0-9]+([.][0-9]+)?:[0-9]+([.][0-9]+)?$'
    for item in $DISK_THRESHOLDS; do
        [[ $item =~ $re_item ]] || die "DISK_THRESHOLDS entry '$item' must look like /mount=WARN:CRIT"
        w=${item##*=}
        c=${w#*:}
        w=${w%%:*}
        awk -v w="$w" -v c="$c" 'BEGIN { exit !(w <= c) }' ||
            die "DISK_THRESHOLDS entry '$item': WARN ($w) must not be above CRIT ($c)"
    done
    local check
    for check in ${CHECKS//,/ }; do
        [[ ,$ALL_CHECKS, == *",$check,"* ]] || die "unknown check '$check' (available: $ALL_CHECKS)"
    done
}

# ---------------------------------------------------------------- results

ROWS=()     # "section<TAB>status<TAB>label<TAB>value"
SECTIONS=() # in the order they were first used
PROBLEMS=() # "label: value" for every WARN/CRIT row
WORST=0     # 0 OK, 1 WARN, 2 CRIT

clean_field() {
    local v=${1//$'\t'/ }
    v=${v//$'\n'/ }
    v=${v//$'\r'/}
    [[ -n $v ]] || v="-"
    printf '%s' "$v"
}

# add_row SECTION STATUS LABEL VALUE   (STATUS: OK, WARN, CRIT or INFO)
add_row() {
    local section status=$2 label value s seen=0
    section=$(clean_field "$1")
    label=$(clean_field "$3")
    value=$(clean_field "$4")
    for s in "${SECTIONS[@]}"; do [[ $s == "$section" ]] && seen=1; done
    ((seen)) || SECTIONS+=("$section")
    ROWS+=("$section"$'\t'"$status"$'\t'"$label"$'\t'"$value")
    case $status in
        WARN)
            ((WORST < 1)) && WORST=1
            PROBLEMS+=("WARN $label: $value")
            ;;
        CRIT)
            WORST=2
            PROBLEMS+=("CRIT $label: $value")
            ;;
    esac
}

status_name() {
    case $1 in 0) echo OK ;; 1) echo WARN ;; *) echo CRIT ;; esac
}

# level VALUE WARN CRIT -> OK | WARN | CRIT (works with decimals)
level() {
    awk -v v="$1" -v w="$2" -v c="$3" 'BEGIN { if (v + 0 >= c + 0) print "CRIT"; else if (v + 0 >= w + 0) print "WARN"; else print "OK" }'
}

# human_kb KILOBYTES -> "1.5G"
human_kb() {
    awk -v k="$1" 'BEGIN {
        split("K M G T P", u, " "); i = 1; v = k + 0
        while (v >= 1023.5 && i < 5) { v /= 1024; i++ }
        if (i == 1) printf "%dK", v; else printf (v < 10 ? "%.1f%s" : "%.0f%s"), v, u[i]
    }'
}

human_duration() {
    local s=$1 d h m
    d=$((s / 86400))
    h=$((s % 86400 / 3600))
    m=$((s % 3600 / 60))
    if ((d > 0)); then
        printf '%dd %dh %dm' "$d" "$h" "$m"
    elif ((h > 0)); then
        printf '%dh %dm' "$h" "$m"
    else
        printf '%dm' "$m"
    fi
}

# ---------------------------------------------------------------- checks

os_name() {
    [[ -r $OS_RELEASE ]] || return 0
    sed -n 's/^PRETTY_NAME=//p' "$OS_RELEASE" | head -n 1 | tr -d '"'"'"
}

cpu_count() {
    local n=0
    if [[ -r $PROC/cpuinfo ]]; then n=$(grep -c '^processor' "$PROC/cpuinfo" 2>/dev/null); fi
    if [[ ${n:-0} -gt 0 ]]; then
        echo "$n"
    else
        nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1
    fi
}

check_system() {
    local s="System" os kernel up cpus l1 l5 l15 per
    add_row "$s" INFO "Host" "$HOST"
    os=$(os_name)
    [[ -n $os ]] && add_row "$s" INFO "OS" "$os"
    kernel=$(uname -sr 2>/dev/null)
    add_row "$s" INFO "Kernel" "${kernel:-unknown}"
    if [[ -r $PROC/uptime ]]; then
        up=$(awk '{ print int($1) }' "$PROC/uptime")
        add_row "$s" INFO "Uptime" "$(human_duration "$up")"
    fi
    cpus=$(cpu_count)
    add_row "$s" INFO "CPUs" "$cpus"
    if [[ -r $PROC/loadavg ]] && read -r l1 l5 l15 _ <"$PROC/loadavg"; then
        per=$(awk -v l="$l5" -v c="$cpus" 'BEGIN { printf "%.2f", l / (c > 0 ? c : 1) }')
        add_row "$s" "$(level "$per" "$LOAD_WARN" "$LOAD_CRIT")" "Load average" "$l1 $l5 $l15 (5 min: $per per CPU)"
    else
        add_row "$s" WARN "Load average" "cannot read $PROC/loadavg"
    fi
}

check_memory() {
    local s="Memory" total avail swt swf used pct
    if [[ ! -r $PROC/meminfo ]]; then
        add_row "$s" WARN "RAM" "cannot read $PROC/meminfo"
        return
    fi
    read -r total avail swt swf < <(awk '
        /^MemTotal:/ { t = $2 }
        /^MemAvailable:/ { a = $2; have = 1 }
        /^MemFree:/ { f = $2 }
        /^Buffers:/ { b = $2 }
        /^Cached:/ { c = $2 }
        /^SwapTotal:/ { st = $2 }
        /^SwapFree:/ { sf = $2 }
        END { if (!have) a = f + b + c; print t + 0, a + 0, st + 0, sf + 0 }' "$PROC/meminfo")
    if ((total > 0)); then
        used=$((total - avail))
        pct=$(((used * 100 + total / 2) / total))
        add_row "$s" "$(level "$pct" "$MEM_WARN" "$MEM_CRIT")" "RAM" \
            "${pct}% used ($(human_kb "$used") of $(human_kb "$total"), $(human_kb "$avail") available)"
    else
        add_row "$s" WARN "RAM" "MemTotal missing in $PROC/meminfo"
    fi
    if ((swt > 0)); then
        used=$((swt - swf))
        pct=$(((used * 100 + swt / 2) / swt))
        add_row "$s" "$(level "$pct" "$SWAP_WARN" "$SWAP_CRIT")" "Swap" \
            "${pct}% used ($(human_kb "$used") of $(human_kb "$swt"))"
    else
        add_row "$s" INFO "Swap" "none configured"
    fi
}

# df -P keeps one line per filesystem. Prints tab separated fields with the
# mount point last (it may contain spaces). $1 is -k (blocks) or -i (inodes).
df_rows() {
    df -P "$1" 2>/dev/null | awk 'NR > 1 && NF >= 6 {
        m = $6; for (i = 7; i <= NF; i++) m = m " " $i
        print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 "\t" m
    }'
}

# Prints "WARN CRIT" for a mount point, honouring DISK_THRESHOLDS.
disk_thresholds() {
    local item
    for item in $DISK_THRESHOLDS; do
        if [[ ${item%%=*} == "$1" ]]; then
            item=${item#*=}
            echo "${item%%:*} ${item#*:}"
            return
        fi
    done
    echo "$DISK_WARN $DISK_CRIT"
}

skip_mount() {
    [[ $1 =~ $DISK_EXCLUDE_FS || $2 =~ $DISK_EXCLUDE_MOUNTS ]]
}

check_disks() {
    local s="Disks" fs size used avail cap mount pct w c seen=" " rows=0
    while IFS=$'\t' read -r fs size used avail cap mount; do
        skip_mount "$fs" "$mount" && continue
        if ! [[ $size =~ ^[0-9]+$ ]] || ! ((size > 0)); then continue; fi
        [[ $seen == *" $mount "* ]] && continue # bind mounts show up twice
        seen+="$mount "
        pct=${cap%\%}
        [[ $pct =~ ^[0-9]+$ ]] || pct=$(((used * 100 + size - 1) / size))
        read -r w c < <(disk_thresholds "$mount")
        add_row "$s" "$(level "$pct" "$w" "$c")" "$mount" \
            "${pct}% used ($(human_kb "$used") of $(human_kb "$size"), $(human_kb "$avail") free) on $fs"
        rows=$((rows + 1))
    done < <(df_rows -k)
    ((rows > 0)) || add_row "$s" WARN "Disks" "df returned no usable filesystems"
}

human_count() {
    awk -v n="$1" 'BEGIN {
        if (n >= 1000000) printf "%.1fM", n / 1000000
        else if (n >= 1000) printf "%.1fK", n / 1000
        else printf "%d", n
    }'
}

check_inodes() {
    local s="Inodes" fs total used cap mount pct seen=" " rows=0
    while IFS=$'\t' read -r fs total used _ cap mount; do
        skip_mount "$fs" "$mount" && continue
        # btrfs, ZFS and some network filesystems do not report inodes.
        if ! [[ $total =~ ^[0-9]+$ ]] || ! ((total > 0)); then continue; fi
        [[ $seen == *" $mount "* ]] && continue
        seen+="$mount "
        pct=${cap%\%}
        [[ $pct =~ ^[0-9]+$ ]] || pct=$(((used * 100 + total - 1) / total))
        add_row "$s" "$(level "$pct" "$INODE_WARN" "$INODE_CRIT")" "$mount" \
            "${pct}% used ($(human_count "$used") of $(human_count "$total") inodes)"
        rows=$((rows + 1))
    done < <(df_rows -i)
    ((rows > 0)) || add_row "$s" INFO "Inodes" "no filesystem reports inode counts"
}

check_processes() {
    local list pid user cpu mem comm
    ((TOP_N > 0)) || return 0
    # Plain "ps -eo" works with procps and busybox; sorting is done here
    # because busybox ps has no --sort.
    if ! list=$(ps -eo pid=,user=,pcpu=,pmem=,comm= 2>/dev/null) || [[ -z $list ]]; then
        add_row "Processes" WARN "ps" "could not list processes"
        return
    fi
    while read -r pid user cpu mem comm; do
        add_row "Top processes by CPU" INFO "$comm" "${cpu}% CPU, ${mem}% MEM (pid $pid, $user)"
    done < <(sort -k3,3nr -k1,1n <<<"$list" | head -n "$TOP_N")
    while read -r pid user cpu mem comm; do
        add_row "Top processes by memory" INFO "$comm" "${mem}% MEM, ${cpu}% CPU (pid $pid, $user)"
    done < <(sort -k4,4nr -k1,1n <<<"$list" | head -n "$TOP_N")
}

has_systemctl() {
    command -v "$SYSTEMCTL" >/dev/null 2>&1
}

check_systemd() {
    local s="Systemd" out rc unit count=0
    if ! has_systemctl; then
        add_row "$s" INFO "Failed units" "systemctl not found (not a systemd host)"
        return
    fi
    out=$("$SYSTEMCTL" --failed --no-legend --plain 2>&1)
    rc=$?
    # systemd before v230 has no --plain
    if ((rc != 0)) && [[ $out == *plain* ]]; then
        out=$("$SYSTEMCTL" --failed --no-legend 2>&1)
        rc=$?
    fi
    if ((rc != 0)); then
        add_row "$s" INFO "Failed units" "systemd not available: ${out%%$'\n'*}"
        return
    fi
    while read -r unit; do
        [[ -n $unit ]] || continue
        add_row "$s" WARN "$unit" "failed"
        count=$((count + 1))
    done < <(awk '{ u = $1; if (u == "●" || u == "*" || u == "x") u = $2; if (u != "") print u }' <<<"$out")
    ((count > 0)) || add_row "$s" OK "Failed units" "none"
}

systemd_usable() {
    has_systemctl && "$SYSTEMCTL" list-unit-files --type=service --no-legend >/dev/null 2>&1
}

# Reports one systemd unit: active -> OK, enabled but not active -> CRIT,
# disabled and not active -> INFO (switched off on purpose).
report_unit() {
    local unit=$1 enabled=${2:-enabled} state
    state=$("$SYSTEMCTL" is-active "$unit" 2>/dev/null)
    state=${state%%$'\n'*}
    if [[ $state == active ]]; then
        add_row "Services" OK "${unit%.service}" "active"
    elif [[ $enabled == disabled ]]; then
        add_row "Services" INFO "${unit%.service}" "${state:-inactive} (disabled)"
    else
        add_row "Services" CRIT "${unit%.service}" "${state:-unknown}"
    fi
}

check_services() {
    local s="Services" name unit enabled found=0
    local auto_re='^(mysql|mysqld|mariadb|nginx|php[0-9.]*-fpm)\.service$'
    if [[ $SERVICES == auto ]]; then
        if systemd_usable; then
            while read -r unit enabled _; do
                [[ $unit =~ $auto_re ]] || continue
                # MariaDB installs mysql/mysqld aliases; masked units are off on purpose.
                [[ $enabled == alias || $enabled == masked ]] && continue
                report_unit "$unit" "$enabled"
                found=1
            done < <("$SYSTEMCTL" list-unit-files --type=service --no-legend 2>/dev/null)
        else
            for name in mysqld mariadbd nginx; do
                if pgrep -x "$name" >/dev/null 2>&1; then
                    add_row "$s" OK "$name" "running"
                    found=1
                fi
            done
            if pgrep -f '^php-fpm: master' >/dev/null 2>&1; then
                add_row "$s" OK "php-fpm" "running"
                found=1
            fi
        fi
        ((found)) || add_row "$s" INFO "Services" "no MySQL/MariaDB, Nginx or PHP-FPM found"
        return
    fi
    for name in ${SERVICES//,/ }; do
        if systemd_usable; then
            report_unit "$name"
        elif pgrep -x "$name" >/dev/null 2>&1; then
            add_row "$s" OK "$name" "running"
        else
            add_row "$s" CRIT "$name" "not running"
        fi
    done
}

# Prints the notAfter date of the certificate served on host:port.
cert_end_date() {
    local host=$1 port=$2 out
    local -a limit=()
    command -v timeout >/dev/null 2>&1 && limit=(timeout "$SSL_TIMEOUT")
    out=$(${limit[@]+"${limit[@]}"} openssl s_client -servername "$host" -connect "$host:$port" </dev/null 2>/dev/null |
        openssl x509 -noout -enddate 2>/dev/null) || return 1
    [[ $out == notAfter=* ]] || return 1
    printf '%s\n' "${out#notAfter=}"
}

check_ssl() {
    local s="TLS certificates" item host port end end_s days when
    [[ -n ${SSL_DOMAINS//[ ,]/} ]] || return 0
    if ! command -v openssl >/dev/null 2>&1; then
        add_row "$s" WARN "openssl" "not installed, cannot check certificates"
        return
    fi
    for item in ${SSL_DOMAINS//,/ }; do
        host=${item%%:*}
        port=443
        [[ $item == *:* ]] && port=${item##*:}
        if ! end=$(cert_end_date "$host" "$port"); then
            add_row "$s" WARN "$item" "could not fetch the certificate (DNS, firewall or no TLS on port $port?)"
            continue
        fi
        if ! end_s=$(date -d "$end" +%s 2>/dev/null); then
            add_row "$s" WARN "$item" "cannot parse the expiry date '$end'"
            continue
        fi
        when=$(date -u -d "@$end_s" +%Y-%m-%d)
        if ((end_s <= NOW)); then
            add_row "$s" CRIT "$item" "EXPIRED on $when"
            continue
        fi
        days=$(((end_s - NOW) / 86400))
        if ((days <= SSL_CRIT_DAYS)); then
            add_row "$s" CRIT "$item" "expires in $days days ($when)"
        elif ((days <= SSL_WARN_DAYS)); then
            add_row "$s" WARN "$item" "expires in $days days ($when)"
        else
            add_row "$s" OK "$item" "expires in $days days ($when)"
        fi
    done
}

check_updates() {
    local s="Updates" out total="" security="" st=OK
    local apt_check=${HEALTH_APT_CHECK:-/usr/lib/update-notifier/apt-check}
    # Ubuntu's apt-check prints "total;security" on stderr and is quick.
    if [[ -x $apt_check ]]; then
        out=$("$apt_check" 2>&1 >/dev/null)
        if [[ $out =~ ^([0-9]+)\;([0-9]+)$ ]]; then
            total=${BASH_REMATCH[1]}
            security=${BASH_REMATCH[2]}
        fi
    fi
    # Debian and others: simulate an upgrade (no root needed, nothing changes).
    if [[ -z $security ]] && command -v apt-get >/dev/null 2>&1; then
        if ! out=$(apt-get -s -o Debug::NoLocking=true upgrade 2>/dev/null); then
            add_row "$s" WARN "Updates" "apt-get -s upgrade failed"
            return
        fi
        total=$(grep -c '^Inst ' <<<"$out")
        # Look for "security" in the archive, "(1.2 Debian-Security:12/...)", not
        # in the package name: libmodsecurity3 is not a security update as such.
        security=$(grep -ci '^Inst [^(]*([^)]*security' <<<"$out")
    fi
    if [[ -z $security ]]; then
        add_row "$s" INFO "Updates" "not an apt-based system, skipped"
        return
    fi
    ((UPDATES_WARN > 0 && security >= UPDATES_WARN)) && st=WARN
    add_row "$s" "$st" "Security updates" "$security pending"
    add_row "$s" INFO "All updates" "$total pending"
    if [[ -e ${HEALTH_REBOOT_FILE:-/var/run/reboot-required} ]]; then
        add_row "$s" WARN "Reboot" "required to finish installed updates"
    fi
}

# ---------------------------------------------------------------- output

report_time() {
    date -d "@$NOW" '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null || date '+%Y-%m-%d %H:%M:%S %z'
}

summary_line() {
    local crit=0 warnings=0 p
    for p in "${PROBLEMS[@]}"; do
        case $p in CRIT*) crit=$((crit + 1)) ;; WARN*) warnings=$((warnings + 1)) ;; esac
    done
    if ((WORST == 0)); then
        echo "OK"
    else
        echo "$(status_name "$WORST") ($crit critical, $warnings warning)"
    fi
}

render_text() {
    local section row sec st label value tag p width
    printf '%s: %s\n' "$REPORT_TITLE" "$HOST"
    printf 'Status: %s\n' "$(summary_line)"
    printf 'Checked: %s\n' "$(report_time)"
    for section in "${SECTIONS[@]}"; do
        printf '\n== %s ==\n' "$section"
        # Align values per section: at least 20 columns, at most 40.
        width=20
        for row in "${ROWS[@]}"; do
            IFS=$'\t' read -r sec _ label _ <<<"$row"
            [[ $sec == "$section" ]] && ((${#label} > width)) && width=${#label}
        done
        ((width > 40)) && width=40
        for row in "${ROWS[@]}"; do
            IFS=$'\t' read -r sec st label value <<<"$row"
            [[ $sec == "$section" ]] || continue
            case $st in
                OK) tag='[ OK ]' ;;
                WARN) tag='[WARN]' ;;
                CRIT) tag='[CRIT]' ;;
                *) tag='      ' ;;
            esac
            printf '%s %-*s %s\n' "$tag" "$width" "$label" "$value"
        done
    done
    if ((${#PROBLEMS[@]} > 0)); then
        printf '\nProblems:\n'
        for p in "${PROBLEMS[@]}"; do printf '  - %s\n' "$p"; done
    fi
}

# HTML email body: one self-contained document with inline styles, because
# most mail clients ignore <style> blocks. All text is escaped in awk.
render_html() {
    local row p
    {
        printf 'META\t%s\t%s\t%s\t%s\t%s\n' "$(clean_field "$REPORT_TITLE")" "$(clean_field "$HOST")" \
            "$(summary_line)" "$(report_time)" "$(status_name "$WORST")"
        for p in "${PROBLEMS[@]}"; do printf 'PROBLEM\t%s\n' "$p"; done
        for row in "${ROWS[@]}"; do printf 'ROW\t%s\n' "$row"; done
    } | awk -F'\t' -v version="$VERSION" '
        function esc(s) {
            gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s)
            gsub(/"/, "\\&quot;", s); gsub(/\047/, "\\&#39;", s)
            return s
        }
        function color(st) {
            if (st == "OK") return "#1a7f37"
            if (st == "WARN") return "#9a6700"
            if (st == "CRIT") return "#cf222e"
            return "#656d76"
        }
        function badge(st) {
            if (st != "OK" && st != "WARN" && st != "CRIT") return ""
            return "<span style=\"display:inline-block;min-width:38px;padding:1px 6px;border-radius:10px;font-size:11px;font-weight:600;text-align:center;color:#fff;background:" color(st) ";\">" st "</span>"
        }
        $1 == "META" { title = $2; host = $3; summary = $4; when = $5; worst = $6; next }
        $1 == "PROBLEM" { problems[++np] = $2; next }
        $1 == "ROW" {
            if (!($2 in seen)) { seen[$2] = 1; order[++ns] = $2 }
            n = ++count[$2]
            st[$2, n] = $3; label[$2, n] = $4; value[$2, n] = $5
        }
        END {
            td = "padding:6px 8px;border-top:1px solid #eaeef2;vertical-align:top;"
            print "<!DOCTYPE html>"
            print "<html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            print "<title>" esc(title) ": " esc(host) " " worst "</title></head>"
            print "<body style=\"margin:0;padding:24px 12px;background:#f6f8fa;font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#1f2328;\">"
            print "<div style=\"max-width:720px;margin:0 auto;background:#ffffff;border:1px solid #d0d7de;border-radius:8px;overflow:hidden;\">"
            print "<div style=\"padding:16px 20px;background:" color(worst) ";color:#ffffff;\">"
            print "<div style=\"font-size:18px;font-weight:600;\">" esc(title) ": " esc(host) "</div>"
            print "<div style=\"font-size:14px;margin-top:4px;\">Status: " esc(summary) "</div>"
            print "<div style=\"font-size:12px;margin-top:2px;\">Checked: " esc(when) "</div>"
            print "</div>"
            print "<div style=\"padding:4px 20px 20px;\">"
            if (np > 0) {
                print "<h2 style=\"font-size:15px;margin:20px 0 8px;\">Problems</h2>"
                print "<ul style=\"margin:0;padding-left:20px;font-size:13px;\">"
                for (i = 1; i <= np; i++) print "<li>" esc(problems[i]) "</li>"
                print "</ul>"
            }
            for (i = 1; i <= ns; i++) {
                sec = order[i]
                print "<h2 style=\"font-size:15px;margin:20px 0 8px;\">" esc(sec) "</h2>"
                print "<table role=\"presentation\" cellpadding=\"0\" cellspacing=\"0\" style=\"width:100%;border-collapse:collapse;font-size:13px;\">"
                for (j = 1; j <= count[sec]; j++) {
                    print "<tr><td style=\"" td "width:52px;\">" badge(st[sec, j]) "</td>" \
                        "<td style=\"" td "font-weight:600;white-space:nowrap;\">" esc(label[sec, j]) "</td>" \
                        "<td style=\"" td "\">" esc(value[sec, j]) "</td></tr>"
                }
                print "</table>"
            }
            print "</div>"
            print "<div style=\"padding:12px 20px;font-size:11px;color:#656d76;border-top:1px solid #d0d7de;\">server-health-report " esc(version) "</div>"
            print "</div></body></html>"
        }'
}

# ---------------------------------------------------------------- alerting

# Runs ALERT_CMD when the overall status reaches ALERT_ON. The command gets
# the report on stdin and these variables:
#   HEALTH_STATUS (WARN or CRIT), HEALTH_HOST, HEALTH_SUMMARY,
#   HEALTH_PROBLEMS (one per line), HEALTH_REPORT_FILE, HEALTH_REPORT_FORMAT
# Its output goes to stderr so stdout carries only the report.
run_alert() {
    local report=$1 min=1 file rc problems
    [[ -n $ALERT_CMD ]] || return 0
    [[ $ALERT_ON == crit ]] && min=2
    ((WORST >= min)) || return 0
    if ((OPT_DRY_RUN)); then
        warn "dry run: status $(status_name "$WORST"), would run alert command: $ALERT_CMD"
        return 0
    fi
    # A full disk is a reason to alert, so go on without the file if it cannot
    # be written; the report still arrives on stdin.
    file=$(mktemp "${TMPDIR:-/tmp}/server-health-report.XXXXXX" 2>/dev/null) || file=""
    if [[ -n $file ]] && ! printf '%s\n' "$report" 2>/dev/null >"$file"; then
        rm -f "$file"
        file=""
    fi
    [[ -n $file ]] || warn "cannot write a temporary file, HEALTH_REPORT_FILE is empty for the alert command"
    problems=$(printf '%s\n' "${PROBLEMS[@]}")
    HEALTH_STATUS=$(status_name "$WORST") HEALTH_HOST=$HOST HEALTH_SUMMARY=$(summary_line) \
        HEALTH_PROBLEMS=$problems HEALTH_REPORT_FILE=$file HEALTH_REPORT_FORMAT=$FORMAT \
        sh -c "$ALERT_CMD" < <(printf '%s\n' "$report" 2>/dev/null) >&2
    rc=$?
    [[ -z $file ]] || rm -f "$file"
    ((rc == 0)) || warn "alert command failed with exit code $rc"
}

# ---------------------------------------------------------------- main

parse_args() {
    OPT_FORMAT=""
    OPT_CONFIG=""
    OPT_CHECKS=""
    OPT_OUTPUT=""
    OPT_QUIET=0
    OPT_SSL=""
    OPT_SERVICES=""
    OPT_UPDATES=0
    OPT_DRY_RUN=0
    while (($# > 0)); do
        case $1 in
            -f | --format)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_FORMAT=$2
                shift 2
                ;;
            --format=*) OPT_FORMAT=${1#*=}; shift ;;
            -c | --config)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_CONFIG=$2
                shift 2
                ;;
            --config=*) OPT_CONFIG=${1#*=}; shift ;;
            --checks)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_CHECKS=$2
                shift 2
                ;;
            --checks=*) OPT_CHECKS=${1#*=}; shift ;;
            -o | --output)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_OUTPUT=$2
                shift 2
                ;;
            --output=*) OPT_OUTPUT=${1#*=}; shift ;;
            --ssl)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_SSL=$2
                shift 2
                ;;
            --ssl=*) OPT_SSL=${1#*=}; shift ;;
            --services)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                OPT_SERVICES=$2
                shift 2
                ;;
            --services=*) OPT_SERVICES=${1#*=}; shift ;;
            --check-updates) OPT_UPDATES=1; shift ;;
            -q | --quiet) OPT_QUIET=1; shift ;;
            -n | --dry-run) OPT_DRY_RUN=1; shift ;;
            -h | --help) usage; exit "$EXIT_OK" ;;
            -V | --version) echo "$PROG $VERSION"; exit "$EXIT_OK" ;;
            *) die "unknown option '$1' (try --help)" ;;
        esac
    done
}

main() {
    parse_args "$@"
    set_defaults

    local config=$OPT_CONFIG
    [[ -z $config && -n ${HEALTH_CONFIG:-} ]] && config=$HEALTH_CONFIG
    [[ -z $config && -f /etc/server-health-report.conf ]] && config=/etc/server-health-report.conf
    [[ -n $config ]] && load_config "$config"
    apply_env
    [[ -n $OPT_FORMAT ]] && FORMAT=$OPT_FORMAT
    [[ -n $OPT_CHECKS ]] && CHECKS=$OPT_CHECKS
    [[ -n $OPT_SSL ]] && SSL_DOMAINS=$OPT_SSL
    [[ -n $OPT_SERVICES ]] && SERVICES=$OPT_SERVICES
    ((OPT_UPDATES)) && CHECK_UPDATES=1
    if [[ -z $OPT_CHECKS && $CHECK_UPDATES == 1 && ,$CHECKS, != *,updates,* ]]; then CHECKS+=",updates"; fi
    validate_settings

    # Overridable for tests and containers.
    PROC=${HEALTH_PROC_DIR:-/proc}
    OS_RELEASE=${HEALTH_OS_RELEASE:-/etc/os-release}
    NOW=${HEALTH_NOW:-$(date +%s)}
    SYSTEMCTL=${HEALTH_SYSTEMCTL:-systemctl}
    HOST=${HEALTH_HOSTNAME:-$(hostname -f 2>/dev/null || hostname 2>/dev/null || echo unknown)}

    local check
    for check in ${CHECKS//,/ }; do
        "check_$check"
    done

    local report write_failed=0
    if [[ $FORMAT == html ]]; then
        report=$(render_html)
    else
        report=$(render_text)
    fi

    if ((OPT_QUIET && WORST == 0)); then
        :
    elif [[ -n $OPT_OUTPUT ]] && ((!OPT_DRY_RUN)); then
        if ! printf '%s\n' "$report" >"$OPT_OUTPUT"; then
            warn "cannot write $OPT_OUTPUT"
            write_failed=1
        fi
    else
        ((OPT_DRY_RUN)) && [[ -n $OPT_OUTPUT ]] && warn "dry run: printing instead of writing $OPT_OUTPUT"
        printf '%s\n' "$report"
    fi

    run_alert "$report"
    ((write_failed)) && return "$EXIT_UNKNOWN"

    case $WORST in
        0) return "$EXIT_OK" ;;
        1) return "$EXIT_WARN" ;;
        *) return "$EXIT_CRIT" ;;
    esac
}

main "$@"
