#!/bin/bash
# Installs runSmartSelftests.py plus a daily short and weekly long timer. Run with sudo.
# Idempotent: re-run it to push script changes out to /usr/local/sbin.
#
# smartd keeps doing what it already does well (health, error log, temperature). It just
# does not run scheduled self-tests on NVMe, and skips any schedule it was asleep for, so
# the testing moves here. See the header of runSmartSelftests.py.
set -euo pipefail

[ "${EUID:-$(id -u)}" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }

SRC="$(dirname "$(readlink -f "$0")")/runSmartSelftests.py"
DEST=/usr/local/sbin/run-smart-selftests

[ -f "$SRC" ] || { echo "missing $SRC" >&2; exit 1; }
command -v smartctl >/dev/null || { echo "smartmontools not installed" >&2; exit 1; }

install -m 755 "$SRC" "$DEST"
install -d -m 755 /var/lib/smartSelftest

write_unit() {
    local mode=$1 desc=$2 timeout=$3
    cat >"/etc/systemd/system/smart-selftest-${mode}.service" <<UNIT
[Unit]
Description=${desc}
After=smartmontools.service

[Service]
Type=oneshot
ExecStart=${DEST} --mode ${mode}
TimeoutStartSec=${timeout}
UNIT
}

write_unit short "SMART short self-test on all drives" 900
write_unit long  "SMART long self-test on all drives"  300

# Persistent=true is the point: a run missed while the machine was asleep fires on next
# wake, which is exactly what smartd's own scheduling cannot do.
cat >/etc/systemd/system/smart-selftest-short.timer <<'UNIT'
[Unit]
Description=Daily SMART short self-test

[Timer]
OnCalendar=*-*-* 10:00:00
RandomizedDelaySec=15m
Persistent=true

[Install]
WantedBy=timers.target
UNIT

cat >/etc/systemd/system/smart-selftest-long.timer <<'UNIT'
[Unit]
Description=Weekly SMART long self-test

[Timer]
OnCalendar=Sat *-*-* 11:00:00
RandomizedDelaySec=30m
Persistent=true

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable --now smart-selftest-short.timer smart-selftest-long.timer >/dev/null

echo "installed:"
echo "  $DEST"
echo "  /etc/systemd/system/smart-selftest-{short,long}.{service,timer}"
echo "  /var/lib/smartSelftest/state.json   (failed-entry counts, to spot NEW failures)"
echo
systemctl list-timers --no-pager smart-selftest-\* | head -4
echo
echo "run one now:   sudo $DEST --mode short"
echo "see results:   sudo smartctl -l selftest <device>"
