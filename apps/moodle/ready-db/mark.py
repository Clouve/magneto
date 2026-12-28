#!/usr/bin/env python3
"""Makes the ready-made database's SQL from two throwaway installs of Moodle (make.sh runs it; release 5.0.6).

Usage: mark.py --mark MARK --source HASH --tasks TASKS --site SITE_A.json DUMP_A --site SITE_B.json DUMP_B --out FILE
  MARK    what stands in the file where every site has its own value; ready-site.php puts the site's there.
  HASH    the versions hash of the image's Moodle, which the installs have to have stored.
  TASKS   random-fields.php's list of the task times that every site draws for itself.
  SITE    what the install was given: address, host, email, username, name, shortname, PHP's time zone, and from and
          until, the seconds since 1970 between which it ran.
  DUMP    mysqldump --compact --no-tablespaces --skip-triggers --complete-insert --skip-extended-insert --order-by-primary
          --hex-blob --tz-utc, right after install.php.
It prints "<tables> <rows>" and writes FILE only when everything below holds; else status 1, and a line for each problem
that names the table, row and column.
  - A value of a site's own (RULES) is found where it is expected, once, and is of the kind that it should be.
  - A date from the install becomes @clouve_now, which the file sets when it is loaded.
  - Both installs then give the same bytes. They differ in address, names, passwords, start and time zone, so a value of
    a site's own that RULES doesn't know, as a new Moodle may have, stops it here.
  - The file has only the lines it should: a few settings, table definitions and rows. No trace of either site is in it.
Every byte is one character here (latin-1), so nothing is changed that isn't meant to be.
"""
import argparse
import json
import re
import sys

NOW = "@clouve_now"
HALF_YEAR = 15552000
HEAD = [
    "SET NAMES utf8mb4;",
    # A client that vanishes in the middle of the load (its node crashed) must not hold its locks for MySQL's 8 hours.
    "SET SESSION wait_timeout = 60;",
    # Strict: a marker too long for its column ends the load.
    "SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO,STRICT_ALL_TABLES';",
    "SET SESSION foreign_key_checks = 0;",
    "SET SESSION unique_checks = 0;",
    "SET %s = UNIX_TIMESTAMP();" % NOW,
]
# What Moodle saves as a new site's time zone where PHP has UTC, as in the image.
ZONE = "Europe/London"
VALUE = re.compile(r"'(?:[^'\\]|\\.)*'|[^,']+")
ROW = re.compile(r"INSERT INTO `(mdl_[a-z0-9_]+)` \(((?:`\w+`(?:, )?)+)\) VALUES \((.*)\);")
ENGINE = re.compile(r"\) ENGINE=InnoDB(?: AUTO_INCREMENT=\d+)? DEFAULT CHARSET=utf8mb4 COLLATE=(\w+) ROW_FORMAT=COMPRESSED(?: COMMENT='.*')?;")
PEM = re.compile(r"-----BEGIN PRIVATE KEY-----\n[A-Za-z0-9+/=\n]{1500,}-----END PRIVATE KEY-----\n?")
ESCAPES = {"0": "\0", "n": "\n", "r": "\r", "Z": "\x1a"}


class Bad(Exception):
    pass


def text(sql):
    """The string that a quoted SQL value holds; None for NULL and for a number."""
    if not sql.startswith("'"):
        return None
    return re.sub(r"\\(.)", lambda m: ESCAPES.get(m[1], m[1]), sql[1:-1], flags=re.S)


def quoted(value):
    back = {v: "\\" + k for k, v in ESCAPES.items()}
    back.update({"\\": "\\\\", "'": "\\'", '"': '\\"'})
    return "'" + "".join(back.get(c, c) for c in value) + "'"


def number(sql):
    m = re.fullmatch(r"'?(\d+)'?", sql)
    return int(m[1]) if m else None


class Site:
    def __init__(self, info, mark, source, tasks):
        self.__dict__.update({k: v.encode().decode("latin-1") if isinstance(v, str) else v for k, v in info.items()})
        self.mark, self.source, self.tasks = mark, source, tasks
        self.done = {}
        # The settings whose default is the site's own: (plugin, name), and whether a value is of its kind. Moodle also
        # keeps each in its log of settings and in its log of events.
        in_time = lambda v: bool(re.fullmatch(r"badges\d{10}", v)) and self.during(int(v[6:]))
        self.settings = {
            (None, "badges_defaultissuercontact"): lambda v: v == self.email,
            (None, "badges_badgesalt"): in_time,
            (None, "calendar_exportsalt"): lambda v: bool(re.fullmatch(r"[0-9A-Za-z]{60}", v)),
            (None, "noreplyaddress"): lambda v: v == "noreply@" + self.host,
            ("auth_shibboleth", "auth_instructions"): lambda v: v.count(self.address) == 1,
            # Not a site's own: it follows PHP's time zone, which is always UTC in the image. Only one of the two installs
            # here has another, and the file has what the image's gives.
            (None, "timezone"): lambda v: v == (ZONE if self.zone == "UTC" else self.zone),
        }
        self.others = {
            (None, "supportemail"): lambda v: v == self.email,
            ("mod_lti", "privatekey"): PEM.fullmatch,
            ("mod_lti", "kid"): lambda v: re.fullmatch(r"[0-9a-f]{20}", v),
            ("enrol_lti", "lti_13_privatekey"): PEM.fullmatch,
            ("enrol_lti", "lti_13_kid"): lambda v: re.fullmatch(r"[0-9a-f]{20}", v),
        }
        password = lambda v: v.startswith("$6$rounds=10000$") and len(v) > 100
        self.cells = {
            ("mdl_course", "1", "fullname"): lambda v: v == self.name,
            ("mdl_course", "1", "shortname"): lambda v: v == self.shortname,
            ("mdl_user", "1", "password"): password,
            ("mdl_user", "2", "password"): password,
            ("mdl_user", "2", "username"): lambda v: v == self.username,
            ("mdl_user", "2", "email"): lambda v: v == self.email,
            ("mdl_mnet_host", "1", "wwwroot"): lambda v: v == self.address,
            ("mdl_mnet_host", "1", "ip_address"): lambda v: v == "UNKNOWN" or re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", v),
            ("mdl_adminpresets", "1", "site"): lambda v: v == self.address,
            ("mdl_adminpresets", "2", "site"): lambda v: v == self.address,
        }

    def during(self, seconds):
        return self.__dict__["from"] <= seconds <= self.until

    def expected(self):
        """Every value of a site's own that has to be found, once each."""
        out = ["mdl_config siteidentifier", "mdl_config rolesactive", "mdl_config allversionshash"]
        for plugin, name in list(self.settings) + list(self.others):
            out.append(("mdl_config_plugins %s/%s" % (plugin, name)) if plugin else "mdl_config " + name)
        for plugin, name in self.settings:
            out += ["mdl_config_log %s/%s" % (plugin, name), "mdl_logstore_standard_log %s/%s" % (plugin, name)]
        out += ["%s %s %s" % cell for cell in self.cells]
        out += ["mdl_task_scheduled %s %s" % (c, f) for c, fields in self.tasks.items() for f in fields]
        return out

    def take(self, what, value, good):
        """Notes that WHAT was found, with VALUE of the kind that GOOD tells. What the file has instead, as text."""
        if value is None or not good(value):
            raise Bad("%s isn't of the kind it should be" % what)
        if what in self.done:
            raise Bad("%s is there twice" % what)
        self.done[what] = True
        return ZONE if what.endswith(("None/timezone", "mdl_config timezone")) else self.mark

    def row(self, table, row):
        """The row as the file has it."""
        rid = row.get("id")
        value = text(row["value"]) if "value" in row else None
        name = text(row["name"]) if "name" in row else None
        if table in ("mdl_config", "mdl_config_plugins", "mdl_config_log"):
            key = (text(row["plugin"]) if "plugin" in row else None, name)
            if table == "mdl_config" and name == "siteidentifier":
                self.take("mdl_config siteidentifier", value,
                          lambda v: re.fullmatch(r"[0-9A-Za-z]{32}", v[:32]) and v[32:] == self.host)
                row["value"] = "''"
            elif table == "mdl_config" and name == "rolesactive":
                self.take("mdl_config rolesactive", value, lambda v: v == "1")
                row["value"] = "'0'"
            elif table == "mdl_config" and name == "allversionshash":
                self.take("mdl_config allversionshash", value, lambda v: v == self.source)
            elif key in self.settings or (key in self.others and table != "mdl_config_log"):
                if table == "mdl_config_log":
                    what = "mdl_config_log %s/%s" % key
                else:
                    what = "mdl_config_plugins %s/%s" % key if key[0] else "mdl_config " + name
                row["value"] = quoted(self.take(what, value, self.settings.get(key) or self.others.get(key)))
        elif table == "mdl_logstore_standard_log":
            row["other"] = self.event(row["other"])
        elif table == "mdl_task_scheduled":
            classname = text(row["classname"])
            for field in self.tasks.get(classname, ()):
                row[field] = quoted(self.take("mdl_task_scheduled %s %s" % (classname, field), text(row[field]),
                                              lambda v: re.fullmatch(r"\d{1,2}", v)))
            row["nextruntime"] = "0"
        elif table == "mdl_task_adhoc":
            self.take("mdl_task_adhoc %s identityhash" % rid, text(row["identityhash"]), lambda v: re.fullmatch(r"[0-9a-f]{40}", v))
            row["identityhash"] = quoted("%s-%s" % (self.mark, rid))  # the column is unique
        for cell in [c for c in self.cells if c[0] == table and c[1] == rid]:
            row[cell[2]] = quoted(self.take("%s %s %s" % cell, text(row[cell[2]]), self.cells[cell]))
        for column, sql in row.items():
            seconds = number(sql)
            if seconds is None:
                continue
            if self.during(seconds):
                row[column] = NOW
            elif self.during(seconds - HALF_YEAR):
                row[column] = "%s+%d" % (NOW, HALF_YEAR)
        return row

    def event(self, sql):
        """An event's data (PHP's serialize()), with the marker for the value of a setting of the site's own."""
        other = text(sql) or ""
        name = re.search(r's:4:"name";s:\d+:"([^"]*)";', other)
        plugin = re.search(r's:6:"plugin";(?:N|s:\d+:"([^"]*)");', other)
        key = (plugin[1], name[1]) if name and plugin else None
        if key not in self.settings:
            return sql
        what = "mdl_logstore_standard_log %s/%s" % key
        start = re.search(r's:5:"value";s:(\d+):"', other)
        if not start or other[start.end() + int(start[1]):][:2] != '";':
            raise Bad("%s has no value that can be read" % what)
        end = start.end() + int(start[1])
        new = self.take(what, other[start.end():end], self.settings[key])
        return quoted('%ss:5:"value";s:%d:"%s%s' % (other[:start.start()], len(new), new, other[end:]))

    def convert(self, path):
        """The file's tables: a list of (table, definition, columns, rows)."""
        tables, definition, collations = [], None, set()
        with open(path, encoding="latin-1", newline="\n") as dump:
            for n, line in enumerate(dump, 1):
                line = line.rstrip("\n")
                if definition is not None:
                    definition.append(line)
                    if line.startswith(")"):
                        m = ENGINE.fullmatch(line)
                        if not m:
                            raise Bad("line %d: a table's end has something it shouldn't: %s" % (n, line[:120]))
                        collations.add(m[1])
                        tables[-1][1].extend(definition)
                        definition = None
                    elif not re.match(r"  [`A-Z]", line):
                        raise Bad("line %d: this isn't part of a table's definition: %s" % (n, line[:120]))
                    continue
                m = re.fullmatch(r"CREATE TABLE `(mdl_[a-z0-9_]+)` \(", line)
                if m:
                    tables.append((m[1], [], [None], []))
                    definition = [line]
                    continue
                m = ROW.fullmatch(line)
                if m and tables and m[1] == tables[-1][0]:
                    columns = re.findall(r"`(\w+)`", m[2])
                    values = VALUE.findall(m[3])
                    if len(values) != len(columns) or ",".join(values) != m[3]:
                        raise Bad("line %d: a row of %s can't be read" % (n, m[1]))
                    row = self.row(m[1], dict(zip(columns, values)))
                    tables[-1][2][0] = m[2]
                    tables[-1][3].append(row)
                elif line and not re.fullmatch(r"/\*!\d+ SET [^;]*\*/;", line):
                    raise Bad("line %d is neither a table nor a row of the last one: %s" % (n, line[:120]))
        if definition is not None or not tables:
            raise Bad("the dump isn't whole")
        if len(collations) != 1:
            raise Bad("the tables have more than one collation: %s" % ", ".join(sorted(collations)))
        missing = [what for what in self.expected() if what not in self.done]
        if missing:
            raise Bad("not found: " + "; ".join(missing))
        return tables


def statements(table):
    """A table's definition, then all its rows in one INSERT: they arrive whole or not at all."""
    name, definition, columns, rows = table
    yield "\n".join(definition)
    if rows:
        yield "INSERT INTO `%s` (%s) VALUES %s;" % (name, columns[0], ",".join("(%s)" % ",".join(r.values()) for r in rows))


def differences(a, b):
    """The first places where the two installs still differ."""
    names = [t[0] for t in a], [t[0] for t in b]
    if names[0] != names[1]:
        yield "the installs have other tables: %s" % ", ".join(sorted(set(names[0]) ^ set(names[1])))
        return
    for x, y in zip(a, b):
        if x[1] != y[1]:
            yield "%s: its definition" % x[0]
        if len(x[3]) != len(y[3]):
            yield "%s: %d and %d rows" % (x[0], len(x[3]), len(y[3]))
        for n, (one, two) in enumerate(zip(x[3], y[3]), 1):
            label = " ".join(one[k] for k in ("id", "plugin", "name", "classname") if k in one)[:120]
            for column in one:
                if one[column] != two.get(column):
                    yield "%s, row %s (%s): %s" % (x[0], n, label, column)


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    for name in ("mark", "source", "tasks", "out"):
        p.add_argument("--" + name, required=True)
    p.add_argument("--site", nargs=2, action="append", required=True, metavar=("SITE", "DUMP"))
    args = p.parse_args()
    if len(args.site) != 2:
        p.error("it takes two --site")
    with open(args.tasks, encoding="latin-1") as f:
        tasks = {c: fields.split(",") for c, fields in (line.rstrip("\n").split("\t") for line in f)}
    sites, made = [], []
    for info, dump in args.site:
        with open(info, encoding="utf-8") as f:
            sites.append(Site(json.load(f), args.mark, args.source, tasks))
        try:
            made.append(sites[-1].convert(dump))
        except Bad as e:
            raise Bad("%s: %s" % (sites[-1].address, e)) from None
    found = list(differences(*made))
    if found:
        raise Bad("the two installs still differ, so a value of a site's own isn't known here (RULES: Site):\n  " + "\n  ".join(found[:40]))
    out = "\n".join(HEAD + [s for table in made[0] for s in statements(table)]) + "\n"
    for site in sites:
        for what in ("host", "email", "username", "name", "shortname"):
            if getattr(site, what) in out:
                raise Bad("the file would have the %s of %s" % (what, site.address))
    for trace in ("PRIVATE KEY", "$6$", "$2y$", "$argon"):
        if trace in out:
            raise Bad('the file would have "%s"' % trace)
    for site in sites:
        for seconds in re.findall(r"(?<!\d)1\d{9}(?!\d)", out):
            if site.during(int(seconds)):
                raise Bad("the file would have a date of the install, %s, inside a longer value" % seconds)
    with open(args.out, "w", encoding="latin-1", newline="\n") as f:
        f.write(out)
    print(len(made[0]), sum(len(t[3]) for t in made[0]), ENGINE.fullmatch(made[0][0][1][-1])[1])


if __name__ == "__main__":
    try:
        main()
    except Bad as e:
        print("mark.py: %s" % e, file=sys.stderr)
        sys.exit(1)
