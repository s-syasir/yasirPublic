#!/usr/bin/env python3
"""Run SMART self-tests on every drive and alert on new failures.

WHY THIS EXISTS
smartd's '-s' directive schedules self-tests for ATA/SCSI only. Upstream added NVMe
support to smartctl's '-t'/'-l selftest' but to smartd only for '-H', '-l error' and
'-W', so on an NVMe-only machine the '-s' line in smartd.conf is silently inert: on
spectre it had not run a single test since the config was written in 2026-07.
Scheduling here instead also fixes a second problem smartd cannot solve: it only tests
if it happens to be polling inside the matching hour, so a machine asleep at that hour
skips the test entirely. A systemd timer with Persistent=true runs it on next wake.

Install: /usr/local/sbin/run-smart-selftests, driven by smart-selftest-{short,long}.timer.
Usage:   run-smart-selftests --mode short|long [--dry-run]

Results are read back from each drive's own self-test log. A short test is waited for;
a long test can take hours on a spinning disk, so it is started and its result is picked
up by the next run. New failures are reported through /usr/local/bin/smart-notify, the
same handler smartd uses, so alerting stays in one place.
"""
import argparse
import glob
import json
import os
import subprocess
import sys
import time

STATE = "/var/lib/smartSelftest/state.json"
NOTIFY = "/usr/local/bin/smart-notify"
SHORT_WAIT = 600          # seconds to wait for a short test before giving up on it
POLL = 15

# Raw ATA status byte: high nibble is the status code. 0 ok, 1-2 aborted, 3-8 failed, 15 running.
ATA_FAILED = set(range(3, 9))
# NVMe result codes: 0 ok, 5-7 failed, 15 unused slot, rest aborted.
NVME_FAILED = {5, 6, 7}


def smartctl(*args):
    p = subprocess.run(["smartctl", "-j", *args], capture_output=True, text=True)
    try:
        return json.loads(p.stdout), p.returncode
    except json.JSONDecodeError:
        return {}, p.returncode


def log(msg):
    print(msg, flush=True)


def devices():
    scan, _ = smartctl("--scan-open")
    out = []
    for d in scan.get("devices", []):
        if d.get("name"):
            out.append((d["name"], d.get("type", "auto")))
    return out


def identity(j, dev):
    ser = j.get("serial_number")
    mod = j.get("model_name") or j.get("device", {}).get("name") or "?"
    return f"{mod}:{ser}" if ser else dev


def selftest_state(dev, dtype):
    """Returns (identity, supported, running, failed_count, newest) from the drive's own log."""
    j, _ = smartctl("-a", "-d", dtype, dev)
    ident = identity(j, dev)

    ata = j.get("ata_smart_data", {})
    supported = bool(ata.get("capabilities", {}).get("self_tests_supported"))
    running = (ata.get("self_test", {}).get("status", {}).get("value", 0) >> 4) == 15

    nvme_log = j.get("nvme_self_test_log", {})
    if nvme_log:
        supported = True
        running = nvme_log.get("current_self_test_operation", {}).get("value", 0) != 0

    rows = []
    for e in j.get("ata_smart_self_test_log", {}).get("standard", {}).get("table", []):
        code = e.get("status", {}).get("value", 0xF0) >> 4
        if code == 0 or code in ATA_FAILED:
            rows.append((code == 0, e.get("type", {}).get("string", "?"), e.get("lifetime_hours")))
    for e in nvme_log.get("table", []):
        code = e.get("self_test_result", {}).get("value", 15)
        if code == 0 or code in NVME_FAILED:
            rows.append((code == 0, e.get("self_test_code", {}).get("string", "?"),
                         e.get("power_on_hours")))

    failed = sum(1 for r in rows if not r[0])
    return ident, supported, running, failed, (rows[0] if rows else None)


def on_battery():
    for p in glob.glob("/sys/class/power_supply/*/type"):
        try:
            if open(p).read().strip() != "Mains":
                continue
            with open(os.path.join(os.path.dirname(p), "online")) as f:
                return f.read().strip() == "0"
        except OSError:
            continue
    return False      # no mains supply at all means a desktop, not a drained laptop


def notify(dev, msg):
    if not os.access(NOTIFY, os.X_OK):
        log(f"  {NOTIFY} not executable, alert not sent: {msg}")
        return
    env = dict(os.environ, SMARTD_DEVICE=dev, SMARTD_MESSAGE=msg,
               SMARTD_FAILTYPE="SelfTestFailure")
    subprocess.run([NOTIFY], env=env, check=False)


def load_state():
    try:
        with open(STATE) as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return {}


def save_state(state):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f, indent=1, sort_keys=True)
    os.replace(tmp, STATE)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=("short", "long"), required=True)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if os.geteuid() != 0:
        sys.exit("must run as root")

    state = load_state()
    devs = devices()
    if not devs:
        sys.exit("smartctl --scan-open found no devices")

    started = []
    for dev, dtype in devs:
        ident, supported, running, failed, newest = selftest_state(dev, dtype)
        prev = state.setdefault(ident, {})

        if failed > prev.get("failed", 0):
            what = newest[1] if newest else "?"
            msg = f"self-test FAILED ({what}), {failed} failed entries in the log"
            log(f"{dev} [{ident}]: {msg}")
            notify(dev, msg)
        prev["failed"] = failed
        prev["device"] = dev

        if not supported:
            log(f"{dev} [{ident}]: self-tests not supported, skipping")
            continue
        if running:
            log(f"{dev} [{ident}]: a self-test is already in progress, skipping")
            continue
        if args.mode == "long" and on_battery():
            log(f"{dev} [{ident}]: on battery, skipping long test")
            continue
        if args.dry_run:
            log(f"{dev} [{ident}]: would start {args.mode} test")
            continue

        _, rc = smartctl("-t", args.mode, "-d", dtype, dev)
        if rc & 0b11:     # bits 0-1 are command-line / device-open failures
            log(f"{dev} [{ident}]: could not start {args.mode} test (smartctl rc={rc})")
            continue
        log(f"{dev} [{ident}]: {args.mode} test started")
        prev["last_started"] = int(time.time())
        started.append((dev, dtype, ident))

    # A long test can run for hours; its result is picked up by the next run instead.
    if args.mode == "short" and started:
        deadline = time.time() + SHORT_WAIT
        pending = list(started)
        while pending and time.time() < deadline:
            time.sleep(POLL)
            for item in list(pending):
                dev, dtype, ident = item
                _, _, running, failed, newest = selftest_state(dev, dtype)
                if running:
                    continue
                pending.remove(item)
                if failed > state[ident].get("failed", 0):
                    msg = f"short self-test FAILED, {failed} failed entries in the log"
                    log(f"{dev} [{ident}]: {msg}")
                    notify(dev, msg)
                    state[ident]["failed"] = failed
                else:
                    hours = newest[2] if newest else "?"
                    log(f"{dev} [{ident}]: short test completed without error (at {hours}h)")
        for dev, _, ident in pending:
            log(f"{dev} [{ident}]: still running after {SHORT_WAIT}s, result will be read next run")

    save_state(state)


if __name__ == "__main__":
    main()
