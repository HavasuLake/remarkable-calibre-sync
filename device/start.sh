#!/bin/sh
# On the reMarkable: get the sync button ready. Everything this sets up lives in /run and
# is gone after a reboot, so it has to run again after each one. With tripletap installed
# (vellum add tripletap) this script hooks itself in once and then runs automatically
# every time tripletap starts xovi.
#
#   start.sh               set up and restart the interface (with xovi if present)
#   start.sh --no-restart  only set up (used by tripletap, which starts xovi itself)
#
# What it sets up:
#   - QML_XHR_ALLOW_FILE_READ/WRITE for the interface, so the app can write the request
#   - a systemd path unit: when /run/calibre-sync/request appears, calibre-sync.sh runs
dir=/home/root/.local/share/calibre-sync
run=/run/calibre-sync
restart=1
[ "${1:-}" = "--no-restart" ] && restart=0

# 0. Hook into tripletap (once; uninstall.sh removes it again).
tt=/home/root/xovi-tripletap/config
if [ -f "$tt" ]; then
  if grep -q "calibre-sync/start.sh --no-restart" "$tt"; then
    echo "Tripletap: already hooked in"
  else
    [ -n "$(tail -c1 "$tt")" ] && echo >> "$tt"
    echo "PRE_START_COMMANDS+=(\"$dir/start.sh --no-restart\")  # calibre-sync" >> "$tt"
    systemctl restart xovi-tripletap 2>/dev/null || true
    echo "Tripletap: hooked in (after a reboot: press the power button 3 times)"
  fi
else
  echo "Tripletap: not installed; run this script again after every reboot"
fi

# 1. File access for the app.
mkdir -p /run/systemd/system/xochitl.service.d
cat > /run/systemd/system/xochitl.service.d/calibre-sync.conf <<CONF
[Service]
Environment=QML_XHR_ALLOW_FILE_READ=1
Environment=QML_XHR_ALLOW_FILE_WRITE=1
CONF
echo "File access for the app: on"

# 2. The helper: a path unit that starts the sync when the app asks for it.
mkdir -p "$run"
rm -f "$run/request"
cat > /run/systemd/system/calibre-sync.service <<UNIT
[Unit]
Description=Sync books from a Calibre-Web shelf

[Service]
Type=oneshot
ExecStartPre=/bin/rm -f $run/request
ExecStart=/bin/sh $dir/calibre-sync.sh
UNIT
cat > /run/systemd/system/calibre-sync.path <<UNIT
[Unit]
Description=Wait for the Calibre sync button

[Path]
PathExists=$run/request
MakeDirectory=yes
UNIT
systemctl daemon-reload
systemctl restart calibre-sync.path && echo "Sync helper: on" || echo "Sync helper: could not start"

# 3. Restart the interface so the file access takes effect.
if [ "$restart" = 0 ]; then
  echo "Interface: not restarted (tripletap does that)"
elif [ -x /home/root/xovi/start ]; then
  echo "Restarting the interface with xovi ..."
  /home/root/xovi/start
else
  echo "Restarting the interface ..."
  systemctl restart xochitl
fi
