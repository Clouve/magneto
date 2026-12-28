#!/bin/bash
# lib/ready-db-record.sh: whether an app's ready-made database was made from the app's current source (release 5.0.6).
#
# Gibbon's and Moodle's images carry a ready-made database for new sites (image/installer/<app>-ready.sql.gz) and its
# record (<app>-ready.json); apps/<app>/ready-db/make.sh writes both. When the app changes and make.sh is forgotten, new
# sites are still right, but the app's own installer makes them, slowly, and nothing else says so. So a test runs this
# check (tests/ready-db-record.test.sh), and so does a push: build.sh refuses one to UAT or prod.
#
# Source this file. It only defines functions and changes no shell option. It runs on bash 3.2 (the version macOS ships)
# and needs python3 (its standard library only). Docker only with an IMAGE.
#
#   ready_db_record_check APP_DIR [IMAGE]   one line on stdout for each thing that doesn't fit, with the app, what differs
#                                           and what to run. Status 0 when all fits or the app has no ready-made database,
#                                           1 when something doesn't or can't be read.
#   ready_db_record_check_all REPO          the same for each app in REPO/apps that has one. Finding none is a line too.
#   ready_db_record_image APP PASS_FILE     the ID of the app's image in a new-disk pass's record (lib/new-disk-passes.sh)
#
# Without IMAGE it compares what the source can say: the record's app; its version with the Dockerfile's <APP>_RELEASE, or
# <APP>_VERSION where there is no such line; its MySQL series with the last FROM in image/mysql/Dockerfile; and its sha256
# with the file. Its tables and rows have to be whole numbers, and its text what make.sh writes for its values: a start
# reads it line by line. With IMAGE, a build of the app's current source, it also compares the record's source with what that
# image says. apps/<app>/ready-db/source.sh is the app's command for that: a sh script that prints the sum and nothing
# else. It runs in a throwaway container of the image, as the image's user, with no network and no volume.

ready_db_record_check() {
    local dir="${1%/}" image="${2:-}" app run lines got
    app="$(basename "$dir")"
    run="Run apps/$app/ready-db/make.sh"
    [ -e "$dir/image/installer/ready-db.sh" ] || [ -e "$dir/image/installer/$app-ready.json" ] || [ -e "$dir/image/installer/$app-ready.sql.gz" ] || return 0
    lines="$(python3 -I - "$dir" "$app" <<'PY'
import hashlib, json, re, sys
folder, app = sys.argv[1:]
ready, name = folder + "/image/installer/%s-ready" % app, app.upper().replace("-", "_")
def read(path, mode="r"):
    try:
        with open(path, mode, newline=None if "b" in mode else "") as f: return f.read()
    except (OSError, UnicodeDecodeError): return None
def last(pattern, text):
    found = re.findall(pattern, text or "", re.M)
    return found[-1] if found else None
text = read(ready + ".json") or ""
try: record = json.loads(text)
except ValueError: record = None
if not isinstance(record, dict):
    print("image/installer/%s-ready.json is missing or can't be read" % app); sys.exit()
def differs(what, key, want, where):
    if want is None: print("%s can't be read from %s" % (what, where))
    elif record.get(key) != want: print("it was made for %s %s, and %s has %s" % (what, record.get(key), where, want))
dockerfile = read(folder + "/image/Dockerfile")
version = last(r'^ENV %s_RELEASE="?([^\s"]+)"?\s*$' % name, dockerfile) or last(r'^ENV %s_VERSION="?([^\s"]+)"?\s*$' % name, dockerfile)
differs("the app", "app", app, "the folder's name")
differs("version", "version", version, "image/Dockerfile")
base = last(r"^FROM (?:--\S+ )*(\S+)", read(folder + "/image/mysql/Dockerfile"))
series = re.search(r"(?:^|/)mysql:(\d+\.\d+)", base or "")
differs("MySQL", "mysql", series and series[1], "image/mysql/Dockerfile")
data = read(ready + ".sql.gz", "rb")
if data is None: print("image/installer/%s-ready.sql.gz is missing" % app)
elif record.get("sha256") != hashlib.sha256(data).hexdigest(): print("image/installer/%s-ready.sql.gz isn't the file its record names" % app)
if not record.get("source"): print("its record doesn't say what it was made from")
for what in "tables", "rows":
    if not re.match(r"[1-9][0-9]*\Z", str(record.get(what))): print("its record has no whole number of " + what)
# A start reads the record with sed, one key a line, and installs the slow way when it finds none.
if text != "{\n" + ",\n".join('  "%s": "%s"' % pair for pair in record.items()) + "\n}\n":
    print("image/installer/%s-ready.json isn't written as make.sh writes it, and a start reads it line by line" % app)
PY
)" || lines="python3 failed, so nothing could be compared"
    [ -z "$lines" ] || lines="$lines
"
    if [ -n "$image" ]; then
        if [ ! -f "$dir/ready-db/source.sh" ]; then
            lines="${lines}apps/$app/ready-db/source.sh is missing, so the image can't be asked what the file has to be made from
"
        elif ! got="$(docker run --rm -i --network none --entrypoint sh "$image" < "$dir/ready-db/source.sh" 2> /dev/null)" || [ -z "$got" ]; then
            lines="${lines}the image $image doesn't say what the file has to be made from (apps/$app/ready-db/source.sh failed in it)
"
        elif [ "$got" != "$(sed -n 's/^  "source": "\([^"\\]*\)",\{0,1\}$/\1/p' "$dir/image/installer/$app-ready.json" 2> /dev/null)" ]; then
            lines="${lines}what it was made from has changed since: the image's sum is $got
"
        fi
    fi
    [ -n "$lines" ] || return 0
    printf '%s' "$lines" | while IFS= read -r got; do echo "$app: its ready-made database doesn't fit its source: $got. $run"; done
    return 1
}

ready_db_record_check_all() {
    local dir rc=0 found=0
    for dir in "$1"/apps/*/; do
        dir="${dir%/}"
        [ -e "$dir/image/installer/ready-db.sh" ] || [ -e "$dir/image/installer/$(basename "$dir")-ready.json" ] || continue
        found=1
        ready_db_record_check "$dir" || rc=1
    done
    [ "$found" = 1 ] || { echo "no app in $1/apps has a ready-made database"; return 1; }
    return "$rc"
}

ready_db_record_image() {
    sed -n "s#^image=\([^ ]*/\)\{0,1\}$1\(:[^ /]*\)\{0,1\} \(sha256:[0-9a-f]*\)\$#\3#p" "$2" 2> /dev/null | head -n 1
}
