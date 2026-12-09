#!/usr/bin/env bash
# early-grep.sh: sourced by tests (D501-415, D501-431). early_grep_check reports every line of the files it is given
# that pipes into a grep that can stop before its input ends: -q, --quiet, --silent, -m or --max-count, -l or -L.
# Under pipefail such a pipe failed at random on a busy machine: grep stopped at its first match, the writer's next
# write died of SIGPIPE, and a line that was there read as missing. grep reads its text from a process substitution,
# a here-string or a variable instead. Through a process substitution the writer's exit status isn't checked, only
# grep's; a line that needs the writer's status keeps it in a variable first (out="$(cmd)" && grep -q x <<< "$out").
# A line that only a shell without pipefail runs (a script for the sh in a container) ends with "# no pipefail" and
# why, and is left out. This file holds such pipes on purpose (its controls), so no check reads it.

# A word that runs the next word as a command (command, builtin, env, exec, nice, stdbuf, sudo or timeout, or a path to
# one), with its own options and arguments, as in "timeout 5", "sudo -u www-data" or "env LC_ALL=C". Its words are
# unquoted and none starts a comment.
EARLY_GREP_RUNNER='([^[:space:]|;&()<>]*/)?(command|builtin|env|exec|nice|stdbuf|sudo|timeout)'
EARLY_GREP_RUNNER+="([[:space:]]+[^#[:space:]|;&()<>'\"][^[:space:]|;&()<>'\"]*)*[[:space:]]+"
# A single | or |& (not ||), then grep: egrep, fgrep, a path to grep, or grep after such runners. Then its words (a
# quoted word may hold a |) and an option that stops early.
EARLY_GREP_RE='(^|[^|])[|]&?[[:space:]]*('"$EARLY_GREP_RUNNER"')*([^[:space:]|;&()<>]*/)?[ef]?grep'
EARLY_GREP_RE+="([[:space:]]+('[^']*'|\"[^\"]*\"|[^|;&'\"[:space:]]+))*"
EARLY_GREP_RE+='[[:space:]]+(-[[:alnum:]]*[qmlL][[:alnum:]]*|--quiet|--silent|--max-count([=[:space:]][^[:space:]]*)?'
EARLY_GREP_RE+='|--files-with(out)?-match(es)?)([[:space:]]|$|[;&)|])'

# early_grep_text: the offending lines of the text on stdin. Comment lines are dropped. A line that ends in \, | or |&
# is joined to the next, after a comment at its end is taken off, so a pipe split across lines counts too, with a
# comment after its | or a comment line in between. A "# no pipefail" after a trailing | goes with that comment, so the
# marker belongs at the end of the pipe's last line.
early_grep_text() {
  local joined
  joined="$(sed -e '/^[[:space:]]*#/d' -e ':a' -e 's/\(|&\{0,1\}\)[[:space:]]*#[^\n]*$/\1/' \
    -e '/\(|&\{0,1\}\|\\\)[[:space:]]*$/{N;s/\\\{0,1\}[[:space:]]*\n[[:space:]]*/ /;ta' -e '}')" || return 2
  grep -v -e '# no pipefail' <<< "$joined" | grep -E -e "$EARLY_GREP_RE"
  return 0
}

# early_grep_lines FILE: prints the offending lines of FILE. Status 0 when there are none, 1 when there are, 2 when
# FILE can't be read or holds no line.
early_grep_lines() {
  local hits
  [[ -f "$1" && -r "$1" && -s "$1" ]] || return 2
  hits="$(early_grep_text < "$1")" || return 2
  [[ -z "$hits" ]] && return 0
  printf '%s\n' "$hits"
  return 1
}

# early_grep_controls: 0 when the check flags each known-bad sample below and none of the good ones. Samples are
# separated by a line holding only "--", so a sample can span lines.
early_grep_controls() {
  local kind line sample
  for kind in bad good; do
    sample=""
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == "--" ]]; then
        early_grep_control "$kind" "$sample" || return 1
        sample=""
      else
        sample+="${sample:+$'\n'}$line"
      fi
    done < <(early_grep_samples "$kind")
    early_grep_control "$kind" "$sample" || return 1
  done
  return 0
}

# early_grep_control KIND SAMPLE: 0 when a bad SAMPLE is flagged or a good one isn't.
early_grep_control() {
  local hit
  [[ -n "${2//[[:space:]]/}" ]] || return 0
  hit="$(early_grep_text <<< "$2")"
  if [[ "$1" == bad && -z "$hit" ]]; then printf '       not flagged: %s\n' "$2"; return 1; fi
  if [[ "$1" == good && -n "$hit" ]]; then printf '       flagged: %s\n' "$2"; return 1; fi
  return 0
}

early_grep_samples() {
  if [[ "$1" == bad ]]; then
    cat <<'BAD'
printf '%s\n' "$out" | grep -q 'needle'
--
docker logs "$c" 2>&1 | grep -qF -- "$text"
--
cmd |grep -m1 needle
--
cmd | grep -E -s -q needle
--
cmd | egrep -q 'needle'
--
cmd | fgrep -q needle
--
cmd | /usr/bin/grep -q needle
--
cmd | command grep -q needle
--
cmd | grep 'a|b' -q
--
cmd | grep "a|b" --quiet
--
cmd | grep --silent needle
--
cmd | grep --max-count=1 needle
--
cmd | grep --max-count 1 needle
--
cmd | grep -l needle
--
cmd | grep -L needle
--
cmd | grep --files-with-matches needle
--
if ! printf '%s\n' "$out" |
  grep -qF -- "$marker"; then
--
tar -tzf "$f" \
  | grep -qx needle
--
check "label" '! grep -E "^curl " "$argv" | grep -qvE " http://x$"'
--
"$(jq -r '.a' <<< "$j" | grep -q 'needle' && echo yes || echo no)"
--
cmd |& grep -q needle
--
cmd |&
  grep -q needle
--
cmd | timeout 5 grep -q needle
--
cmd | timeout -s KILL 5s grep -m 1 needle
--
cmd | sudo -u www-data grep -q needle
--
cmd | nice -n 10 grep -q needle
--
cmd | stdbuf -oL grep -q needle
--
cmd | env LC_ALL=C grep -q needle
--
cmd |  # why
  grep -q needle
--
cmd |# why
  grep -q needle
--
cmd |
  # why
  grep -q needle
BAD
  else
    cat <<'GOOD'
cmd || grep -q needle "$file"
--
grep -q needle <<< "$out"
--
grep -q needle < <(cmd)
--
out="$(cmd)" && grep -qx needle <<< "$out"
--
cmd | grep -c needle
--
cmd | grep -v -e needle | sort
--
cmd | grep -oE 'a|b' | grep -E '[A-Z]'
--
# cmd | grep -q needle
--
cmd | grep -q needle  # no pipefail: the sh in the container
--
cmd || sudo grep -q needle "$file"
--
cmd | timeout 5 grep -c needle
--
cmd | nice sort  # then grep -q needle
--
cmd |  # why
  sort
--
cmd |
  grep -q needle  # no pipefail: the sh in the container
GOOD
  fi
}

# early_grep_check PASS FAIL FILE...: runs the controls, then calls PASS or FAIL (the test's own reporters, each given
# one line of text) for each FILE, and prints the offending lines under a FAIL. It returns 0 once it has reported, so a
# caller can add "|| FAIL ..." for the case where this file wasn't sourced.
early_grep_check() {
  local yes="$1" no="$2" f hits rc line
  shift 2
  if hits="$(early_grep_controls)"; then
    "$yes" "the check for pipes into a grep that stops early flags its bad samples and none of its good ones"
  else
    "$no" "the check for pipes into a grep that stops early flags its bad samples and none of its good ones"
    printf '%s\n' "$hits"
  fi
  for f in "$@"; do
    hits="$(early_grep_lines "$f")"
    rc=$?
    case "$rc" in
      0) "$yes" "no line of ${f##*/} pipes into a grep that stops early" ;;
      1) "$no" "no line of ${f##*/} pipes into a grep that stops early"
        while IFS= read -r line; do printf '       | %s\n' "$line"; done <<< "$hits" ;;
      *) "$no" "the check for pipes into a grep that stops early can read ${f##*/} ($f)" ;;
    esac
  done
  return 0
}
