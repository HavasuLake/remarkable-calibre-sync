#!/bin/sh
# calibre-sync: copy the books on one Calibre-Web shelf to the reMarkable.
#
# Every book on the shelf ends up
#   - in the normal reMarkable library, in a folder (LIBRARY_FOLDER), and
#   - in KOREADER_DIR as "Title - Author.epub", a link to the same file, so KOReader
#     finds it under a readable name. One copy, visible in two places.
#
# Books that left the shelf are removed again (DELETE_REMOVED=yes), unless you wrote or
# highlighted in them: those stay, as your own document.
#
#   calibre-sync.sh               sync now, restart the interface if something changed
#   calibre-sync.sh --no-restart  sync now, never restart the interface
#   calibre-sync.sh --check       only test the connection and the shelf
#   calibre-sync.sh --from-request  what the app asked for in $RUN_DIR/request
#                                   ("sync" or "check"; used by the systemd unit)
#
# Uses only what the reMarkable has on board: sh, wget, awk, sed.
set -u

DATA_DIR="${CALIBRE_SYNC_DIR:-/home/root/.local/share/calibre-sync}"
RUN_DIR="${CALIBRE_SYNC_RUN:-/run/calibre-sync}"
XOCHITL_DIR="${XOCHITL_DIR:-/home/root/.local/share/remarkable/xochitl}"
CONFIG="${CALIBRE_SYNC_CONFIG:-$DATA_DIR/config}"
STATE="$DATA_DIR/state.tsv"        # calibre uuid, reMarkable uuid, link name, title
RESULT="$DATA_DIR/last-result.txt" # line 1: time, line 2: message
STATUS="$RUN_DIR/status"           # line 1: busy|done|error, line 2: message
WORK="$DATA_DIR/work"

mode=sync
restart=yes
for a in "$@"; do
  case "$a" in
    --no-restart) restart=no ;;
    --check) mode=check ;;
    --from-request) mode=request ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

# ---------------------------------------------------------------- settings
CALIBRE_URL=""
CALIBRE_USER=""
CALIBRE_PASSWORD=""
CALIBRE_SHELF=""
FORMATS="epub pdf"
LIBRARY_FOLDER="Calibre"
KOREADER_DIR="/home/root/Calibre"
DELETE_REMOVED="yes"
LANGUAGE="en"
if [ "$mode" = request ]; then
  # Read and remove the request first, so the path unit does not fire again.
  req="$(head -n 1 "$RUN_DIR/request" 2>/dev/null)"
  rm -f "$RUN_DIR/request"
  case "$req" in check*) mode=check ;; *) mode=sync ;; esac
fi
if [ -f "$CONFIG" ]; then
  chmod 600 "$CONFIG" 2>/dev/null  # it holds a password; the app may have written it
  . "$CONFIG"
fi
CALIBRE_URL="${CALIBRE_URL%/}"

# ---------------------------------------------------------------- messages
# t <key> [args...]: one line of text in LANGUAGE (nl or en).
t() {
  k="$1"; shift
  if [ "$LANGUAGE" = nl ]; then
    case "$k" in
      noconfig) m="Nog niet ingesteld: vul $CONFIG in." ;;
      busy) m="Er loopt al een sync." ;;
      shelves) m="Verbinden met Calibre-Web ..." ;;
      noshelf) m="Shelf \"%s\" niet gevonden. Gevonden: %s" ;;
      list) m="Shelf \"%s\" ophalen ..." ;;
      neterr) m="Calibre-Web niet bereikbaar (%s). Zit je op hetzelfde netwerk?" ;;
      autherr) m="Inloggen bij Calibre-Web lukt niet: kijk gebruikersnaam en wachtwoord na." ;;
      checkok) m="Verbinding werkt. Shelf \"%s\" heeft %s boek(en)." ;;
      down) m="Downloaden %s/%s: %s" ;;
      apply) m="Bibliotheek bijwerken ..." ;;
      nothing) m="Alles is al bij (%s boek(en) op de shelf)." ;;
      added) m="%s nieuw" ;;
      removed) m="%s verwijderd" ;;
      kept) m="%s bewaard (met aantekeningen)" ;;
      failed) m="%s mislukt" ;;
      noformat) m="%s zonder bruikbaar formaat" ;;
      restart) m="%s. De interface herstart om ze te tonen ..." ;;
      *) m="$k" ;;
    esac
  else
    case "$k" in
      noconfig) m="Not set up yet: fill in $CONFIG." ;;
      busy) m="A sync is already running." ;;
      shelves) m="Connecting to Calibre-Web ..." ;;
      noshelf) m="Shelf \"%s\" not found. Found: %s" ;;
      list) m="Reading shelf \"%s\" ..." ;;
      neterr) m="Cannot reach Calibre-Web (%s). Are you on the same network?" ;;
      autherr) m="Calibre-Web refused the login: check user name and password." ;;
      checkok) m="Connection works. Shelf \"%s\" has %s book(s)." ;;
      down) m="Downloading %s/%s: %s" ;;
      apply) m="Updating the library ..." ;;
      nothing) m="Everything is up to date (%s book(s) on the shelf)." ;;
      added) m="%s new" ;;
      removed) m="%s removed" ;;
      kept) m="%s kept (has notes)" ;;
      failed) m="%s failed" ;;
      noformat) m="%s without a usable format" ;;
      restart) m="%s. Restarting the interface to show them ..." ;;
      *) m="$k" ;;
    esac
  fi
  # shellcheck disable=SC2059
  printf "$m\n" "$@"
}

status() {  # status busy|done|error <message>
  mkdir -p "$RUN_DIR"
  printf '%s\n%s\n' "$1" "$2" > "$STATUS.tmp" && mv "$STATUS.tmp" "$STATUS"
  echo "$2" >&2
}

finish() {  # finish done|error <message>: status + persistent result, then exit
  status "$1" "$2"
  if [ "$mode" = sync ]; then
    mkdir -p "$DATA_DIR"
    printf '%s\n%s\n%s\n' "$(date '+%Y-%m-%d %H:%M')" "$2" "$1" > "$RESULT"
  fi
  rm -rf "$WORK"
  rmdir "$RUN_DIR/lock" 2>/dev/null
  [ "$1" = done ] && exit 0
  exit 1
}

# ---------------------------------------------------------------- helpers
# base64 of stdin, in awk (not every reMarkable has a base64 command).
b64() {
  od -An -v -tu1 | awk '
    BEGIN { a = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" }
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END {
      for (i = 0; i < n; i += 3) {
        x = b[i] * 65536 + (i + 1 < n ? b[i + 1] : 0) * 256 + (i + 2 < n ? b[i + 2] : 0)
        o = o substr(a, int(x / 262144) % 64 + 1, 1) substr(a, int(x / 4096) % 64 + 1, 1)
        o = o (i + 1 < n ? substr(a, int(x / 64) % 64 + 1, 1) : "=")
        o = o (i + 2 < n ? substr(a, x % 64 + 1, 1) : "=")
      }
      print o
    }'
}

AUTH=""
if [ -n "$CALIBRE_USER" ]; then
  AUTH="Authorization: Basic $(printf '%s:%s' "$CALIBRE_USER" "$CALIBRE_PASSWORD" | b64)"
fi

# fetch <path or url> <outfile>: 0 when it worked; on failure the reason is in $WORK/err.
# GNU wget says nothing at all with -q, also not why it failed; busybox wget has no -nv.
if wget --help 2>&1 | grep -q -- --no-verbose; then QUIET=-nv; else QUIET=-q; fi
fetch() {
  case "$1" in http://*|https://*) u="$1" ;; *) u="$CALIBRE_URL$1" ;; esac
  if [ -n "$AUTH" ]; then
    wget $QUIET -T 30 -O "$2" --header "$AUTH" "$u" 2> "$WORK/err"
  else
    wget $QUIET -T 30 -O "$2" "$u" 2> "$WORK/err"
  fi
  rc=$?
  [ "$rc" = 0 ] || { echo "exit $rc" >> "$WORK/err"; return 1; }
}

fetch_or_die() {
  if ! fetch "$1" "$2"; then
    # GNU wget: exit code 6 is "authentication failed".
    if grep -q -E '401|403|[Uu]nauthori[sz]ed|^exit 6$' "$WORK/err"; then finish error "$(t autherr)"; fi
    finish error "$(t neterr "$(head -n 1 "$WORK/err" | cut -c1-80)")"
  fi
}

# opds_entries <feed.xml>: one line per <entry>, tab separated:
#   id, title, author, then "type href" pairs of its links.
# Also prints "NEXT<tab>href" when the feed has a next page.
opds_entries() {
  awk '
    function attr(tag, name,   r) {
      if (match(tag, name "=\"[^\"]*\"")) { r = substr(tag, RSTART, RLENGTH); sub(/^[^"]*"/, "", r); sub(/"$/, "", r); return r }
      return ""
    }
    function text(s, name,   r) {
      if (match(s, "<" name "[^>]*>[^<]*</" name ">")) { r = substr(s, RSTART, RLENGTH); sub(/^<[^>]*>/, "", r); sub(/<[^<]*$/, "", r); return unxml(r) }
      return ""
    }
    function unxml(s) {
      gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&quot;/, "\"", s); gsub(/&#39;/, "\047", s); gsub(/&apos;/, "\047", s)
      gsub(/&amp;/, "\\&", s); gsub(/[\t]/, " ", s); gsub(/^ +| +$/, "", s); return s
    }
    { buf = buf " " $0 }
    END {
      n = split(buf, parts, "<entry>")
      head = parts[1]
      while (match(head, "<link[^>]*>")) {
        l = substr(head, RSTART, RLENGTH); head = substr(head, RSTART + RLENGTH)
        if (attr(l, "rel") == "next") print "NEXT\t" unxml(attr(l, "href"))
      }
      for (i = 2; i <= n; i++) {
        e = parts[i]; sub(/<\/entry>.*/, "", e)
        au = ""
        if (match(e, "<author>[^<]*<name>[^<]*</name>")) au = text(substr(e, RSTART, RLENGTH), "name")
        ti = text(e, "title"); if (ti == "") ti = "?"
        if (au == "") au = "_"   # never empty: read would merge empty tab fields
        line = text(e, "id") "\t" ti "\t" au
        rest = e
        while (match(rest, "<link[^>]*>")) {
          l = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
          line = line "\t" attr(l, "type") " " unxml(attr(l, "href"))
        }
        print line
      }
    }' "$1"
}

# all_entries <path>: entries of a feed and all its next pages (max 100 pages).
all_entries() {
  next="$1"; page=0
  while [ -n "$next" ] && [ "$page" -lt 100 ]; do
    fetch_or_die "$next" "$WORK/feed.xml"
    opds_entries "$WORK/feed.xml" > "$WORK/page.tsv"
    grep -v '^NEXT	' "$WORK/page.tsv"
    next="$(grep '^NEXT	' "$WORK/page.tsv" | head -n 1 | cut -f2)"
    page=$((page + 1))
  done
}

json_str() {  # escape for a JSON string
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

safe_name() {  # a file name KOReader and the file system both like
  printf '%s' "$1" | tr '/\\:*?"<>|' '_________' | tr -d '\000-\037' | cut -c1-120 | sed 's/[. ]*$//'
}

new_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid
  else od -An -N16 -tx1 /dev/urandom | tr -d ' \n' | sed 's/\(........\)\(....\)\(....\)\(....\)\(............\)/\1-\2-\3-\4-\5/'
  fi
}

now_ms() { echo "$(date +%s)000"; }

# Is this document still in the reMarkable library?
present() { [ -f "$XOCHITL_DIR/$1.metadata" ]; }

# Did the user write or highlight in this book (on the reMarkable or in KOReader)?
has_notes() {  # has_notes <rm uuid> <link name>
  for d in "$XOCHITL_DIR/$1" "$XOCHITL_DIR/$1.highlights"; do
    [ -d "$d" ] && [ -n "$(ls -A "$d" 2>/dev/null)" ] && return 0
  done
  sdr="$KOREADER_DIR/${2%.*}.sdr"
  [ -d "$sdr" ] && cat "$sdr"/metadata.*.lua 2>/dev/null | grep -q -E 'pos0|\["highlight"\]|\["note"\]' && return 0
  return 1
}

# The library folder: from the state, else an existing folder with that name, else new.
library_folder() {
  f="$(sed -n 's/^#folder	//p' "$STATE" 2>/dev/null | head -n 1)"
  if [ -n "$f" ] && [ -f "$XOCHITL_DIR/$f.metadata" ] && ! grep -q '"deleted": *true' "$XOCHITL_DIR/$f.metadata" \
     && ! grep -q '"parent": *"trash"' "$XOCHITL_DIR/$f.metadata"; then
    echo "$f"; return
  fi
  want="$(json_str "$LIBRARY_FOLDER")"
  for m in "$XOCHITL_DIR"/*.metadata; do
    [ -f "$m" ] || continue
    grep -q '"type": *"CollectionType"' "$m" || continue
    grep -q "\"visibleName\": *\"$want\"" "$m" || continue
    grep -q '"parent": *""' "$m" || continue
    grep -q '"deleted": *true' "$m" && continue
    basename "$m" .metadata; return
  done
  f="$(new_uuid)"
  ms="$(now_ms)"
  cat > "$XOCHITL_DIR/$f.metadata" <<JSON
{
    "createdTime": "$ms",
    "deleted": false,
    "lastModified": "$ms",
    "metadatamodified": false,
    "modified": false,
    "parent": "",
    "pinned": false,
    "synced": false,
    "type": "CollectionType",
    "version": 0,
    "visibleName": "$want"
}
JSON
  echo '{}' > "$XOCHITL_DIR/$f.content"
  echo "$f"
}

restart_ui() {
  if [ -x /home/root/xovi/start ]; then /home/root/xovi/start >/dev/null 2>&1
  else systemctl restart xochitl
  fi
}

# ---------------------------------------------------------------- start
mkdir -p "$DATA_DIR" "$RUN_DIR"
if ! mkdir "$RUN_DIR/lock" 2>/dev/null; then
  # A lock older than 30 minutes is left over from a crash.
  if [ -n "$(find "$RUN_DIR/lock" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
    rmdir "$RUN_DIR/lock"; mkdir "$RUN_DIR/lock"
  else
    t busy; exit 1
  fi
fi
rm -rf "$WORK"; mkdir -p "$WORK"
touch "$STATE"

if [ -z "$CALIBRE_URL" ] || [ -z "$CALIBRE_SHELF" ]; then finish error "$(t noconfig)"; fi

# 1. Which shelf?
status busy "$(t shelves)"
case "$CALIBRE_SHELF" in
  *[!0-9]*) shelf_path="" ;;
  *) shelf_path="/opds/shelf/$CALIBRE_SHELF" ;;
esac
if [ -z "$shelf_path" ]; then
  all_entries /opds/shelfindex > "$WORK/shelves.tsv"
  # Public shelves are called "Name (Public)" (or translated); match the start too.
  shelf_path="$(awk -F '\t' -v want="$CALIBRE_SHELF" '
    { t = tolower($2); w = tolower(want) }
    t == w || index(t, w " (") == 1 { print $1; exit }' "$WORK/shelves.tsv")"
  if [ -z "$shelf_path" ]; then
    finish error "$(t noshelf "$CALIBRE_SHELF" "$(cut -f2 "$WORK/shelves.tsv" | tr '\n' ',' | sed 's/,$//; s/,/, /g')")"
  fi
fi

# 2. What is on it? One line per book: uuid, title, author, format, href.
status busy "$(t list "$CALIBRE_SHELF")"
all_entries "$shelf_path" > "$WORK/entries.tsv"
: > "$WORK/books.tsv"; noformat=0
while IFS='	' read -r id title author links; do
  uuid="${id#urn:uuid:}"
  [ -n "$uuid" ] || continue
  pick=""
  for f in $FORMATS; do
    href="$(printf '%s\n' "$links" | tr '\t' '\n' | awk -v f="$f" '
      { split($0, p, " ") } p[2] ~ "/opds/download/" && tolower(p[2]) ~ "/" f "/?$" { print p[2]; exit }')"
    if [ -n "$href" ]; then pick="$f	$href"; break; fi
  done
  if [ -z "$pick" ]; then noformat=$((noformat + 1)); continue; fi
  printf '%s\t%s\t%s\t%s\n' "$uuid" "$title" "$author" "$pick" >> "$WORK/books.tsv"
done < "$WORK/entries.tsv"
total="$(wc -l < "$WORK/books.tsv" | tr -d ' ')"

if [ "$mode" = check ]; then finish done "$(t checkok "$CALIBRE_SHELF" "$total")"; fi

# 3. Download what is new (or what you deleted on the reMarkable while it is still on the shelf).
: > "$WORK/new.tsv"
grep -v '^#' "$STATE" > "$WORK/state.tsv"
while IFS='	' read -r uuid title author fmt href; do
  rmid="$(awk -F '\t' -v u="$uuid" '$1 == u { print $2; exit }' "$WORK/state.tsv")"
  if [ -n "$rmid" ] && present "$rmid"; then continue; fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$uuid" "$title" "$author" "$fmt" "$href" >> "$WORK/new.tsv"
done < "$WORK/books.tsv"

todo="$(wc -l < "$WORK/new.tsv" | tr -d ' ')"
i=0; failed=0
mkdir -p "$WORK/files"
while IFS='	' read -r uuid title author fmt href; do
  i=$((i + 1))
  status busy "$(t down "$i" "$todo" "$title")"
  out="$WORK/files/$uuid.$fmt"
  if fetch "$href" "$out" && [ -s "$out" ]; then
    # An epub is a zip file and starts with "PK", a pdf with "%PDF".
    magic="$(head -c 4 "$out")"
    case "$fmt:$magic" in
      epub:PK*|pdf:%PDF*) printf '%s\t%s\t%s\t%s\n' "$uuid" "$title" "$author" "$fmt" >> "$WORK/got.tsv" ;;
      *) failed=$((failed + 1)); rm -f "$out" ;;
    esac
  else
    failed=$((failed + 1)); rm -f "$out"
  fi
done < "$WORK/new.tsv"
touch "$WORK/got.tsv"

# 4. Which books left the shelf?
: > "$WORK/gone.tsv"
if [ "$DELETE_REMOVED" = yes ]; then
  while IFS='	' read -r uuid rmid link title; do
    grep -q "^$uuid	" "$WORK/books.tsv" || printf '%s\t%s\t%s\t%s\n' "$uuid" "$rmid" "$link" "$title" >> "$WORK/gone.tsv"
  done < "$WORK/state.tsv"
fi

added="$(wc -l < "$WORK/got.tsv" | tr -d ' ')"
if [ "$added" = 0 ] && [ ! -s "$WORK/gone.tsv" ]; then
  # Nothing to change in the library; still drop state lines whose document is gone for good.
  msg="$(t nothing "$total")"
  [ "$failed" -gt 0 ] && msg="$msg $(t failed "$failed")."
  [ "$noformat" -gt 0 ] && msg="$msg $(t noformat "$noformat")."
  finish done "$msg"
fi

# 5. Change the library.
status busy "$(t apply)"
folder="$(library_folder)"
mkdir -p "$KOREADER_DIR"
removed=0; kept=0
cp "$WORK/state.tsv" "$WORK/state.new"

while IFS='	' read -r uuid rmid link title; do
  if present "$rmid" && has_notes "$rmid" "$link"; then
    kept=$((kept + 1))
  else
    rm -rf "${XOCHITL_DIR:?}/$rmid" "$XOCHITL_DIR/$rmid".*
    [ -n "$link" ] && rm -rf "$KOREADER_DIR/$link" "$KOREADER_DIR/${link%.*}.sdr"
    removed=$((removed + 1))
  fi
  # Either way it is no longer ours to manage.
  awk -F '\t' -v u="$uuid" '$1 != u' "$WORK/state.new" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.new"
done < "$WORK/gone.tsv"

while IFS='	' read -r uuid title author fmt; do
  # Re-added after you deleted it on the reMarkable: clean up the old link first.
  old="$(awk -F '\t' -v u="$uuid" '$1 == u { print $3; exit }' "$WORK/state.new")"
  [ -n "$old" ] && rm -f "$KOREADER_DIR/$old"
  awk -F '\t' -v u="$uuid" '$1 != u' "$WORK/state.new" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.new"

  rmid="$(new_uuid)"
  mv "$WORK/files/$uuid.$fmt" "$XOCHITL_DIR/$rmid.$fmt"
  ms="$(now_ms)"
  name="$title"
  cat > "$XOCHITL_DIR/$rmid.metadata" <<JSON
{
    "createdTime": "$ms",
    "deleted": false,
    "lastModified": "$ms",
    "lastOpened": "0",
    "lastOpenedPage": 0,
    "metadatamodified": false,
    "modified": false,
    "parent": "$folder",
    "pinned": false,
    "synced": false,
    "type": "DocumentType",
    "version": 0,
    "visibleName": "$(json_str "$name")"
}
JSON
  printf '{\n    "fileType": "%s"\n}\n' "$fmt" > "$XOCHITL_DIR/$rmid.content"

  [ "$author" = _ ] && author=""
  base="$(safe_name "$title${author:+ - $author}")"
  [ -n "$base" ] || base="$uuid"
  link="$base.$fmt"; n=2
  while [ -e "$KOREADER_DIR/$link" ] || [ -L "$KOREADER_DIR/$link" ]; do link="$base ($n).$fmt"; n=$((n + 1)); done
  ln -s "$XOCHITL_DIR/$rmid.$fmt" "$KOREADER_DIR/$link"
  printf '%s\t%s\t%s\t%s\n' "$uuid" "$rmid" "$link" "$title" >> "$WORK/state.new"
done < "$WORK/got.tsv"

{ printf '#folder\t%s\n' "$folder"; cat "$WORK/state.new"; } > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"

msg=""
[ "$added" -gt 0 ] && msg="$(t added "$added")"
[ "$removed" -gt 0 ] && msg="${msg:+$msg, }$(t removed "$removed")"
[ "$kept" -gt 0 ] && msg="${msg:+$msg, }$(t kept "$kept")"
[ "$failed" -gt 0 ] && msg="${msg:+$msg, }$(t failed "$failed")"
[ "$noformat" -gt 0 ] && msg="${msg:+$msg, }$(t noformat "$noformat")"

if [ "$restart" = yes ] && { [ "$added" -gt 0 ] || [ "$removed" -gt 0 ]; }; then
  msg="$(t restart "$msg")"
  status done "$msg"
  mkdir -p "$DATA_DIR"
  printf '%s\n%s\n%s\n' "$(date '+%Y-%m-%d %H:%M')" "$msg" done > "$RESULT"
  rm -rf "$WORK"; rmdir "$RUN_DIR/lock" 2>/dev/null
  # Give the app a moment to show the message; the restart closes it.
  sleep 3
  restart_ui
  exit 0
fi
finish done "$msg."
