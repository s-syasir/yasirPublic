#!/bin/bash
# Installs the Pi-hole diagnosis exporter + timer from this directory. Run with sudo.
set -e
here=$(dirname "$(readlink -f "$0")")
install -m 755 "$here/pihole_messages_prom.py" /usr/local/bin/pihole_messages_prom.py
install -m 644 "$here/pihole-messages-prom.service" "$here/pihole-messages-prom.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl enable pihole-messages-prom.timer
systemctl restart pihole-messages-prom.timer
systemctl start pihole-messages-prom.service
echo "$(hostname): timer $(systemctl is-active pihole-messages-prom.timer)"
grep -v "^#" /var/lib/prometheus/node-exporter/pihole_messages.prom
