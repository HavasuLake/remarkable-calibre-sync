# remarkable-calibre-sync

Get the books from one **Calibre-Web shelf** onto your **reMarkable**, with a sync button
in AppLoad. Like Calibre-Web's Kobo sync, but for the reMarkable.

<img src="docs/screenshot.png" width="720" alt="The Calibre sync app: the sync button and the settings">

- Every book on the shelf lands in the normal **reMarkable library**, in a folder
  (default `Calibre`). If **KOReader** is installed, it also shows up in a KOReader folder
  (default `/home/root/Calibre`) as `Title - Author.epub`. It is one file, visible in
  both places. Without KOReader you only get the library folder.
- Take a book off the shelf and the next sync removes it from the reMarkable too, unless
  you wrote or highlighted in it. Then it stays, as your own document. (Set
  `DELETE_REMOVED="no"` to never remove anything.)
- epub is preferred, pdf is used when a book has no epub. Other formats are skipped.
- Nothing runs in the background: it syncs only when you tap the button.
- Set up on the reMarkable itself: address, login and shelf are filled in in the app.
- Works on your home network; no cloud involved.

## What you need

- A reMarkable with developer mode on and ssh access. Tested target: reMarkable Paper Pro
  (software 3.x). It should work on other models that run xovi and AppLoad.
- [xovi](https://github.com/asivery/xovi) with AppLoad. KOReader is optional.
- Recommended: tripletap (`vellum add tripletap`), so everything comes back by itself
  after a reboot.
- Calibre-Web with **OPDS** reachable (it is on by default at `/opds`) and a user that
  may download books. The reMarkable must be able to reach Calibre-Web, e.g. on the same
  wifi.

## Install

On your computer:

```sh
git clone https://github.com/HavasuLake/remarkable-calibre-sync
cd remarkable-calibre-sync
./install.sh                    # USB (10.11.99.1) or your ssh alias "remarkable"
./install.sh root@192.168.1.23  # or over wifi
```

This copies the app and the scripts and restarts the interface once.

Then, on the reMarkable, open **Calibre sync** in AppLoad. The first time it shows the
settings: fill in the Calibre-Web address (e.g. `http://192.168.1.10:8083`), your login,
the shelf and the folder name for the library (`Calibre` unless you change it), and tap
**Save and test**. It tells you right away whether it can reach
Calibre-Web and how many books are on the shelf; if the shelf name is wrong, it lists the
shelves it found.

Back on the main screen, tap **Sync books**. When books were added or removed, a
**Restart now** button appears: the library only shows the changes after the interface
restarts, and the restart runs the moment you tap it. (An automatic restart a few seconds
later turned out to wait for the next tap anyway, because the tablet idles in between.)

The settings are stored in `/home/root/.local/share/calibre-sync/config` (readable by root
only). A few extra settings (formats, the KOReader folder) are only in that file; see
[config.example](config.example). Test from the command line with:

```sh
ssh root@<reMarkable> sh /home/root/.local/share/calibre-sync/calibre-sync.sh --check
```

### After a reboot

The sync button needs a small setup that lives in `/run` and is gone after a reboot.
With tripletap installed, `start.sh` hooks itself into tripletap and runs every time
tripletap starts xovi (press the power button 3 times). Without tripletap, run after each
reboot:

```sh
ssh root@<reMarkable> sh /home/root/.local/share/calibre-sync/start.sh
```

If you tap the button and the app says the sync helper is not running, this is why.

### Sync from the command line

```sh
ssh root@<reMarkable> sh /home/root/.local/share/calibre-sync/calibre-sync.sh
```

From the command line the interface restarts right away when something changed.
Options: `--check` only tests the connection and counts the books on the shelf;
`--no-restart` never restarts the interface.

## How it works

```
AppLoad app ──writes──> /run/calibre-sync/request  ("sync" or "check")
                               │  (systemd path unit)
                               ▼
                        calibre-sync.sh ──OPDS + basic auth──> Calibre-Web
                               │
                ┌──────────────┴───────────────┐
   xochitl/<uuid>.epub + .metadata     /home/root/Calibre/Title - Author.epub
   (library, folder "Calibre")         (symlink, for KOReader)
```

- The app never goes on the network itself (network calls from an AppLoad app can crash
  the interface). It only writes the config and a request file, and reads the progress
  from `/run/calibre-sync/status`. For that the interface needs `QML_XHR_ALLOW_FILE_READ` and
  `QML_XHR_ALLOW_FILE_WRITE`, which `start.sh` sets with a systemd drop-in in `/run`.
- `calibre-sync.sh` is plain `sh` with `wget`, `awk` and `sed`, all on the reMarkable
  already (busybox and GNU wget both work). It finds the shelf in `/opds/shelfindex` (by
  name, also when Calibre-Web adds "(Public)"), reads all pages of `/opds/shelf/<id>`,
  and downloads `/opds/download/<id>/<format>/`.
- New books are written straight into the library folder
  (`/home/root/.local/share/remarkable/xochitl`) with a `.metadata` and `.content` file;
  the interface picks them up after a restart. What the tool manages is listed in
  `state.tsv` next to the config; anything else in your library is never touched.
- KOReader counts as installed when `/home/root/xovi/exthome/appload/koreader`,
  `/home/root/koreader` or `/opt/koreader` exists. Set `KOREADER_LINKS` to `yes` or `no`
  in the config to decide yourself. Install KOReader later and the next new books get a
  link; books synced before that do not.
- Change the folder name later and the next sync renames the existing folder; the books
  stay in it.
- "Has notes" means: pen strokes or highlights on the reMarkable, or highlights or notes
  in KOReader's `.sdr` folder.
- Deleted a synced book on the reMarkable while it is still on the shelf? The next sync
  brings it back, just like Kobo sync. Take it off the shelf to keep it away.

If you use the reMarkable cloud, synced books are uploaded to it like any other document.

## Uninstall

```sh
ssh root@<reMarkable> sh /home/root/.local/share/calibre-sync/uninstall.sh        # keeps settings
ssh root@<reMarkable> sh /home/root/.local/share/calibre-sync/uninstall.sh --all  # also settings
```

Your books stay in the library and the KOReader folder.

## Development

```sh
tests/run.sh              # sync script against a fake Calibre-Web, under busybox
WGET=gnu tests/run.sh     # the same with GNU wget
tools/build.sh            # rebuild dist/ after changing app/ (needs Qt 6 rcc)
```

`dist/` is committed, so installing does not need Qt.

## License

MIT
