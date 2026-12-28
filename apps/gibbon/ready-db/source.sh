# shellcheck shell=sh
# source.sh: prints what Gibbon's ready-made database has to be made from: the SHA-256 of the image's gibbon.sql, the
# "source" of gibbon-ready.json. It runs in the Gibbon image, with this file on sh's stdin: make.sh does that to write the
# record, and lib/ready-db-record.sh to check it before a UAT or prod push.
sum="$(sha256sum < "/clouve/$GIBBON_PATH/gibbon.sql")" && [ -n "$sum" ] && echo "${sum%% *}"
