#!/bin/bash
# ============================================================================
# A start puts right folders and files that their owner can't open
# (D503-1350 round 2, FR5's M3)
# ============================================================================
# A chmod -R 644 or 600 by mistake leaves folders that www-data can't enter.
# 5.0.2's starts ran chown -R and chmod -R as root and repaired them in one
# start. The passes that work as www-data, or only on what is wrong, must end
# the same: Moodle's stopped at the first closed folder, and with it the start.
#
# In each image, as root and with no network, the image's own step runs on a
# tree with folders and files of modes 000, 311, 444, 600 and 644, www-data's
# and root's, each folder with two more closed folders and a file below it,
# and again with the tree's own top folder at 000. It must end with status 0
# and with every owner, group and mode as 5.0.2's commands leave them on a
# twin tree:
#   moodle     site_tree_to_www_data on the site; the start's two lines on
#              moodledata
#   gibbon     upgrade.sh's ownership pass; the start's uploads/cache step
#   wordpress  fix_uploads_permissions on wp-content/uploads
#   owncloud   25-chown.sh's chown_tree, on the code and on the data volume
#   suitecrm   the upgrade's up_own and sc_clear (code and upload folders)
#   odoo       give_to_odoo, on the data and on the add-ons volume
# ownCloud, SuiteCRM's up_own and Odoo change owners only, as 5.0.2 did.
# LimeSurvey's and Nextcloud's starts have no such pass.
#
# Usage: bash tests/closed-folders.test.sh [--image <app>=<ref>]... [<app>]...
#        (default: r0.clv.zone/e2eorg/<app>:latest, all six). About 20 seconds.
# ============================================================================
set -uo pipefail
APPS=(moodle gibbon wordpress owncloud suitecrm odoo)
declare -A IMAGE; for a in "${APPS[@]}"; do IMAGE[$a]="r0.clv.zone/e2eorg/$a:latest"; done
RUN=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image) a="${2%%=*}"; if [[ "${2:-}" != *=?* || -z "${IMAGE[$a]+x}" ]]; then echo "--image takes <app>=<ref>, <app> one of ${APPS[*]}" >&2; exit 2; fi
      IMAGE[$a]="${2#*=}"; shift 2 ;;
    *) if [ -z "${IMAGE[$1]+x}" ]; then echo "no app $1; one of ${APPS[*]}" >&2; exit 2; fi; RUN+=("$1"); shift ;;
  esac
done
[ "${#RUN[@]}" -gt 0 ] || RUN=("${APPS[@]}")
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf -- "$WORK"' EXIT

cat > "$WORK/lib.sh" <<'IN'
set -u
RED='' GREEN='' YELLOW='' NC=''
# damage DIR OWNER [TOPMODE]
damage() {
  local d m who
  mkdir -p "$1/a/b"; chown "$2" "$1" "$1/a" "$1/a/b"
  for m in 000 311 444 600 644; do
    for who in "$2" root:root; do
      d="$1/a/b/$m-${who%%:*}"; mkdir -p "$d/in/deep"
      echo x > "$d/f"; echo x > "$d/in/deep/g"; echo x > "$d.file"
      chown -R "$who" "$d" "$d.file"; chmod "$m" "$d.file" "$d/in/deep" "$d/in" "$d"
    done
  done
  ln -s /etc/passwd "$1/a/link"; chown -h "$2" "$1/a/link"; chmod "${3:-755}" "$1"
}
show() { (cd "$1" && find . -printf '%p %y %u:%g %m\n' | sort); }
# judge NAME STATUS NEW REFERENCE
judge() {
  local d; d="$(diff <(show "$4") <(show "$3") | grep -c '^>')"
  if [ "$2 $d" = "0 0" ]; then echo "PASS $1"; else echo "FAIL $1: status $2, $d entries differ from 5.0.2's; $(head -n 1 /tmp/err)"; fi
}
fn() { sed -n "/^$1() {/,/^}/p" "$2"; }
IN
cat > "$WORK/moodle.sh" <<'IN'
I=/clouve/moodle/installer; . $I/www-data.sh; . $I/stamp.sh; . $I/install-gate.sh; . $I/install-record.sh
for top in 755 000; do
  damage /s/ref$top www-data:www-data $top; damage /s/new$top www-data:www-data $top
  chown -hR www-data:www-data /s/ref$top; chmod -R 755 /s/ref$top
  MOODLE_INSTALL_PATH=/s/new$top; site_tree_to_www_data > /dev/null 2> /tmp/err
  judge "moodle: the site, its own folder at $top" $? /s/new$top /s/ref$top
  damage /d/ref$top www-data:www-data $top; damage /d/new$top www-data:www-data $top
  chown -hR www-data:www-data /d/ref$top; chmod -R 0777 /d/ref$top
  lines="$(grep -E '^ch(own|mod) -R .* "\$MOODLEDATA_PATH"$' $I/entrypoint.sh)"; [ "$(wc -l <<< "$lines")" = 2 ] || echo "FAIL moodle: the start's two lines on moodledata"
  MOODLEDATA_PATH=/d/new$top; (set -e; eval "$lines") 2> /tmp/err
  judge "moodle: moodledata, its own folder at $top" $? /d/new$top /d/ref$top
done
IN
cat > "$WORK/gibbon.sh" <<'IN'
I=/clouve/gibbon/installer; . $I/www-data.sh; . $I/root-paths.sh; . $I/site-user.sh
eval "$(fn clear_uploads_cache $I/entrypoint.sh; fn _clear_uploads_cache_here $I/entrypoint.sh)"
for top in 755 000; do
  damage /s/ref$top www-data:www-data $top; damage /s/new$top www-data:www-data $top
  chown -hR www-data:www-data /s/ref$top; chmod -R 755 /s/ref$top
  export GIBBON_INSTALL_PATH=/s/new$top
  (set -e; eval "$(sed -n '/^echo "Setting ownership of all Gibbon files/,/^reap_www_data "chmod 755"/p' $I/upgrade.sh)") > /dev/null 2> /tmp/err
  judge "gibbon: an upgrade's pass over the site, its own folder at $top" $? /s/new$top /s/ref$top
  damage $GIBBON_INSTALL_PATH/uploads/cache www-data:www-data $top; chown www-data:www-data $GIBBON_INSTALL_PATH/uploads
  mkdir -p /c; chown www-data:www-data /c; chmod 755 /c
  (set -e; clear_uploads_cache) > /dev/null 2> /tmp/err
  judge "gibbon: uploads/cache, the folder itself at $top" $? $GIBBON_INSTALL_PATH/uploads/cache /c
done
IN
cat > "$WORK/wordpress.sh" <<'IN'
I=/clouve/wordpress/installer; . $I/root-paths.sh; . $I/lib.sh; WP_WWW_NAMES=()
eval "$(fn fix_uploads_permissions $I/entrypoint.sh; fn _fix_uploads_here $I/entrypoint.sh)"
for top in 755 000; do
  for w in ref new; do mkdir -p /s/$w$top/wp-content; chown www-data:www-data /s/$w$top /s/$w$top/wp-content; damage /s/$w$top/wp-content/uploads www-data:www-data $top; done
  chown -hR www-data:www-data /s/ref$top/wp-content/uploads; chmod -R 755 /s/ref$top/wp-content/uploads
  WP_DIR=/s/new$top; fix_uploads_permissions > /tmp/out 2>&1; rc=$?; grep -v 'INFO\|SUCCESS' /tmp/out > /tmp/err
  judge "wordpress: wp-content/uploads, the folder itself at $top" $rc /s/new$top /s/ref$top
done
IN
cat > "$WORK/owncloud.sh" <<'IN'
eval "$(fn chown_tree /etc/owncloud.d/25-chown.sh)"; OWNCLOUD_VOLUME_ROOT=/mnt/data
for w in code data; do for top in 755 000; do
  damage /$w/ref$top www-data:root $top; damage /$w/new$top www-data:root $top; chown -hR www-data:root /$w/ref$top
  chown_tree /$w/new$top 2> /tmp/err; judge "owncloud: the $w volume's owners, its own folder at $top" $? /$w/new$top /$w/ref$top
done; done
IN
cat > "$WORK/suitecrm.sh" <<'IN'
. /clouve/suitecrm/installer/lib.sh; eval "$(grep '^parent_of()' /clouve/suitecrm/installer/upgrade.sh; fn parent_of /clouve/suitecrm/installer/upgrade.sh; fn up_own /clouve/suitecrm/installer/upgrade.sh)" 2> /dev/null
L=$SC_ROOT/public/legacy; mkdir -p "$SC_ROOT/tmp" "$L"; chown www-data:www-data "$SC_ROOT" "$SC_ROOT/tmp" "$SC_ROOT/public" "$L"; mkdir -m 700 "$SC_STATE_DIR"
for w in modules upload; do for top in 755 000; do
  damage "$L/$w$top" www-data:www-data $top; damage /s/$w$top www-data:www-data $top; chown -hR www-data:www-data /s/$w$top
  up_own "$L/$w$top" 2> /tmp/err; judge "suitecrm: up_own on $w, the folder itself at $top" $? "$L/$w$top" /s/$w$top
done; done
damage "$L/more" www-data:www-data 000; sc_clear public/legacy ! -name 'upload*' 2> /tmp/err; rc=$?
if [ "$rc $(ls "$L" | xargs)" = "0 upload000 upload755" ]; then echo "PASS suitecrm: sc_clear empties a folder with closed folders in it, all but uploads"
else echo "FAIL suitecrm: sc_clear empties a folder with closed folders in it, all but uploads: status $rc, left $(ls "$L" | xargs)"; fi
IN
cat > "$WORK/odoo.sh" <<'IN'
eval "$(fn give_to_odoo /clouve/odoo/installer/entrypoint.sh)"
for w in data addons; do for top in 755 000; do
  damage /$w/ref$top odoo:odoo $top; damage /$w/new$top odoo:odoo $top; find /$w/ref$top -mindepth 1 ! -user odoo -exec chown -h odoo:odoo {} +
  (set -e; give_to_odoo /$w/new$top why) > /dev/null 2> /tmp/err; judge "odoo: the $w volume's owners, its own folder at $top" $? /$w/new$top /$w/ref$top
done; done
IN
want=(); declare -A N=([moodle]=4 [gibbon]=4 [wordpress]=2 [owncloud]=4 [suitecrm]=5 [odoo]=4)
for a in "${RUN[@]}"; do
  if ! docker image inspect "${IMAGE[$a]}" > /dev/null 2>&1; then echo "FAIL $a: no image ${IMAGE[$a]} on this machine (./build.sh $a, or --image)" > "$WORK/$a.out"; continue; fi
  docker run --rm --network none -u 0 -v "$WORK:/w:ro" --entrypoint bash "${IMAGE[$a]}" -c ". /w/lib.sh; . /w/$a.sh" > "$WORK/$a.out" 2>&1 &
  want+=("$!")
done
[ "${#want[@]}" -eq 0 ] || wait "${want[@]}"
FAILED=0 PASSED=0
for a in "${RUN[@]}"; do
  sed 's/^\(PASS\|FAIL\)/  \1/' "$WORK/$a.out"; p="$(grep -c '^PASS' "$WORK/$a.out")"; f="$(grep -c '^FAIL' "$WORK/$a.out")"
  PASSED=$((PASSED + p)); FAILED=$((FAILED + f))
  if [ $((p + f)) -ne "${N[$a]}" ]; then echo "  FAIL $a: $((p + f)) checks ran, not ${N[$a]}"; FAILED=$((FAILED + 1)); fi
done
echo; echo "closed-folders: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
