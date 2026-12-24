#!/bin/bash
# legacy-fixes.sh ROOT PACKAGE FIXES: runs as www-data (sc_as_www) at every start of a site on the image's version,
# before Apache. A site that this image installed or upgraded already has the fixed files: the build put them in the
# package and in the kept release zip (patch-vendor.php). One that an earlier image installed on the same SuiteCRM
# version keeps its own files, since a start on the same version copies none. For each "SHA256  FILE" line of FIXES,
# ROOT/FILE gets PACKAGE/FILE, the image's fixed copy, when it is SuiteCRM's own file (SHA256): the copy is written
# next to it and renamed over it, so a cut-off start leaves either file whole. It prints "fixed FILE" for each file
# it replaced and "other FILE" for one that is neither SuiteCRM's file nor the fixed copy, which stays as it is. A
# missing file prints nothing. Exit status 1 when a copy failed, 64 on a usage error, else 0.
set -u
[ "$#" -eq 3 ] && [ -d "$1" ] && [ -d "$2" ] && [ -r "$3" ] || { echo "usage: legacy-fixes.sh ROOT PACKAGE FIXES" >&2; exit 64; }
root=$1 package=$2 status=0
while read -r sha rel; do
    case $sha in '' | '#'*) continue ;; esac
    [ -f "$root/$rel" ] && [ ! -L "$root/$rel" ] || continue
    have=$(sha256sum < "$root/$rel" | cut -d' ' -f1)
    fixed=$(sha256sum < "$package/$rel" | cut -d' ' -f1)
    if [ "$have" = "$fixed" ]; then
        continue
    elif [ "$have" != "$sha" ]; then
        echo "other $rel"
        continue
    fi
    new="$(dirname "$root/$rel")/.$(basename "$rel").clouve-new"
    if cp -- "$package/$rel" "$new" && mv -f -- "$new" "$root/$rel"; then
        echo "fixed $rel"
    else
        rm -f -- "$new"
        status=1
    fi
done < "$3"
exit "$status"
