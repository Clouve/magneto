#!/usr/bin/env bash
# called-functions.test.sh: every function that a test calls by its name exists (release 5.0.6, D506-115). bash answers a
# call to a function that is gone with "command not found" and goes on, so a test whose case was renamed without its
# call checked nothing there and still passed. The tests that put a case's name together from their arguments
# ("case_$1") ask for it themselves.
#
# It looks at the names with an underscore in them, in the place of a command: a program has none of these, and a name
# without one could be a program that isn't on this machine. A function may come from the test itself, tests/lib, lib,
# the repo's own scripts or an app's image/installer. Quoted text, comments, here documents and lists aren't calls, but
# a $(...) inside double quotes is. No Docker, a second.
#
# Usage: bash tests/called-functions.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
command -v python3 > /dev/null || { echo "  FAIL this test needs python3"; exit 1; }
exec python3 -I - "$ROOT" << 'PY'
import glob, os, re, sys

ROOT = sys.argv[1]
# Taken from elsewhere, by a line that this test can't follow.
ELSEWHERE = {
    "admin-password.test.sh": {"wp_remote_command"},  # sourced from magneto-skills
    "odoo-restart-count.test.sh": {"started_count", "more_starts", "hup_and_wait"},  # cut out of odoo-non-root.test.sh
}
MADE = re.compile(r"(?m)(?:^|[;{(&|])[ \t]*(?:function[ \t]+)?([A-Za-z_]\w*)[ \t]*\(\)")
CALLED = re.compile(r"(?m)(?:^|[;(!{&|]|(?<!\w)(?:then|do|else|elif|if|while|until)(?=[ \t]))[ \t]*(?:\w+=[^\s()]*[ \t]+)*"
                    r"(_?[a-z]\w*_\w+)(?=[ \t;)&|]|$)")
HERE = re.compile(r"<<(-?)[ \t]*([\"']?)([A-Za-z_][\w.]*)\2")  # not the shift in $((1 << 2))


def code(s):
    """s without its quoted text, comments, here documents, lists and the patterns of a case."""
    out, i, docs, inside = [], 0, [], [""]
    while i < len(s):
        c, two, top = s[i], s[i:i + 2], inside[-1]
        if c == "\\":
            out.append(" " if two == "\\\n" else "_"); i += 2
        elif two == "$(" and s[i + 2:i + 3] != "(":
            inside.append("("); out.append(" ("); i += 2
        elif c == '"':
            if top == '"': inside.pop()
            else: inside.append('"'); out.append("_")
            i += 1
        elif top == '"':
            i += 1
        elif c == "'":
            text = r"'(?:[^'\\]|\\.)*'" if s[i - 1:i] == "$" else r"'[^']*'"
            out.append("_"); i = re.compile(text, re.S).match(s, i).end()
        elif c == "#" and s[i - 1:i] in ("", " ", "\t", "\n", ";", "("):
            i = (s + "\n").find("\n", i)
        elif s.startswith("<<<", i):
            i += 3
        elif two == "<<" and HERE.match(s, i):
            m = HERE.match(s, i); docs.append((m[1], m[3])); i = m.end()
        elif c == "\n":
            out.append(c); i += 1
            for dash, word in docs:
                i = re.compile(r"(?m)^%s%s$|\Z" % ("\t*" if dash else "", re.escape(word))).search(s, i).end()
            docs = []
        elif c == "(":
            inside.append("=(" if s[i - 1:i] == "=" else "("); out.append(c); i += 1
        elif c == ")":
            if top: inside.pop(); out.append(c)
            else:
                while out and out[-1] not in "\n;" and "".join(out[-4:]) != " in ": out.pop()
                out.append(";")
            i += 1
        else:
            if top != "=(": out.append(c)
            i += 1
    return "".join(out)


def gone(name, text, shared):
    text = code(text)
    return sorted(set(CALLED.findall(text)) - set(MADE.findall(text)) - shared - ELSEWHERE.get(name, set()))


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


bad = 0
def check(label, want, got):
    global bad
    if want == got: print("  PASS", label)
    else: bad = 1; print("  FAIL %s: %s" % (label, " ".join(got) or "nothing found"))


sample = """is_there() { a_a; }
is_there; if b_b x; then c_c; fi; n=$((1 << 2))
so_so() { case "$1" in d_d) e_e ;; *) is_there && ! f_f ;; esac; }; so_so x
x="a g_g $(h_h "$(i_i)") j_j"; X=1 k_k 'l_l' $'\\'m_m' # n_n
y=(o_o p_p); cat << 'END' | q_q; [ "$x" = r_r ] || s_s
t_t
END
"""
check("a sample's calls to functions that are gone are found, and nothing else", ["%s_%s" % (c, c) for c in "abcefhikqs"],
      gone("sample", sample, set()))
made = [p for g in ("*.sh", "lib/*.sh", "tests/lib/*.sh", "apps/*/image/installer/*.sh", "apps/*/image/installer/*/*.sh")
        for p in glob.glob(os.path.join(ROOT, g))]
shared = {n for p in made for n in MADE.findall(code(read(p)))}
tests = sorted(glob.glob(os.path.join(ROOT, "tests", "*.test.sh")))
calls = 0
for p in tests:
    text, name = read(p), os.path.basename(p)
    calls += len(set(CALLED.findall(code(text))))
    lost = gone(name, text, shared)
    if lost: check("%s calls only functions that exist" % name, [], lost)
check("%d tests and their %d calls were read" % (len(tests), calls), [], [] if len(tests) > 90 and calls > 1200 else ["too few"])
print("Every function that a test calls exists." if not bad else "FAILURES.")
sys.exit(bad)
PY
