#!/bin/sh
# On the reMarkable: remove calibre-sync. Your books stay where they are: in the library
# folder and in the KOReader folder. Delete those yourself if you want them gone.
#
#   uninstall.sh            remove the app, the helper and the tripletap hook
#   uninstall.sh --all      also remove the settings (with your password) and the sync state
dir=/home/root/.local/share/calibre-sync

tt=/home/root/xovi-tripletap/config
if [ -f "$tt" ] && grep -q "# calibre-sync" "$tt"; then
  sed -i '/# calibre-sync$/d' "$tt"
  systemctl restart xovi-tripletap 2>/dev/null || true
  echo "Tripletap: unhooked"
fi

systemctl stop calibre-sync.path calibre-sync.service 2>/dev/null
rm -f /run/systemd/system/calibre-sync.path /run/systemd/system/calibre-sync.service \
      /run/systemd/system/xochitl.service.d/calibre-sync.conf
systemctl daemon-reload
rm -rf /run/calibre-sync /home/root/xovi/exthome/appload/calibre-sync
echo "App and helper: removed"

if [ "${1:-}" = "--all" ]; then
  rm -rf "$dir"
  echo "Settings and state: removed"
else
  rm -f "$dir/calibre-sync.sh" "$dir/start.sh"
  echo "Settings kept in $dir (uninstall.sh --all removes them)"
fi
echo "Restart the interface (or the tablet) to finish."
