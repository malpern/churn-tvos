#!/bin/bash
# Runs at every start: data disk, Docker, then the release the app asks for.
set -Eeuo pipefail
APP=/opt/churn-app OUT=/var/lib/churn-app D=/srv/churn
BOOT=$(cat $APP/boot)
say() { # stage, version, detail
  printf '{"stage":"%s","version":"%s","detail":"%s","boot":"%s"}\n' "$1" "$2" "$3" "$BOOT" > $OUT/status.new
  mv $OUT/status.new $OUT/status.json
}
have() { cat $D/app/version 2>/dev/null || true; }
trap 'say failed "$(have)" "line $LINENO"; exit 1' ERR
# Kept in the app's own private folder, for finding out what went wrong.
[ ! -e $OUT/log.txt ] || mv $OUT/log.txt $OUT/log-before.txt; (umask 077; : > $OUT/log.txt); exec > >(tee -a $OUT/log.txt) 2>&1
say starting "" ""

# The data disk is the one without partitions; a new one is blank.
DISK=$(blkid -t LABEL=churn-data -o device || true)
if [ -z "$DISK" ]; then
  for d in /dev/vd?; do
    if [ -z "$(lsblk -no FSTYPE,PARTTYPE "$d" | tr -d ' \n')" ] && [ -z "$(blkid "$d" || true)" ]; then DISK=$d; fi
  done
  [ -n "$DISK" ]
  mkfs.ext4 -q -L churn-data "$DISK"
fi
mkdir -p $D /var/lib/churn /var/lib/docker/volumes
mountpoint -q $D || mount "$DISK" $D
mkdir -p $D/{state,volumes,downloads,app}
chown 1000:1000 $D/downloads
mountpoint -q /var/lib/churn || mount --bind $D/state /var/lib/churn
mountpoint -q /var/lib/docker/volumes || mount --bind $D/volumes /var/lib/docker/volumes

# The Mac's two folders, inside a top level that belongs to Linux: the installer
# insists on being able to write there, and the Mac's own top level can't be.
for f in movies tv; do
  mkdir -p /films/$f
  mountpoint -q /films/$f || mount --bind /mnt/films/$f /films/$f
done
chown --reference=/films/movies /films

# Docker never starts by itself: its containers would find empty folders.
if ! command -v docker >/dev/null; then
  say installing "" "docker"
  export DEBIAN_FRONTEND=noninteractive
  ln -sf /dev/null /etc/systemd/system/docker.service
  apt-get update -qq
  apt-get install -yqq ca-certificates curl unattended-upgrades
  install -m 0644 $APP/docker.asc /etc/apt/keyrings/docker.asc
  echo "deb [arch=arm64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release; echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq
  apt-get install -yqq docker-ce docker-ce-cli containerd.io docker-compose-plugin
  rm -f /etc/systemd/system/docker.service; systemctl daemon-reload
  systemctl disable -q docker.service docker.socket || true
fi
systemctl start docker

WANT=$(cat $APP/version) HAVE=$(have)
# `hold` is there after a failed update: run what the restored disk came with.
if [ -e $APP/hold ]; then WANT=$HAVE; fi
SRV=/var/lib/churn/server
if [ "$WANT" != "$HAVE" ]; then
  [ -n "$HAVE" ] && STAGE=updating || STAGE=installing
  say $STAGE "$HAVE" "$WANT"
  IMAGE=$(cat $APP/dashboard-image)
  # Tries again when the connection drops out, but not for an image that isn't
  # there: then it's quicker to go back to the version before.
  for wait in 1 2 4 8 15 30 0; do
    if SAID=$(docker pull -q "$IMAGE" 2>&1); then break; fi
    echo "$SAID"
    if [[ $SAID == *"not found"* || $SAID == *"manifest unknown"* || $SAID == *denied* ]]; then false; fi
    [ $wait != 0 ]; sleep $wait
  done
  install -m 0755 $APP/churn $D/app/churn
  install -m 0755 $D/app/churn /usr/local/bin/churn
  mkdir -p $SRV
  touch $SRV/.env; chmod 640 $SRV/.env
  sed -i '/^CHURN_DASHBOARD_IMAGE=/d;/^CHURN_TRUST_PROXY=/d;/^CHURN_APP_LINK=/d' $SRV/.env
  # Every device arrives through the app's relay, looking local, so an address
  # it claims to be forwarding for is never believed.
  printf 'CHURN_DASHBOARD_IMAGE=%s\nCHURN_TRUST_PROXY=off\nCHURN_APP_LINK=%s\n' "$IMAGE" "$(cat $APP/app-link)" >> $SRV/.env
  # Answers (the sign-in) are only there the first time.
  A=(); if [ -s $APP/answers ]; then install -m 0600 $APP/answers /run/churn-answers; A=(--answers /run/churn-answers); fi
  CHURN_DASHBOARD_IMAGE=$IMAGE churn --stacks server --non-interactive --download-dir $D/downloads --media-dir /films "${A[@]}"
  rm -f /run/churn-answers
  echo "$WANT" > $D/app/version
else
  # A replaced Linux disk has no installer and no images yet; both come back.
  [ -e /usr/local/bin/churn ] || install -m 0755 $D/app/churn /usr/local/bin/churn
  (cd $SRV && docker compose up -d --quiet-pull)
fi

# For the app's "these films are new" messages. Jellyfin then waits a minute in
# case a file is still being copied; the app has already waited, so 5 seconds do.
films() {
  local key; key=$(sed -n 's/^JELLYFIN_API_KEY=//p' $SRV/.env | tr -d "\"'")
  [ -n "$key" ] || return 0
  (umask 077; printf %s "$key" > $OUT/films-key)
  KEY=$key python3 - <<'P'
import json, os, urllib.request
def call(body=None):
    r = urllib.request.Request("http://127.0.0.1:8096/System/Configuration", body, {
        "Authorization": f'MediaBrowser Token="{os.environ["KEY"]}"', "Content-Type": "application/json"})
    return urllib.request.urlopen(r, timeout=10).read()
c = json.loads(call())
if c.get("LibraryMonitorDelay") != 5:
    c["LibraryMonitorDelay"] = 5
    call(json.dumps(c).encode())
P
}

# Jellyfin's health and info pages say yes while it is still loading; this one can
# only be answered once it has loaded, and "ready" must mean signing in works.
for _ in $(seq 240); do
  curl -fsS -m 2 http://127.0.0.1:4000/api/health >/dev/null 2>&1 && curl -fsS -m 2 http://127.0.0.1:8096/Branding/Configuration >/dev/null 2>&1 && { films || true; say ready "$(have)" ""; docker image prune -f >/dev/null; exit 0; }
  sleep 0.5
done
say failed "$(have)" "not healthy"
exit 1
