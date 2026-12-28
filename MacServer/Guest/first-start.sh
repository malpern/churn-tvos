#!/bin/bash
# Makes Linux run start.sh, from the app's folder, every time it starts.
set -euo pipefail
mkdir -p /mnt/films /var/lib/churn-app
cat > /etc/fstab.churn <<F
to-guest /opt/churn-app virtiofs ro 0 0
from-guest /var/lib/churn-app virtiofs rw 0 0
films /mnt/films virtiofs rw 0 0
F
grep -q ' /mnt/films ' /etc/fstab || cat /etc/fstab.churn >> /etc/fstab
cat > /etc/systemd/system/churn-app.service <<'F'
[Unit]
Description=Churn, as the Mac app wants it
RequiresMountsFor=/opt/churn-app /var/lib/churn-app /mnt/films
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash /opt/churn-app/start.sh
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
F
# The app's private line to Churn's port, and to Jellyfin's for new films.
for p in 4000 8096; do
  cat > /etc/systemd/system/churn-line-$p.socket <<F
[Socket]
ListenStream=vsock::$p
[Install]
WantedBy=sockets.target
F
  cat > /etc/systemd/system/churn-line-$p.service <<F
[Unit]
Requires=churn-line-$p.socket
[Service]
ExecStart=/usr/lib/systemd/systemd-socket-proxyd --connections-max=512 127.0.0.1:$p
F
done
systemctl daemon-reload
mount -a
systemctl enable --now churn-line-4000.socket churn-line-8096.socket
systemctl enable --now --no-block churn-app.service
