#!/usr/bin/env bash
# Install calibre-sync on a reMarkable, from your computer (macOS or Linux).
#
# Needed first: developer mode on, ssh login works, xovi with AppLoad installed.
#
#   ./install.sh                     to ssh alias "remarkable", else root@10.11.99.1 (USB)
#   ./install.sh root@192.168.1.23   to another address, e.g. over wifi
#
# The settings (Calibre-Web address, login, shelf) are filled in on the reMarkable, in the
# app. Running this again updates the app and keeps your settings.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
default_host() {
  local h
  h="$(ssh -G remarkable 2>/dev/null | awk 'tolower($1) == "hostname" { print $2; exit }')"
  if [ -n "$h" ] && [ "$h" != remarkable ]; then echo remarkable; else echo root@10.11.99.1; fi
}
host="${1:-$(default_host)}"
dir=/home/root/.local/share/calibre-sync

[ -f "$here/dist/calibre-sync/resources.rcc" ] || { echo "dist/ is missing; run tools/build.sh first."; exit 1; }

# Reuse one ssh connection, so the password (if any) is asked only once.
ctl="$(mktemp -u /tmp/calibre-sync-ssh.XXXXXX)"
trap 'ssh -o ControlPath="$ctl" -O exit "$host" 2>/dev/null || true' EXIT
SSH=(ssh -o ControlMaster=auto -o ControlPath="$ctl" -o ControlPersist=60)

echo "Connecting to $host ..."
"${SSH[@]}" "$host" '[ -f /home/root/xovi/extensions.d/appload.so ]' || {
  echo "AppLoad not found on the reMarkable (/home/root/xovi/extensions.d/appload.so)."
  echo "Install xovi and AppLoad first."; exit 1; }

echo "Copying ..."
export COPYFILE_DISABLE=1
tar -C "$here" -cf - dist/calibre-sync device/calibre-sync.sh device/start.sh device/uninstall.sh config.example \
  | "${SSH[@]}" "$host" "
  set -e
  tmp=\$(mktemp -d)
  tar -C \"\$tmp\" -xf -
  app=/home/root/xovi/exthome/appload/calibre-sync
  mkdir -p \"\$app\" $dir
  cp -r \"\$tmp/dist/calibre-sync/.\" \"\$app/\"
  cp \"\$tmp/device/calibre-sync.sh\" \"\$tmp/device/start.sh\" \"\$tmp/device/uninstall.sh\" \"\$tmp/config.example\" $dir/
  chmod +x $dir/*.sh
  rm -rf \"\$tmp\"
"
if "${SSH[@]}" "$host" "[ -f $dir/config ]"; then
  echo "Testing the connection to Calibre-Web from the reMarkable ..."
  "${SSH[@]}" "$host" "sh $dir/calibre-sync.sh --check" || echo "(Check the settings in the app.)"
fi

echo
echo "Setting up the sync button (this restarts the interface) ..."
"${SSH[@]}" "$host" "sh $dir/start.sh"
cat <<TXT

Done. Open "Calibre sync" in AppLoad. The first time it shows the settings: fill in
the Calibre-Web address, your login and the shelf, and tap "Save and test".
Without tripletap, run this after every reboot of the reMarkable:
  ssh $host sh $dir/start.sh
TXT
