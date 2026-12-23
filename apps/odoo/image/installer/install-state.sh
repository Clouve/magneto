# shellcheck shell=bash
# ============================================================================
# install-state.sh: Odoo's side of the install gate (install-gate.sh, which entrypoint.sh sources first)
# ============================================================================
# Before 5.0.3 the start installed Odoo when /var/lib/odoo/.odoo_initialized was missing, and install.sh skipped the
# install when the database was there. Both are odoo's to change, so code running as odoo could drop the database,
# remove the marker and plant a module that the admin step then loaded with the admin's password (D503-210). And a
# first start stopped during `odoo -i base` left a database that wasn't installed: the next start took it for
# installed, and Odoo answered 500 for good (D503-213).
# Now install-gate.sh decides, from root's record in $ODOO_DATA_DIR/.clouve-state. This file gives it Odoo's own test
# (gate_app_installed: the database's base module is installed) and the database check (gate_db_empty: no database
# of the site's name), and the redo (odoo_drop_leftover: the database a cut-off first install made, and its filestore
# folder). A database that isn't installed is never taken for an empty one: with S/installed, or with a volume that
# isn't new, the start stops and waits (gate_stop), so nothing odoo left behind runs with the admin's password.
# These functions print nothing that was in a file or the database but the base module's state.
# ============================================================================

# _odoo_psql DATABASE: runs the SQL on stdin in DATABASE as the database user, rows unaligned with no header. The
# password goes in psql's environment only, never on its command line. psql's own errors go to stderr.
_odoo_psql() {
  PGPASSWORD="$DB_PASSWORD" psql -X -q -A -t -v ON_ERROR_STOP=1 -v db="$DB_NAME" \
    -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$1"
}

# odoo_db_state: prints absent (no such database), installed (Odoo's base module is installed, or 'to upgrade'),
# partial (a database without an installed base) or unknown (it can't be read; status 1). 'to upgrade' is a finished
# site whose upgrade of base was cut part way (the Apps menu's Upgrade, `odoo module upgrade base` or `-u all`, with
# the pod killed); Odoo serves it as it is (ANSWER-28 M1). A cut first install leaves base 'to install' or
# 'uninstalled', never 'to upgrade', so those stay partial.
odoo_db_state() {
  local exists has_table base
  # shellcheck disable=SC2016  # psql's variable, not the shell's
  exists="$(_odoo_psql postgres <<< "SELECT COUNT(*) FROM pg_database WHERE datname = :'db';" 2>/dev/null)" ||
    { echo unknown; return 1; }
  case "$exists" in
    0) echo absent; return 0 ;;
    1) ;;
    *) echo unknown; return 1 ;;
  esac
  has_table="$(_odoo_psql "$DB_NAME" <<< "SELECT to_regclass('public.ir_module_module') IS NOT NULL;" 2>/dev/null)" ||
    { echo unknown; return 1; }
  if [[ "$has_table" != t ]]; then
    echo partial
    return 0
  fi
  base="$(_odoo_psql "$DB_NAME" <<< "SELECT state FROM ir_module_module WHERE name = 'base';" 2>/dev/null)" ||
    { echo unknown; return 1; }
  if [[ "$base" == installed || "$base" == "to upgrade" ]]; then echo installed; else echo partial; fi
}

# odoo_drop_leftover: drops the database a first install left (WITH (FORCE) ends any connection the killed install
# left open) and removes its filestore folder from inside $ODOO_DATA_DIR/filestore, never following a link. When it
# can't, one line says what is left (gate_redo_failed, WORDS 36), and status 1.
odoo_drop_leftover() {
  # shellcheck disable=SC2016  # psql's variable, not the shell's
  if ! _odoo_psql postgres <<< 'DROP DATABASE IF EXISTS :"db" WITH (FORCE);' >/dev/null; then
    gate_redo_failed "the database '$DB_NAME' that the cut install made couldn't be dropped"
    return 1
  fi
  if [[ -d "$ODOO_DATA_DIR/filestore" && ! -L "$ODOO_DATA_DIR/filestore" ]] &&
      ! _gate_in "$ODOO_DATA_DIR/filestore" rm -rf -- "$DB_NAME"; then
    gate_redo_failed "its files in $ODOO_DATA_DIR/filestore/$DB_NAME couldn't be removed"
    return 1
  fi
}

# gate_app_installed: install-gate.sh's test, from odoo_db_state (kept in ODOO_DB_STATE for gate_db_empty).
gate_app_installed() {
  ODOO_DB_STATE="$(odoo_db_state)" || return 2
  [[ "$ODOO_DB_STATE" == installed ]]
}

# gate_db_empty: status 0 when there is no database of the site's name, 1 when there is one, 2 when it can't be read.
gate_db_empty() {
  [[ -n "${ODOO_DB_STATE:-}" ]] || ODOO_DB_STATE="$(odoo_db_state)" || return 2
  [[ "$ODOO_DB_STATE" == absent ]]
}

# odoo_close_default_admin: D503-274 and D503-891. Two kinds of site from before 5.0.3 have an admin whose password is
# admin, on the internet: a first install cut in its admin step left Odoo's own admin, login admin with the password
# admin, and the next start of that image skipped the admin step and served the site so; and a first install with
# ODOO_ADMIN_PASSWORD empty gave the admin the password admin under the login ODOO_ADMIN_EMAIL (5.0.2's default).
# gate_decide runs this (GATE_BEFORE_RECORD) right before it records a site it didn't install, and records the site
# only when it returns 0 (D503-920). It runs nothing of the site's: psql reads and writes as the database user, and
# python3 checks and makes the hash with the image's passlib, in Odoo's own schemes. When user 2, whatever its login,
# still signs in with the password admin, the admin gets the deployment's password in one transaction. While the login
# is still admin, it also becomes ODOO_ADMIN_EMAIL unless another user has it, and the admin's partner gets that
# address as its email in both cases, as install.sh's admin step gives it (D503-924). A login that is anything else
# stays, and so does its partner's email. Odoo makes each session's token from the user's login and password, so a
# session signed in with the password admin ends too. The hash goes to python3 on stdin and the password from the
# builtin printf, never on a command line or into the log. Status 0 when user 2 doesn't sign in so, or no longer does;
# 3 when it does and ODOO_ADMIN_PASSWORD is empty: the STOPPED line (on stdout, through signal_line) and the note are
# written, nothing else, and the entrypoint waits as at the gate's other stops (D503-893); 1, with one line, when it
# can't tell or can't change it: the start ends there, with no record, and the next start checks again.
odoo_close_default_admin() {
  local hash r=0 new email q login was
  if ! hash="$(_odoo_psql "$DB_NAME" <<< "SELECT password FROM res_users WHERE id = 2 AND active;")"; then
    echo "[clouve-start] ERROR: this start can't read whether Odoo's admin still has the password admin, so it ends here. Nothing was changed, and the next start checks again." >&2
    return 1
  fi
  [[ -n "$hash" ]] || return 0
  # Its answer: 0 when admin signs in, 10 when it doesn't. No failure of python3 or passlib gives 10 (an exception
  # exits 1 or 2, a python3 that isn't there 127), so every other status means this start can't check (D503-937).
  printf '%s' "$hash" | python3 -c '
import sys
try:
    from passlib.context import CryptContext
    ok = CryptContext(["pbkdf2_sha512", "plaintext"], deprecated=["plaintext"]).verify("admin", sys.stdin.read())
except Exception:
    sys.exit(2)
sys.exit(0 if ok else 10)' 2>/dev/null || r=$?
  case "$r" in
    0) ;;
    10) return 0 ;;
    *)
      echo "[clouve-start] ERROR: this start can't check whether Odoo's admin still has the password admin, so it ends here. Nothing was changed, and the next start checks again." >&2
      return 1 ;;
  esac
  if [[ -z "${ODOO_ADMIN_PASSWORD:-}" ]]; then
    _gate_stop_log "the admin's password is still admin, which anyone can guess, and ODOO_ADMIN_PASSWORD is empty, so the start ends here. Nothing was changed. Clouve support sets the deployment's admin password, and the next start gives it to the admin." \
      "$(_gate_stop_since)" "" "${ODOO_VERSION:-}" "$(gate_time last-good)" password
    return 3
  fi
  if ! was="$(_odoo_psql "$DB_NAME" <<< "SELECT login FROM res_users WHERE id = 2;")" || [[ -z "$was" ]]; then
    echo "[clouve-start] ERROR: this start can't read the login of Odoo's admin, whose password is still admin, so it ends here. Nothing was changed, and the next start checks again." >&2
    return 1
  fi
  email="${ODOO_ADMIN_EMAIL:-admin@example.com}"
  new="$(printf '%s' "$ODOO_ADMIN_PASSWORD" | python3 -c '
import sys
from passlib.hash import pbkdf2_sha512
print(pbkdf2_sha512.using(rounds=600000).hash(sys.stdin.read()))' 2>/dev/null)" || new=
  if [[ ! "$new" =~ ^\$pbkdf2-sha512\$600000\$[A-Za-z0-9./]+\$[A-Za-z0-9./]+$ ]] || [[ "$email" == *[[:cntrl:]]* ]]; then
    echo "[clouve-start] ERROR: Odoo's admin still has the password admin, and this start couldn't make the deployment's password for it, so it ends here. Nothing was changed, and the next start tries again." >&2
    return 1
  fi
  q="${email//\'/\'\'}"
  local move=""
  [[ "$was" != admin ]] || move="UPDATE res_users SET login = '$q' WHERE id = 2 AND login = 'admin' AND NOT EXISTS (SELECT 1 FROM res_users WHERE login = '$q' AND id <> 2);
UPDATE res_partner SET email = '$q' WHERE id = (SELECT partner_id FROM res_users WHERE id = 2);"
  if ! _odoo_psql "$DB_NAME" > /dev/null <<SQL
BEGIN;
UPDATE res_users SET password = '$new' WHERE id = 2;
$move
COMMIT;
SQL
  then
    echo "[clouve-start] ERROR: Odoo's admin still has the password admin, and this start couldn't change it, so it ends here. Nothing was changed, and the next start tries again." >&2
    return 1
  fi
  if [[ "$was" != admin ]]; then
    echo "[clouve-start] Odoo's admin still signed in with the password admin: the first install, before 5.0.3, ran with ODOO_ADMIN_PASSWORD empty. The admin now signs in with the same login and the deployment's password."
    return 0
  fi
  # The change is made: a read of the login that fails now only leaves the line without it.
  if ! login="$(_odoo_psql "$DB_NAME" <<< "SELECT login FROM res_users WHERE id = 2;")"; then
    echo "[clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin: the first install, before 5.0.3, was cut before it set the deployment's. The admin now signs in with the deployment's password."
  elif [[ "$login" == "$email" ]]; then
    echo "[clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin: the first install, before 5.0.3, was cut before it set the deployment's. The admin now signs in with the address in ODOO_ADMIN_EMAIL and the deployment's password."
  else
    echo "[clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin: the first install, before 5.0.3, was cut before it set the deployment's. The admin now signs in with the login admin and the deployment's password (another user has the address in ODOO_ADMIN_EMAIL)."
  fi
}
