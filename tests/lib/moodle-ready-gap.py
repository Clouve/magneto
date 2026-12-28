#!/usr/bin/env python3
"""The dump of a site from the ready-made database, with the row numbers of a site that never had a no-reply address.

Where the site's host can't be in an email address (localhost, an IP address), Moodle's installer stores no
noreplyaddress. The ready-made file has one, and ready-site.php takes it out with its rows in the two logs, so one number
is missing in each of the three tables. This closes those gaps, and changes nothing else, so that compare-installs.py can
compare the rest (tests/moodle-ready-db.test.sh, the cases ip and localhost).

Usage: moodle-ready-gap.py READY.sql OWN.sql moodle-ready.sql.gz > READY-CLOSED.sql
Status 1, with the reason, when a table has not exactly one gap, or when that row of the file isn't noreplyaddress's.
"""
import gzip
import re
import sys

CONFIG, LOG, EVENTS = "mdl_config", "mdl_config_log", "mdl_logstore_standard_log"
TABLES = (CONFIG, LOG, EVENTS)
ROW = re.compile(r"(INSERT INTO `(%s)` \(`id`, .*?\) VALUES \()(\d+)," % "|".join(TABLES))
# eventname, component, action and target, then what the event is about: a row of the settings' log.
ABOUT_LOG = re.compile(r"((?:'[^']*',){4}'config_log',)(\d+),")


def read(path):
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read().split("\n")


def ids(lines):
    found = {t: set() for t in TABLES}
    for m in filter(None, map(ROW.match, lines)):
        found[m[2]].add(int(m[3]))
    return found


ready, own = read(sys.argv[1]), read(sys.argv[2])
with gzip.open(sys.argv[3], "rt", encoding="utf-8", errors="surrogateescape", newline="") as f:
    made = f.read()
a, b, gap = ids(ready), ids(own), {}
for t in TABLES:
    missing, extra = sorted(b[t] - a[t]), sorted(a[t] - b[t])
    if len(missing) != 1 or extra != [max(b[t], default=0) + 1]:
        sys.exit("table %s: not one gap. Only Moodle's own way has the ids %s, only the ready one %s" % (t, missing[:5], extra[:5]))
    gap[t] = missing[0]
    rows = made[made.index("INSERT INTO `%s`" % t):]
    row = rows[rows.index("(%d," % gap[t]):rows.index("(%d," % (gap[t] + 1))]
    if "noreplyaddress" not in row:
        sys.exit("table %s: the row %d that's missing isn't noreplyaddress's" % (t, gap[t]))


def closed(table, number):
    return str(int(number) - (int(number) > gap[table]))


table = None
for i, line in enumerate(ready):
    m = re.match(r"CREATE TABLE `(\w+)`", line)
    if m:
        table = m[1]
    elif table in TABLES and line.startswith(") ENGINE"):
        ready[i] = re.sub(r"(AUTO_INCREMENT=)(\d+)", lambda n: n[1] + str(int(n[2]) - 1), line)
    m = ROW.match(line)
    if m:
        rest = line[m.end():]
        if m[2] == EVENTS:
            rest = ABOUT_LOG.sub(lambda e: e[1] + closed(LOG, e[2]) + ",", rest, count=1) if ABOUT_LOG.match(rest) else rest
        ready[i] = m[1] + closed(m[2], m[3]) + "," + rest
sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape", newline="")
sys.stdout.write("\n".join(ready))
