#!/bin/bash
# apache_ready CONTAINER [SECONDS]: 0 once Apache serves in CONTAINER; 2 as soon as the container isn't running (or
# isn't there); 1 when SECONDS (default 0: one look) run out first. It looks about once a second, each look one
# docker exec bounded by timeout. It sets APACHE_PID to the serving Apache's PID in the container (1 up to 5.0.2,
# tini's apache2 child from 5.0.3), or to nothing when it returns 1 or 2: a check of Apache's own environment reads
# /proc/$APACHE_PID/environ, never PID 1's (tini keeps the container's whole environment). Call it as a command of
# its own or in an if, not in $( ), so APACHE_PID reaches the caller.
#
# The rule (release 5.0.3, F-KIT-7), the one the skills' guard uses (magneto-skills plugins/suitecrm/.../remote/guard.sh,
# sc_pid1): Apache serves when PID 1 is apache2 (the images up to 5.0.2), or when PID 1 is tini and a process of
# root's whose parent is PID 1 is apache2 (from 5.0.3, tini runs the start-up, and the start-up becomes Apache).
# - Only root's count, because every orphan's parent is PID 1 under tini, and www-data could leave one named apache2.
# - Only under tini: up to 5.0.2 PID 1 is the start-up itself until it becomes Apache, and an apache2 it runs for a
#   moment (a config test) has PID 1 for its parent without serving.
# A process's name is /proc/<pid>/stat's between the first "(" and the last ")", and its parent the second field
# after that; its uid is the real uid from /proc/<pid>/status. The look reads only /proc, with the container's sh.
#
# A test checks what Apache answers on its own (curl), after this.
#
# APACHE_READY_LOOK is the look itself, a script for the container's sh: it prints the serving Apache's PID and
# exits 0, or exits 1. A loop that has to run inside the container uses it (docker exec -e T_LOOK="$APACHE_READY_LOOK"
# ... sh -c "$T_LOOK"), so the rule stays in this one place.
# shellcheck disable=SC2016  # the script is for the sh in the container
APACHE_READY_LOOK='
read -r p < /proc/1/comm || exit 1
[ "$p" = apache2 ] && { echo 1; exit 0; }
[ "$p" = tini ] || exit 1
for s in /proc/[0-9]*/stat; do
  read -r line 2>/dev/null < "$s" || continue
  c=${line#*(}; c=${c%)*}
  [ "$c" = apache2 ] || continue
  r=${line##*) }; pp=${r#* }; pp=${pp%% *}
  [ "$pp" = 1 ] || continue
  while read -r k u _; do
    if [ "$k" = Uid: ]; then [ "$u" = 0 ] && { s=${s%/stat}; echo "${s#/proc/}"; exit 0; }; break; fi
  done 2>/dev/null < "${s%/stat}/status"
done
exit 1'
# shellcheck disable=SC2034  # APACHE_PID is the caller's
apache_ready() {
  local end=$((SECONDS + ${2:-0})) pid
  APACHE_PID=
  while :; do
    pid="$(timeout 20 docker exec -u 0 "$1" sh -c "$APACHE_READY_LOOK" 2>/dev/null)"
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
      APACHE_PID=$pid
      return 0
    fi
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || return 2
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
}
