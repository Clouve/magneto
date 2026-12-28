#!/usr/bin/env python3
"""Compares two first installs of one app: every table definition, every row and every stored file.

tests/<app>-ready-db.test.sh installs the app twice with the same details, once from the image's ready-made database and
once with the app's own installer, and runs this on what each install left. The two may differ only where the app's
list says so, and there each value has to be of the kind the list names.

Usage: compare-installs.py --allow LIST.json [--since TIME] [--until TIME] DUMP_A DUMP_B [--files A.tar B.tar]
  LIST.json      the app's allowed differences (below)
  --since, --until  when the first install began and the second one ended, UTC, YYYY-MM-DDTHH:MM:SS: a value of the kind
                 "time" has to lie between them. Without them any time passes.
  DUMP_A DUMP_B  each site's database, one INSERT for each row, from
                 mysqldump --no-tablespaces --skip-comments --complete-insert --skip-extended-insert --order-by-primary
                   --hex-blob --tz-utc
  --files        each site's volumes, as tar files. Names, types, modes, owners, link targets and contents are compared,
                 and times aren't.
Status 0 when nothing differs but what the list allows, 1 when something else does, 2 when an argument, the list or a
dump can't be read. It prints one line for each problem, then one line with the counts.

LIST.json:
  {"keys":  {"<table>": ["<column>", ...]},
   "rows":  [{"table": "...", "where": {"<column>": "<value>"}, "column": "..." or ["...", ...], "kind": "...",
              "must_differ": true, "why": "..."}],
   "files": [{"path": "<regex>", "mask": "<regex with one group>", "kind": "...", "must_differ": true, "why": "..."}]}
  keys           pairs a table's rows by these columns instead of by its primary key.
  where          narrows an entry to the rows that have these values. Without it the entry is about every row.
  kind           what both values have to be, equal or not: a name from KINDS, or "pattern" with "pattern": "<regex>",
                 which has to match the whole value. "int" takes "min" and "max".
  must_differ    the two values may not be the same: for what every site makes for itself (a key, a salt, a hash).
  why            one sentence for people. Required.
  path           matches a file's whole path in the tar, without a leading ./
  mask           what may differ inside a file: the group is one value of the entry's kind, everything around it has to be
                 equal, and it has to be found in both files. Without a mask the kind has to be "any", and then the
                 file isn't compared at all, nor missed when only one site has it.
An entry that finds no row or no file is a problem too, so a list can't keep an entry nobody needs.
"""
import argparse
import base64
import datetime
import hashlib
import json
import re
import sys
import tarfile


class Bad(Exception):
    """An argument, a list or a dump that can't be read (status 2)."""


# --- the kinds of value -------------------------------------------------------------------------------------------

def _time(value, entry, window):
    """A date and time as MySQL prints it, or as seconds since 1970, inside the installs' own time."""
    if re.fullmatch(r"\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\dZ?", value):
        try:
            at = datetime.datetime.fromisoformat(value.rstrip("Z").replace("T", " "))
        except ValueError:
            return False
    elif re.fullmatch(r"\d{4}-\d\d-\d\d-\d\d-\d\d-\d\d", value):  # the start's TIMESTAMP
        try:
            at = datetime.datetime.strptime(value, "%Y-%m-%d-%H-%M-%S")
        except ValueError:
            return False
    elif re.fullmatch(r"\d{9,11}", value):
        at = datetime.datetime.fromtimestamp(int(value), datetime.timezone.utc).replace(tzinfo=None)
    else:
        return False
    since, until = window
    return (since is None or at >= since) and (until is None or at <= until)


def _pem_private_key(value, entry, window):
    m = re.fullmatch(r"-----BEGIN ((?:RSA |EC )?PRIVATE KEY)-----\s+([A-Za-z0-9+/=\s]+)-----END \1-----\s*", value)
    if not m:
        return False
    try:
        der = base64.b64decode(re.sub(r"\s", "", m[2]), validate=True)
    except ValueError:
        return False
    # an ASN.1 sequence whose length is the rest of the key
    if len(der) < 64 or der[0] != 0x30:
        return False
    if der[1] < 0x80:
        return len(der) == 2 + der[1]
    n = der[1] & 0x7F
    return len(der) == 2 + n + int.from_bytes(der[2:2 + n], "big")


def _int(value, entry, window):
    return bool(re.fullmatch(r"-?\d+", value)) and entry.get("min", int(value)) <= int(value) <= entry.get("max", int(value))


KINDS = {
    "any": lambda value, entry, window: True,
    "time": _time,
    "int": _int,
    "sha256": lambda value, entry, window: bool(re.fullmatch(r"[0-9a-f]{64}", value)),
    "sha1": lambda value, entry, window: bool(re.fullmatch(r"[0-9a-f]{40}", value)),
    "password-hash": lambda value, entry, window: bool(re.fullmatch(
        r"\$2y\$\d\d\$[./A-Za-z0-9]{53}|\$[56]\$(rounds=\d+\$)?[./A-Za-z0-9]{1,16}\$[./A-Za-z0-9]{43,86}", value)),
    "pem-private-key": _pem_private_key,
    "pattern": lambda value, entry, window: bool(re.fullmatch(entry["pattern"], value, re.S)),
}


# --- a dump -------------------------------------------------------------------------------------------------------

VALUE = r"NULL|_binary '(?:[^'\\]|\\.|'')*'|'(?:[^'\\]|\\.|'')*'|0x[0-9A-Fa-f]+|-?[0-9][0-9.eE+-]*"
INSERT = re.compile(r"INSERT INTO `([^`]+)` \((`[^`]+`(?:, `[^`]+`)*)\) VALUES \(((?:%s)(?:,(?:%s))*)\);" % (VALUE, VALUE), re.S)
ESCAPES = {"0": "\0", "n": "\n", "r": "\r", "t": "\t", "b": "\b", "Z": "\x1a"}


def unquote(text):
    """A value of the dump as text: None for NULL, a string without its quotes, anything else as it is."""
    if text == "NULL":
        return None
    if text.startswith("_binary "):
        text = text[8:]
    if text.startswith("'"):
        return re.sub(r"\\(.)|''", lambda m: "'" if m[1] is None else ESCAPES.get(m[1], m[1]), text[1:-1], flags=re.S)
    return text


def read_dump(path):
    """(definitions by table, rows by table, every other statement) of a dump."""
    tables, rows, other, making = {}, {}, [], None
    try:
        with open(path, encoding="utf-8", errors="surrogateescape", newline="\n") as f:
            lines = f.read().split("\n")
    except OSError as e:
        raise Bad("%s can't be read: %s" % (path, e.strerror))
    for number, line in enumerate(lines, 1):
        if making is not None:
            tables[making].append(line)
            if line.startswith(")"):
                making = None
        elif line.startswith("INSERT "):
            m = INSERT.fullmatch(line)
            if not m:
                raise Bad("%s, line %d: not one row with its column names: %.80s" % (path, number, line))
            names = re.findall(r"`([^`]+)`", m[2])
            values = [unquote(v) for v in re.findall(VALUE, m[3], re.S)]
            if len(names) != len(values):
                raise Bad("%s, line %d: %d columns and %d values" % (path, number, len(names), len(values)))
            rows.setdefault(m[1], []).append(dict(zip(names, values)))
        elif line.startswith("CREATE TABLE "):
            m = re.match(r"CREATE TABLE `([^`]+)` \($", line)
            if not m:
                raise Bad("%s, line %d: not a table definition: %.80s" % (path, number, line))
            making = m[1]
            tables[making] = [line]
        elif line.strip():
            other.append(line)
    if making is not None:
        raise Bad("%s ends inside the definition of %s" % (path, making))
    if not tables:
        raise Bad("%s holds no table" % path)
    return tables, rows, other


def primary_key(definition):
    for line in definition:
        m = re.match(r"\s+PRIMARY KEY \((.*?)\)(?: |,|$)", line)
        if m:
            return re.findall(r"`([^`]+)`", m[1])
    return None


# --- the comparison -----------------------------------------------------------------------------------------------

def show(value):
    text = "NULL" if value is None else repr(value)
    return text if len(text) <= 90 else text[:87] + "..."


class Comparison:
    def __init__(self, allow, window):
        self.window, self.problems, self.allowed, self.cells = window, [], 0, 0
        self.keys = allow.get("keys", {})
        self.row_entries = [dict(e, used=False) for e in allow.get("rows", [])]
        self.file_entries = [dict(e, used=False) for e in allow.get("files", [])]
        for e in self.row_entries + self.file_entries:
            if e.get("kind") not in KINDS or not e.get("why") or (e["kind"] == "pattern" and "pattern" not in e):
                raise Bad("the list: an entry needs a kind from KINDS (and a pattern for that kind) and a why: %s" % e)
        for e in self.row_entries:
            e["column"] = [e["column"]] if isinstance(e["column"], str) else e["column"]
        for e in self.file_entries:
            if ("mask" in e) == (e["kind"] == "any"):
                raise Bad('the list: a file has a mask, or the kind "any": %s' % e)
            if "mask" in e and re.compile(e["mask"], re.M).groups != 1:
                raise Bad("the list: a mask has one group: %s" % e)

    def problem(self, text):
        self.problems.append(text)

    def pair(self, where, entry, a, b):
        """One allowed place: both values are of the entry's kind, and differ where they must."""
        entry["used"] = True
        for name, value in (("A", a), ("B", b)):
            if value is None or not KINDS[entry["kind"]](value, entry, self.window):
                self.problem("%s: %s isn't of the kind %s: %s" % (where, name, entry["kind"], show(value)))
        if entry.get("must_differ") and a == b:
            self.problem("%s: both sites have the same value, and each has to make its own" % where)
        self.allowed += a != b

    def databases(self, a, b):
        for table in sorted(set(a[0]) | set(b[0])):
            if table not in a[0] or table not in b[0]:
                self.problem("table %s: only in %s" % (table, "A" if table in a[0] else "B"))
                continue
            x, y = a[0][table], b[0][table]
            if x != y:
                self.problem("table %s: the definitions differ: %s" % (table, " | ".join(
                    "%s: %s" % (n, line.strip()) for n, s, t in (("A", x, y), ("B", y, x)) for line in s if line not in t)[:400]
                    or "the same lines in another order"))
            self.rows(table, primary_key(x), a[1].get(table, []), b[1].get(table, []))
        for table in sorted((set(a[1]) | set(b[1])) - set(a[0]) - set(b[0])):
            self.problem("table %s: rows with no definition" % table)
        if a[2] != b[2]:
            self.problem("the other statements of the dumps differ (views, triggers, settings)")

    def rows(self, table, key, a, b):
        key = self.keys.get(table) or key
        if key is None:
            raise Bad('table %s has no primary key: name its columns in the list\'s "keys"' % table)
        sides = []
        for name, side in (("A", a), ("B", b)):
            found = {}
            for row in side:
                k = tuple(row.get(c) for c in key)
                if k in found:
                    raise Bad("table %s: two rows of %s have the key %s" % (table, name, k))
                found[k] = row
            sides.append(found)
        for k in sorted(set(sides[0]) | set(sides[1]), key=lambda k: [(v is None, v or "") for v in k]):
            label = "table %s, %s" % (table, ", ".join("%s %s" % (c, show(v)) for c, v in zip(key, k)))
            if k not in sides[0] or k not in sides[1]:
                self.problem("%s: only in %s" % (label, "A" if k in sides[0] else "B"))
                continue
            x, y = sides[0][k], sides[1][k]
            if list(x) != list(y):
                self.problem("%s: other columns" % label)
                continue
            for column in x:
                self.cells += 1
                entry = next((e for e in self.row_entries if e["table"] == table and column in e["column"] and all(
                    x.get(c) == v and y.get(c) == v for c, v in e.get("where", {}).items())), None)
                if entry:
                    self.pair("%s, %s" % (label, column), entry, x[column], y[column])
                elif x[column] != y[column]:
                    self.problem("%s, %s: %s and %s" % (label, column, show(x[column]), show(y[column])))

    def files(self, a, b):
        for path in sorted(set(a) | set(b)):
            entry = next((e for e in self.file_entries if re.fullmatch(e["path"], path)), None)
            if entry:
                entry["used"] = True
            if entry and entry["kind"] == "any":
                self.allowed += a.get(path) != b.get(path)
                continue
            if path not in a or path not in b:
                self.problem("file %s: only in %s" % (path, "A" if path in a else "B"))
                continue
            (x, x_sum, x_text), (y, y_sum, y_text) = a[path], b[path]
            if x != y:
                self.problem("file %s: %s and %s" % (path, x, y))
                continue
            if entry:
                self.masked(path, entry, x_text, y_text)
            elif x_sum != y_sum:
                self.problem("file %s: the contents differ" % path)

    def masked(self, path, entry, a, b):
        texts, values = [], []
        for name, data in (("A", a), ("B", b)):
            text = (data or b"").decode("utf-8", "surrogateescape")
            found = [m.span(1) for m in re.finditer(entry["mask"], text, re.M)]
            if not found:
                self.problem("file %s: %s doesn't have what the list's mask looks for" % (path, name))
                return
            values.append([text[s:e] for s, e in found])
            for s, e in reversed(found):
                text = text[:s] + "\0" + text[e:]
            texts.append(text)
        if texts[0] != texts[1]:
            self.problem("file %s: the contents differ outside the list's mask" % path)
            return
        for x, y in zip(*values):
            self.pair("file %s" % path, entry, x, y)

    def unused(self, with_files):
        for e in self.row_entries + (self.file_entries if with_files else []):
            if not e["used"]:
                self.problem("the list: nothing is at %s, so the entry has to go" % (
                    e["path"] if "path" in e else "%s, %s, %s" % (e["table"], e.get("where", "every row"), "/".join(e["column"]))))


def read_tar(path, masks):
    """Each entry of a tar: ((type, mode, owner, group, size of nothing), checksum, content where a mask reads it)."""
    out = {}
    try:
        with tarfile.open(path) as tar:
            for m in tar:
                name = m.name[2:] if m.name.startswith("./") else m.name
                if name in ("", "."):
                    name = "."
                kind = {tarfile.REGTYPE: "file", tarfile.AREGTYPE: "file", tarfile.DIRTYPE: "folder", tarfile.SYMTYPE: "link",
                        tarfile.LNKTYPE: "hard link", tarfile.FIFOTYPE: "pipe"}.get(m.type, "type %r" % m.type)
                what = "%s, mode %o, owner %d:%d%s" % (kind, m.mode, m.uid, m.gid, ", to " + m.linkname if m.linkname else "")
                data = tar.extractfile(m).read() if m.isreg() else None
                keep = data if data is not None and any(re.fullmatch(p, name) for p in masks) else None
                out[name] = (what, hashlib.sha256(data).hexdigest() if data is not None else None, keep)
    except (OSError, tarfile.TarError) as e:
        raise Bad("%s can't be read: %s" % (path, e))
    if not out:
        raise Bad("%s holds no file" % path)
    return out


def utc(text):
    try:
        return datetime.datetime.strptime(text, "%Y-%m-%dT%H:%M:%S")
    except ValueError:
        raise argparse.ArgumentTypeError("%s isn't YYYY-MM-DDTHH:MM:SS" % text)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--allow", required=True)
    p.add_argument("--since", type=utc)
    p.add_argument("--until", type=utc)
    p.add_argument("dumps", nargs=2, metavar="DUMP")
    p.add_argument("--files", nargs=2, metavar="TAR")
    args = p.parse_args()
    try:
        try:
            with open(args.allow, encoding="utf-8") as f:
                allow = json.load(f)
        except (OSError, ValueError) as e:
            raise Bad("%s can't be read: %s" % (args.allow, e))
        c = Comparison(allow, (args.since, args.until))
        dumps = [read_dump(d) for d in args.dumps]
        c.databases(*dumps)
        trees = [{}, {}]
        if args.files:
            trees = [read_tar(t, [e["path"] for e in c.file_entries if "mask" in e]) for t in args.files]
            c.files(*trees)
        c.unused(bool(args.files))
    except Bad as e:
        print("compare-installs: %s" % e, file=sys.stderr)
        return 2
    for line in c.problems:
        print(line)
    print("compared %d tables, %d rows, %d values and %d files: %d differences, all allowed%s" % (
        len(dumps[0][0]), sum(len(r) for r in dumps[0][1].values()), c.cells, len(trees[0]), c.allowed,
        "" if not c.problems else ", and %d problems" % len(c.problems)))
    return 1 if c.problems else 0


if __name__ == "__main__":
    sys.exit(main())
