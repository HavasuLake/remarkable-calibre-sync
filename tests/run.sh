#!/usr/bin/env bash
# Tests for device/calibre-sync.sh against a fake Calibre-Web.
# Runs the script under busybox (sh, wget, awk, sed ...) with nothing else on PATH,
# close to what the reMarkable has.   Needs: python3, busybox.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'kill "$srv" 2>/dev/null || true; rm -rf "$tmp"' EXIT

command -v busybox >/dev/null || { echo "busybox is needed (apt install busybox)"; exit 1; }
mkdir -p "$tmp/bin"
for a in $(busybox --list); do ln -sf "$(command -v busybox)" "$tmp/bin/$a"; done
# Like on some reMarkables: no base64, od or openssl, so the login is encoded in awk.
rm -f "$tmp/bin/base64" "$tmp/bin/od" "$tmp/bin/openssl"
# ... and a head without -c.
rm -f "$tmp/bin/head"
printf '#!%s sh\ncase "$1" in -c*) echo "head: invalid option -- c" >&2; exit 1 ;; esac\nexec %s head "$@"\n' \
  "$(command -v busybox)" "$(command -v busybox)" > "$tmp/bin/head"
chmod +x "$tmp/bin/head"
# WGET=gnu tests with GNU wget instead of busybox wget (some systems have that).
[ "${WGET:-}" = gnu ] && ln -sf "$(command -v wget)" "$tmp/bin/wget"

port=$((20000 + RANDOM % 20000))
cat > "$tmp/shelf.json" <<'JSON'
{"user": "anna", "password": "geheim:&é", "per_page": 2, "shelves": [
  {"id": 1, "name": "Gelezen", "books": []},
  {"id": 2, "name": "To read", "books": []},
  {"id": 3, "name": "reMarkable", "public": true, "books": [
    {"id": 11, "uuid": "u-11", "title": "De & Avond", "authors": ["Gerard Reve"], "formats": ["epub", "pdf"]},
    {"id": 12, "uuid": "u-12", "title": "Only PDF: part 1/2", "authors": ["A", "B"], "formats": ["pdf"]},
    {"id": 13, "uuid": "u-13", "title": "No author", "authors": [], "formats": ["epub"]},
    {"id": 14, "uuid": "u-14", "title": "Mobi only", "authors": ["X"], "formats": ["mobi"]}
  ]}
]}
JSON
python3 "$here/tests/fake_calibre_web.py" "$port" "$tmp/shelf.json" & srv=$!
for _ in $(seq 50); do (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 0.1; done

export CALIBRE_SYNC_DIR="$tmp/data" CALIBRE_SYNC_RUN="$tmp/run" XOCHITL_DIR="$tmp/xochitl"
mkdir -p "$tmp/data" "$tmp/xochitl"
cat > "$tmp/data/config" <<CONF
CALIBRE_URL="http://127.0.0.1:$port/"
CALIBRE_USER="anna"
CALIBRE_PASSWORD='geheim:&é'
CALIBRE_SHELF="remarkable"
KOREADER_DIR="$tmp/books"
KOREADER_LINKS="yes"
CONF

sync() { PATH="$tmp/bin" "$tmp/bin/sh" "$here/device/calibre-sync.sh" --no-restart "$@"; }
fail=0
check() {  # check <description> <command...>
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}
docs() { grep -l '"DocumentType"' "$tmp"/xochitl/*.metadata 2>/dev/null | wc -l | tr -d ' '; }

echo "--- check"
out="$(sync --check 2>&1 || true)"; echo "$out"
check "check finds shelf by name (public suffix, case, paging)" grep -q 'has 3 book' <<<"$out"

echo "--- first sync"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "3 new, 1 without format" grep -q '3 new, 1 without a usable format' <<<"$out"
check "3 documents in library" [ "$(docs)" = 3 ]
check "folder Calibre exists" grep -l '"CollectionType"' "$tmp"/xochitl/*.metadata
folder="$(basename "$(grep -l '"CollectionType"' "$tmp"/xochitl/*.metadata)" .metadata)"
check "documents in the folder" [ "$(grep -l "\"parent\": \"$folder\"" "$tmp"/xochitl/*.metadata | wc -l)" = 3 ]
check "epub preferred" test -L "$tmp/books/De & Avond - Gerard Reve.epub"
check "title escaped in JSON" grep -q '"visibleName": "De & Avond"' "$tmp"/xochitl/*.metadata
check "pdf when no epub, slash made safe" test -L "$tmp/books/Only PDF_ part 1_2 - A.pdf"
check "no author, no dash" test -L "$tmp/books/No author.epub"
check "link points to library file" grep -q '^PK' "$tmp/books/No author.epub"
check "content says epub" grep -q "\"fileType\": \"epub\"" "$tmp"/xochitl/*.content
check "status file done" [ "$(head -n 1 "$tmp/run/status")" = done ]
check "last result written" grep -q '3 new' "$tmp/data/last-result.txt"

echo "--- second sync: nothing to do"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "up to date" grep -q 'Everything is up to date (3 book' <<<"$out"

echo "--- remove two books; one has a highlight"
avond="$(awk -F '\t' '$1 == "u-11" { print $2 }' "$tmp/data/state.tsv")"
mkdir -p "$tmp/xochitl/$avond"; echo note > "$tmp/xochitl/$avond/page.rm"
python3 - "$tmp/shelf.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
s = d["shelves"][2]
s["books"] = [b for b in s["books"] if b["id"] not in (11, 13)]
s["books"].append({"id": 15, "uuid": "u-15", "title": "Nieuw", "authors": ["C"], "formats": ["epub"]})
json.dump(d, open(sys.argv[1], "w"))
PY
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "1 new, 1 removed, 1 kept" grep -q '1 new, 1 removed, 1 kept' <<<"$out"
check "removed book gone from library and KOReader" [ ! -e "$tmp/books/No author.epub" ]
check "kept book still there" test -f "$tmp/xochitl/$avond.metadata"
check "kept book no longer managed" bash -c "! grep -q '^u-11' '$tmp/data/state.tsv'"
check "3 documents now" [ "$(docs)" = 3 ]

echo "--- deleted on the reMarkable while still on the shelf: comes back"
nieuw="$(awk -F '\t' '$1 == "u-15" { print $2 }' "$tmp/data/state.tsv")"
rm -f "$tmp/xochitl/$nieuw".*
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "re-added" grep -q '1 new' <<<"$out"
check "one link only" [ "$(ls "$tmp/books" | grep -c '^Nieuw')" = 1 ]

echo "--- folder deleted: a new one is made"
rm -f "$tmp/xochitl/$folder".*
python3 - "$tmp/shelf.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["shelves"][2]["books"].append({"id": 16, "uuid": "u-16", "title": "Zestien", "authors": [], "formats": ["epub"]})
json.dump(d, open(sys.argv[1], "w"))
PY
sync >/dev/null 2>&1
check "new folder" [ "$(grep -l '"CollectionType"' "$tmp"/xochitl/*.metadata | wc -l)" = 1 ]

echo "--- folder renamed in the settings"
echo 'LIBRARY_FOLDER="Boeken & zo"' >> "$tmp/data/config"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "rename reported" grep -q 'Folder renamed to "Boeken & zo"' <<<"$out"
check "one folder, new name" [ "$(grep -l '"visibleName": "Boeken & zo"' "$tmp"/xochitl/*.metadata | wc -l)" = 1 ]
check "no second folder" [ "$(grep -l '"CollectionType"' "$tmp"/xochitl/*.metadata | wc -l)" = 1 ]
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "renamed only once" grep -q 'Everything is up to date' <<<"$out"

echo "--- requests from the app"
echo check > "$tmp/run/request"
out="$(PATH="$tmp/bin" "$tmp/bin/sh" "$here/device/calibre-sync.sh" --from-request 2>&1 || true)"; echo "$out" | tail -n 1
check "check request runs a check" grep -q 'Connection works' <<<"$out"
check "request removed" [ ! -e "$tmp/run/request" ]
echo sync > "$tmp/run/request"
out="$(PATH="$tmp/bin" "$tmp/bin/sh" "$here/device/calibre-sync.sh" --from-request --no-restart 2>&1 || true)"; echo "$out" | tail -n 1
check "sync request runs a sync" grep -q 'Everything is up to date' <<<"$out"
python3 - "$tmp/shelf.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["shelves"][2]["books"].append({"id": 18, "uuid": "u-18", "title": "Achttien", "authors": [], "formats": ["epub"]})
json.dump(d, open(sys.argv[1], "w"))
PY
echo sync > "$tmp/run/request"
out="$(CALIBRE_SYNC_RESTART_CMD="touch $tmp/restarted" PATH="$tmp/bin" "$tmp/bin/sh" "$here/device/calibre-sync.sh" --from-request 2>&1 || true)"; echo "$out" | tail -n 1
check "app sync with changes asks for a restart" grep -q 'Tap Restart' <<<"$out"
check "status says restart-needed" [ "$(sed -n 3p "$tmp/run/status")" = restart-needed ]
check "no restart by itself" [ ! -e "$tmp/restarted" ]
echo restart > "$tmp/run/request"
CALIBRE_SYNC_RESTART_CMD="touch $tmp/restarted" PATH="$tmp/bin" "$tmp/bin/sh" "$here/device/calibre-sync.sh" --from-request >/dev/null 2>&1
check "restart request restarts right away" [ -e "$tmp/restarted" ]
check "config made private" [ "$(stat -c %a "$tmp/data/config")" = 600 ]

echo "--- without KOReader: library only"
sed -i 's/^KOREADER_LINKS=.*/KOREADER_LINKS="no"/' "$tmp/data/config"
python3 - "$tmp/shelf.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
s = d["shelves"][2]["books"]
s.append({"id": 17, "uuid": "u-17", "title": "Zeventien", "authors": ["Z"], "formats": ["epub"]})
s[:] = [b for b in s if b["id"] != 16]
json.dump(d, open(sys.argv[1], "w"))
PY
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "added without a link" grep -q '1 new, 1 removed' <<<"$out"
check "no KOReader link made" [ ! -e "$tmp/books/Zeventien - Z.epub" ]
check "in the library" grep -q '"visibleName": "Zeventien"' "$tmp"/xochitl/*.metadata
python3 - "$tmp/shelf.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
s = d["shelves"][2]["books"]
s[:] = [b for b in s if b["id"] != 17]
json.dump(d, open(sys.argv[1], "w"))
PY
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "book without link removed" grep -q '1 removed' <<<"$out"
check "state still readable" [ "$(grep -c '^u-' "$tmp/data/state.tsv")" = 3 ]

echo "--- errors"
sed -i 's/^CALIBRE_PASSWORD=.*/CALIBRE_PASSWORD="fout"/' "$tmp/data/config"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "wrong password explained" grep -q 'Calibre-Web refused the login' <<<"$out"
sed -i "s/^CALIBRE_PASSWORD=.*/CALIBRE_PASSWORD='geheim:\&é'/; s/^CALIBRE_SHELF=.*/CALIBRE_SHELF=\"Bestaat niet\"/" "$tmp/data/config"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "unknown shelf lists the shelves" grep -q 'Found: Gelezen, To read, reMarkable (Public)' <<<"$out"
sed -i "s#^CALIBRE_URL=.*#CALIBRE_URL=\"http://127.0.0.1:1\"#" "$tmp/data/config"
out="$(sync 2>&1 || true)"; echo "$out" | tail -n 1
check "unreachable explained" grep -q 'Cannot reach Calibre-Web' <<<"$out"
check "error in status" [ "$(head -n 1 "$tmp/run/status")" = error ]
check "lock released" [ ! -d "$tmp/run/lock" ]

[ "$fail" = 0 ] && echo "All tests passed." || { echo "Some tests failed."; exit 1; }
