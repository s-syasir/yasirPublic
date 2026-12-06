#!/bin/bash
# Logs into the Proton Bridge SMTP relay; feeds ~/Z. EMAIL_DOWN, Grafana and Homepage.
set -uo pipefail

dir=$(dirname "$(readlink -f "$0")")
state=$dir/state
log=$dir/check.log
flag="$HOME/Z. EMAIL_DOWN"
prom=/var/lib/prometheus/node-exporter/email_relay.prom
compose=$HOME/compose-docker/Grafana/docker-compose.yaml
threshold=2

now=$(date +%s)
fails=0; down_since=0; last_ok=0
# shellcheck disable=SC1090
[[ -f $state ]] && . "$state"

err=$(GF_COMPOSE=$compose timeout 30 python3 - <<'EOF' 2>&1
import os, re, smtplib, ssl, sys
env = dict(re.findall(r"^\s*-\s*(GF_SMTP_\w+)=(.*)$", open(os.environ["GF_COMPOSE"]).read(), re.M))
host, port = env["GF_SMTP_HOST"].rsplit(":", 1)
try:
    s = smtplib.SMTP(host, int(port), timeout=15)
    s.ehlo()
    if s.has_extn("starttls"):
        ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
        s.starttls(context=ctx); s.ehlo()
    s.login(env["GF_SMTP_USER"], env["GF_SMTP_PASSWORD"].strip().strip('"\''))
    s.quit()
except Exception as e:
    print(f"{type(e).__name__}: {e}"[:300]); sys.exit(1)
EOF
)
rc=$?
[[ $rc -eq 124 ]] && err="timed out after 30s"

if [[ $rc -eq 0 ]]; then
    (( fails >= threshold )) && echo "$(date '+%F %T') UP again (was down since $(date -d "@$down_since" '+%F %T'), $fails failed checks)" >> "$log"
    fails=0; down_since=0; last_ok=$now
    rm -f "$flag"
else
    (( fails == 0 )) && down_since=$now
    fails=$((fails + 1))
    (( fails == threshold )) && echo "$(date '+%F %T') DOWN: $err" >> "$log"
    if (( fails >= threshold )); then
        cat > "$flag" <<EOF
EMAIL RELAY DOWN (Proton Mail Bridge on docker0). Grafana alert emails CANNOT be sent.

Down since:                 $(date -d "@$down_since" '+%F %T %Z')
Last checked (still down):  $(date -d "@$now" '+%F %T %Z')
Failed checks in a row:     $fails
Last OK:                    $( (( last_ok > 0 )) && date -d "@$last_ok" '+%F %T %Z' || echo never seen)
Last error:                 $err

Diagnose:
  docker ps -a --filter name=protonmail-bridge
  docker logs --tail 50 protonmail-bridge
  cd ~/compose-docker/Protonmail-Bridge && docker compose up -d
  Log: $log

This file is removed automatically by the next successful check (cron, every minute).
EOF
    fi
fi

printf 'fails=%s\ndown_since=%s\nlast_ok=%s\n' "$fails" "$down_since" "$last_ok" > "$state"

tmp=$(mktemp)
{
    echo "# HELP email_relay_up 1 if the SMTP relay accepted a login, 0 after $threshold consecutive failures."
    echo "# TYPE email_relay_up gauge"
    echo "email_relay_up $( (( fails >= threshold )) && echo 0 || echo 1)"
    echo "# HELP email_relay_consecutive_failures Failed checks in a row."
    echo "# TYPE email_relay_consecutive_failures gauge"
    echo "email_relay_consecutive_failures $fails"
    echo "# HELP email_relay_last_success_timestamp_seconds Last successful login (unix time, 0 = never)."
    echo "# TYPE email_relay_last_success_timestamp_seconds gauge"
    echo "email_relay_last_success_timestamp_seconds $last_ok"
    echo "# HELP email_relay_last_check_timestamp_seconds Last run of the check (unix time)."
    echo "# TYPE email_relay_last_check_timestamp_seconds gauge"
    echo "email_relay_last_check_timestamp_seconds $now"
} > "$tmp"
# Textfile collector ignores non-.prom names, so the staged copy is never read half-written.
sudo -n install -m 644 "$tmp" "$prom.staging" && sudo -n mv "$prom.staging" "$prom"
rm -f "$tmp"
