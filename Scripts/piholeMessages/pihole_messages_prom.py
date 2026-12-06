#!/usr/bin/env python3
"""Export Pi-hole diagnosis messages for node_exporter (pihole_messages.prom). Run as root."""
import json, os, sqlite3, tempfile, time

DB_PATHS = ["/etc/pihole/pihole-FTL.db", "/home/yasir/docker/pihole/etc/pihole/pihole-FTL.db"]
OUT = "/var/lib/prometheus/node-exporter/pihole_messages.prom"
STATE = "/var/lib/pihole-messages-prom/state.json"
# One-offs worth ignoring unless they keep coming back without being dismissed.
TRANSIENT = {"CONNECTION_ERROR", "DNSMASQ_WARN", "NTP"}
REPEAT_LIMIT = 30

try:
    state = json.load(open(STATE))
except (OSError, ValueError):
    state = {}

lines, up = [], 1
try:
    db = next(p for p in DB_PATHS if os.path.exists(p))
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=10)
    rows = con.execute("SELECT id, type FROM message").fetchall()
    con.close()
except Exception as e:
    print(f"pihole_messages_prom: cannot read FTL db: {e}")
    rows, up = None, 0

if rows is not None:
    by_type = {}
    for mid, mtype in rows:
        by_type.setdefault(mtype, []).append(mid)
    new_state = {}
    for mtype, ids in by_type.items():
        prev = state.get(mtype)
        if prev is None:
            seen = len(ids)
        else:
            # FTL replaces a repeated message with a new row, so new ids = new occurrences.
            seen = prev["seen"] + sum(1 for i in ids if i > prev["last_id"])
        new_state[mtype] = {"last_id": max(ids), "seen": seen}
    state = new_state  # types the user dismissed drop out, which resets their count
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    json.dump(state, open(STATE, "w"))

    lines += ["# HELP pihole_diagnosis_messages Messages currently on the Pi-hole Diagnosis page, by type.",
              "# TYPE pihole_diagnosis_messages gauge"]
    lines += [f'pihole_diagnosis_messages{{type="{t}"}} {len(ids)}' for t, ids in sorted(by_type.items())]
    lines += ["# HELP pihole_diagnosis_seen Occurrences of this message type since it was last dismissed.",
              "# TYPE pihole_diagnosis_seen gauge"]
    lines += [f'pihole_diagnosis_seen{{type="{t}"}} {s["seen"]}' for t, s in sorted(state.items())]
    lines += [f"# HELP pihole_diagnosis_needs_attention 1 per message type that needs a manual fix "
              f"(any non-transient type, or {'/'.join(sorted(TRANSIENT))} seen more than {REPEAT_LIMIT} times).",
              "# TYPE pihole_diagnosis_needs_attention gauge"]
    flagged = {t: int(t not in TRANSIENT or s["seen"] > REPEAT_LIMIT) for t, s in state.items()}
    lines += [f'pihole_diagnosis_needs_attention{{type="{t}"}} {v}' for t, v in sorted(flagged.items())]
    lines += ["# HELP pihole_diagnosis_attention_total Message types needing a manual fix.",
              "# TYPE pihole_diagnosis_attention_total gauge",
              f"pihole_diagnosis_attention_total {sum(flagged.values())}"]

lines += ["# HELP pihole_diagnosis_up 1 if the FTL message table could be read.",
          "# TYPE pihole_diagnosis_up gauge", f"pihole_diagnosis_up {up}",
          "# HELP pihole_diagnosis_last_check_timestamp_seconds Last run (unix time).",
          "# TYPE pihole_diagnosis_last_check_timestamp_seconds gauge",
          f"pihole_diagnosis_last_check_timestamp_seconds {int(time.time())}"]

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(OUT), prefix=".pihole_messages.")
with os.fdopen(fd, "w") as f:
    f.write("\n".join(lines) + "\n")
os.chmod(tmp, 0o644)
os.replace(tmp, OUT)
