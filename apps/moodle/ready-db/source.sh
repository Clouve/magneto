# shellcheck shell=sh
# source.sh: prints what Moodle's ready-made database has to be made from: the versions hash of the image's Moodle code, the
# "source" of moodle-ready.json. It runs in the Moodle image, with this file on sh's stdin: make.sh does that to write the
# record, and lib/ready-db-record.sh to check it before a UAT or prod push. The hash comes from the function that a new
# site's start compares the record with, so a plugin that was added or moved on without a new Moodle release counts too.
# shellcheck disable=SC2016  # for the bash
bash -c '. /clouve/moodle/installer/ready-db.sh && _ready_db_source "/clouve/$MOODLE_PATH"' < /dev/null
