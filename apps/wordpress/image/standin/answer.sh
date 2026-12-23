# shellcheck shell=sh disable=SC3045  # busybox sh's read has -t and -n
# One answer of the stand-in (standin.sh). busybox nc runs this with busybox sh for each connection, as nobody, with
# no capability and an empty environment, the connection on stdin and stdout. Usage: answer.sh BUSYBOX FOLDER, where
# FOLDER is the stand-in's folder (/run/clouve-standin): app, paths, page.html and busy.txt with their .len files.
# Only the shell's own commands read the request, with a time limit on each line and a limit on the lines and their
# length, and nothing from the request goes into the answer.
BB=$1
D=$2
CR="$(printf '\r')"
LF='
'
IFS= read -r -t 10 -n 4096 req || exit 0
req=${req%"$CR"}
method=${req%% *}
rest=${req#* }
path=${rest%% *}
path=${path%%\?*}

# The headers, up to the empty line; a body up to 64 KiB is read and dropped, so the answer isn't lost to a reset.
body=0
n=0
while [ "$n" -lt 100 ] && IFS= read -r -t 10 -n 8192 h; do
  h=${h%"$CR"}
  [ -z "$h" ] && break
  case $h in
    [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*)
      v=${h#*:}
      v=${v# }
      case $v in '' | *[!0-9]*) ;; *) [ "${#v}" -le 5 ] && [ "$v" -le 65536 ] && body=$v ;; esac
      ;;
  esac
  n=$((n + 1))
done
[ "$body" -gt 0 ] && "$BB" timeout 5 "$BB" head -c "$body" > /dev/null 2>&1

ok=""
if [ "$method" = GET ] || [ "$method" = HEAD ]; then
  while IFS= read -r p; do
    [ "$p" = "$path" ] && ok=1
  done < "$D/paths"
fi
IFS= read -r app < "$D/app"
if [ -n "$ok" ]; then
  status="200 OK" file=page.html type="text/html; charset=utf-8" more=""
else
  status="503 Service Unavailable" file=busy.txt type="text/plain; charset=utf-8" more="Retry-After: 30$CR$LF"
fi
IFS= read -r len < "$D/$file.len"
printf 'HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %s\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\nX-Clouve-Standin: %s\r\n%s\r\n' \
  "$status" "$type" "$len" "$app" "$more"
[ "$method" = HEAD ] || "$BB" cat "$D/$file"
