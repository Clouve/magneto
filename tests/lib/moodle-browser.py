#!/usr/bin/env python3
"""A signed-in visit to a Moodle whose address is https, from inside its container (tests/moodle-ready-db.test.sh).

The container serves plain http on port 80, as behind the cluster's ingress, and Moodle's cookie is only for https, so no
curl would send it back there. This sends each request with docker exec and curl, with the site's Host header, keeps the
cookies itself and follows a redirect to the site's own address by asking the container again.

Usage: moodle-browser.py CONTAINER ADDRESS USERNAME PATH... < the password
It signs in through Moodle's own form and prints "in" or "refused". Signed in, it asks for each PATH and prints its status,
its length in characters, a tab and its text without tags and with single spaces.
"""
import html
import re
import subprocess
import sys
import urllib.parse


class Browser:
    def __init__(self, container, address):
        self.container, self.address, self.cookies = container, address, {}

    def get(self, path, form=None):
        url = urllib.parse.urljoin(self.address + "/", path)
        for _ in range(8):
            if not (url + "/").startswith(self.address + "/"):
                return 0, "sent away to " + url
            head = ["Host: " + urllib.parse.urlsplit(self.address).netloc, "X-Forwarded-Proto: https"]
            if self.cookies:
                head.append("Cookie: " + "; ".join("%s=%s" % c for c in self.cookies.items()))
            # The headers, with the session's cookie, and the form, with the password, go on curl's stdin.
            config = "".join('header = "%s"\n' % h.replace("\\", "\\\\").replace('"', '\\"') for h in head)
            if form is not None:
                config += 'data = "%s"\n' % urllib.parse.urlencode(form)
            r = subprocess.run(["docker", "exec", "-i", self.container, "curl", "-s", "-i", "-m", "120", "-K", "-",
                                "http://localhost" + url[len(self.address):]], input=config.encode(), capture_output=True)
            top, _, body = r.stdout.partition(b"\r\n\r\n")
            lines = top.decode("latin-1").split("\r\n")
            status = int((lines[0].split() + ["0", "0"])[1])
            where = None
            for line in lines[1:]:
                name, _, value = line.partition(":")
                if name.lower() == "set-cookie":
                    key, _, rest = value.strip().partition("=")
                    self.cookies[key] = rest.split(";")[0]
                elif name.lower() == "location":
                    where = value.strip()
            if status not in (301, 302, 303) or not where:
                return status, body.decode("utf-8", "replace")
            url, form = urllib.parse.urljoin(url, where), None
        return 0, "redirected without end"

    def sign_in(self, username, password):
        page = self.get("/login/index.php")[1]
        token = re.search(r'name="logintoken" value="([^"]+)"', page)
        if not token:
            return "no sign-in form"
        page = self.get("/login/index.php", {"logintoken": token[1], "username": username, "password": password})[1]
        if "login/logout.php" in page:
            return "in"
        return "refused" if 'name="logintoken"' in page else "something else"


def words(page):
    page = re.sub(r"(?s)<(script|style)\b.*?</\1>", " ", page)
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]*>", " ", page))).strip()


if __name__ == "__main__":
    container, address, username = sys.argv[1:4]
    visit = Browser(container, address)
    got = visit.sign_in(username, sys.stdin.read())
    print(got)
    if got == "in":
        for path in sys.argv[4:]:
            status, page = visit.get(path)
            text = words(page)
            print("%d %d\t%s" % (status, len(text), text))
