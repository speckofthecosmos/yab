#!/usr/bin/env python3
"""An agent's tab never lands in a space hidden from AI, nor reads a
site that is.

Fixture world of its own (YAB_PROBE), never the real browser. Spaces:
Personal (shared sign-ins), Hidden (own sign-ins, Hide from AI on).
Hidden is put on screen; an agent session opens a page with no space,
on a site signed in nowhere.

Checks: which row the agent tab sits in while Hidden is on screen,
which cookie store its page wrote to, and whether it follows a switch
into Hidden from Personal. Then with localhost on Settings › AI's
Hidden from AI: opening, fetching, a redirect and a link there, a watch
and a download that end there, its frame in another site's page, leaving
it, a link rule and a bookmark the person keeps, and the list after a
relaunch. And an agent's tabs opened in a space, Later, before it was
hidden: one with its own sign-ins, one with the shared ones.

  agent_tabs.py APP_BINARY OUT_DIR   ("build/yab Dev.app/Contents/MacOS/yab")
"""
import http.server
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

APP, OUT = sys.argv[1], Path(sys.argv[2])
OUT.mkdir(parents=True, exist_ok=True)
world = "hideai-" + uuid.uuid4().hex[:10]
domain = "dev.serafim.fast.test." + world
support = Path.home() / "Library/Application Support" / f"Yab ({world})"
checks = []
# Every request the hidden site was sent, by path.
hits = []


class Page(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.headers.get("Host", "").startswith("localhost"):
            hits.append(self.path)
        to = {"/go": "/landed", "/gofile": "/statement.bin", "/goframe": "/lateframe"}.get(self.path)
        if to:
            self.send_response(302)
            self.send_header("Location", HIDDEN + to)
            self.end_headers()
            return
        if self.path.endswith(".bin"):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", "attachment")
            self.end_headers()
            self.wfile.write(b"FILEWORDS" * 100)
            return
        body = f"<title>fixture {self.path}</title><p id=c>cookie=[{self.headers.get('Cookie') or ''}]</p>"
        if self.path == "/link":
            body += f'<a id=there href="{HIDDEN}/linked">there</a><a href="{HIDDEN}/statement.bin">statement</a><a href="/open.bin">open file</a>'
        if self.path == "/framed":
            body += f'<iframe src="{HIDDEN}/frame" width=400 height=200></iframe><iframe src="{OTHER}/otherframe" width=400 height=200></iframe><iframe src="{OTHER}/goframe" width=380 height=180 style="border:0"></iframe>'
        if self.path.endswith("frame"):
            body += f"<button>{'OTHERWORDS' if self.path == '/otherframe' else 'FRAMEWORDS'}</button>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        if self.path.startswith("/set"):
            name = "hidden" if "hidden" in self.path else "agent"
            self.send_header("Set-Cookie", f"{name}=1; Path=/; Max-Age=3600")
        self.end_headers()
        self.wfile.write(body.encode())


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=server.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{server.server_address[1]}"
HIDDEN = f"http://localhost:{server.server_address[1]}"
# A third site, hidden from nobody.
OTHER = f"http://[::1]:{server.server_address[1]}"


class Six(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


six = Six(("::1", server.server_address[1]), Page)
threading.Thread(target=six.serve_forever, daemon=True).start()


def ask(verb, **fields):
    with socket.socket(socket.AF_UNIX) as c:
        c.settimeout(40)
        c.connect(str(support / "bench.sock"))
        c.sendall((json.dumps(dict(do=verb, **fields)) + "\n").encode())
        data = b""
        while b"\n" not in data:
            chunk = c.recv(1 << 16)
            if not chunk:
                break
            data += chunk
    return json.loads(data.split(b"\n", 1)[0])


def check(name, ok, seen=None):
    checks.append(dict(name=name, ok=bool(ok), seen=seen))
    print(("PASS " if ok else "FAIL ") + name, json.dumps(seen, ensure_ascii=False)[:600], flush=True)


def launch():
    log = open(OUT / "app.log", "a")
    p = subprocess.Popen([APP], env=dict(os.environ, YAB_PROBE=world, YAB_HISTORY="own"), stdout=log, stderr=log)
    deadline = time.monotonic() + 90
    while True:
        try:
            if "error" not in ask("spaces"):
                return p
        except (OSError, ValueError):
            pass
        if p.poll() is not None or time.monotonic() > deadline:
            raise SystemExit("app did not answer")
        time.sleep(.4)


def stop(p):
    p.terminate()
    try:
        p.wait(15)
    except subprocess.TimeoutExpired:
        p.kill()


def row(name):
    """The urls in the row on screen and in each parked space's row."""
    s = ask("space")
    return s


for key in ("bench", "welcomed"):
    subprocess.run(["defaults", "write", domain, key, "-bool", "true"], check=True)

try:
    p = launch()
    ask("ui", welcome=False, sidebar=True)
    ask("space", on=True, new="Hidden", own=True)
    ask("space", to="Hidden", hidden=True)
    listed = ask("spaces")
    check("Hidden is hidden from AI", any(s["name"] == "Hidden" and s.get("hiddenFromAI") for s in listed["spaces"]), listed["spaces"])
    # Hidden's own store gets a cookie of its own (a script tab, no agent).
    seed = ask("open", url=BASE + "/set?hidden", space="Hidden")
    ask("wait", id=seed["id"], seconds=10)
    ask("close", id=seed["id"])
    # An agent opens with no space while Hidden is on screen.
    session = ask("agent-attach", name="fixture-agent").get("session")
    check("an agent session attached", session, session)
    opened = ask("open", url=BASE + "/set", session=session)
    check("open answered with a tab", opened.get("id"), {k: opened.get(k) for k in ("id", "error", "space_note")})
    tid = opened.get("id")
    if tid:
        ask("wait", id=tid, seconds=10)
    time.sleep(1)
    s = ask("space")
    check("with Hidden on screen, the agent tab is not in its row", not [u for u in s["urls"] if u.startswith(BASE)],
          dict(current=s["current"], urls=s["urls"], rows=s.get("rows")))
    check("it is kept in Personal's row", any(u.startswith(BASE + "/set") and "hidden" not in u for u in s.get("rows", {}).get("Personal", [])), s.get("rows"))
    listing = ask("agent-tabs", session=session)
    check("the agent still finds its tab", tid and tid in json.dumps(listing), str(listing)[:300])
    text = ask("text", id=tid, session=session).get("text", "")
    check("the agent can still read its tab", "fixture" in text or "cookie" in text, text[:120])
    fetched = ask("agent-read", url=BASE + "/echo", session=session)
    body = json.dumps(fetched)
    check("fetch with no space reads Personal's store, not Hidden's", "agent=1" in body and "hidden" not in body, body[:300])
    for space in ("Personal", "Hidden"):
        probe = ask("open", url=BASE + "/echo-" + space, space=space)
        ask("wait", id=probe["id"], seconds=10)
        seen = ask("text", id=probe["id"]).get("text", "").strip()
        ask("close", id=probe["id"])
        want = "agent=1" if space == "Personal" else "hidden=1"
        check(f"{space}'s store holds only its own cookie", want in seen and ("hidden" not in seen if space == "Personal" else "agent" not in seen), seen[:120])

    # 3. With Personal on screen an agent's tab follows you; into Hidden it must not.
    ask("space", to="Personal")
    time.sleep(.6)
    two = ask("open", url=BASE + "/two", session=session)
    ask("wait", id=two["id"], seconds=10)
    before = ask("space")
    check("a second agent tab opened in Personal's row", any(u.startswith(BASE + "/two") for u in before["urls"]), before["urls"])
    ask("space", to="Hidden")
    time.sleep(.6)
    after = ask("space")
    check("switching into Hidden leaves the agent tabs behind",
          not [u for u in after["urls"] if u.startswith(BASE)],
          dict(personal=before["urls"], hidden=after["urls"], rows=after.get("rows")))
    check("both wait in Personal's row", sum(u.startswith(BASE) for u in after.get("rows", {}).get("Personal", [])) == 2, after.get("rows"))
    ask("space", to="Personal")
    time.sleep(.6)
    back = ask("space")
    check("back in Personal, both are there", sum(u.startswith(BASE) for u in back["urls"]) == 2, back["urls"])

    # 4. A site hidden from AI, in every space (localhost; BASE is not).
    def refused(got):
        return "hides this site from AI" in str(got.get("error", ""))

    ask("space", hideSite="localhost")
    got = ask("open", url=HIDDEN + "/opened", session=session)
    check("opening the hidden site is refused", refused(got), got)
    got = ask("agent-read", url=HIDDEN + "/read", session=session)
    check("fetching it is refused", refused(got), got)
    got = ask("agent-go", id=two["id"], url=HIDDEN + "/gone", session=session)
    check("sending a tab there is refused", refused(got), got)
    got = ask("agent-read", url=BASE + "/go", session=session)
    check("a fetch redirected there is refused", refused(got), got)
    check("and none of them reached it", not hits, hits)
    landed = ask("open", url=BASE + "/go", session=session)
    time.sleep(2)
    for verb in ("text", "snapshot", "shot", "settle"):
        got = ask(verb, id=landed["id"], session=session)
        check(f"a tab redirected there: {verb} is refused", refused(got) and "/landed" not in json.dumps(got), got)
    check("and it is on no list", "/landed" not in json.dumps(ask("agent-tabs", session=session)))
    left = ask("agent-go", id=landed["id"], url=BASE + "/link", session=session)
    check("it may leave", "error" not in left, left.get("error"))
    ask("wait", id=landed["id"], seconds=10, session=session)
    text = ask("text", id=landed["id"], session=session)
    check("and is read again", "/link" in json.dumps(text), str(text)[:200])
    tree = ask("snapshot", id=landed["id"], session=session).get("tree", "")
    ref = (re.search(r'(e\d+) link "there"', tree) or [None, ""])[1]
    got = ask("act", id=landed["id"], action="click", ref=ref, session=session)
    time.sleep(2)
    after = ask("snapshot", id=landed["id"], session=session)
    check("a link followed there is refused too", refused(after) and "/linked" in hits, dict(ref=ref, act=str(got)[:200], after=after, hits=hits))

    # 5. What ends there without a tab that does.
    start = len(hits)
    got = ask("agent-watch-page", url=BASE + "/go", until="never", check="return null;", session=session)
    check("a watch redirected there is refused", refused(got) and "cookie" not in json.dumps(got) and "/landed" not in hits[start:], got)
    got = ask("agent-watch-page", url=BASE + "/open", until="never", check="return { value: text, holds: false };", session=session)
    check("a watch elsewhere is set", got.get("watch"), got)
    ask("agent-watch-page", stop="all", session=session)
    ask("agent-go", id=landed["id"], url=BASE + "/link", session=session)
    ask("wait", id=landed["id"], seconds=10, session=session)

    def download(**what):
        before = len(ask("agent-downloads", session=session).get("files", []))
        said = ask("agent-download", id=landed["id"], session=session, **what)
        deadline, files = time.monotonic() + 10, []
        while time.monotonic() < deadline and not any(f["done"] for f in files):
            time.sleep(.3)
            files = ask("agent-downloads", after=before, session=session).get("files", [])
        return said, files

    def saved(name):
        return [str(f) for f in (support / "Downloads").rglob("*") if name in f.name]

    said, files = download(url=BASE + "/open.bin")
    check("a download from another site is saved", files and not files[0]["failed"] and saved("open"), dict(said=said, files=files))
    said, files = download(url=BASE + "/gofile")
    check("a download redirected there is let go", files and refused(dict(error=files[0]["failed"])) and not saved("statement"), dict(said=said, files=files))
    tree = ask("snapshot", id=landed["id"], session=session).get("tree", "")
    ref = (re.search(r'(e\d+) link "statement"', tree) or [None, ""])[1]
    said, files = download(ref=ref)
    check("a download of a link there is let go", files and refused(dict(error=files[0]["failed"])) and not saved("statement"), dict(ref=ref, said=said, files=files))

    # 6. Its frame in another site's page: the page is read, the frame isn't.
    framed = ask("open", url=BASE + "/framed", session=session)
    ask("wait", id=framed["id"], seconds=10, session=session)
    time.sleep(1.5)
    ask("snapshot", id=framed["id"], session=session)
    tree = ask("snapshot", id=framed["id"], session=session).get("tree", "")
    check("a snapshot reads another site's frame", "OTHERWORDS" in tree, tree)
    check("and leaves the hidden site's out", "FRAMEWORDS" not in tree and "localhost" not in tree, tree)
    check("the one a redirect took there too", "/lateframe" in hits and tree.count("hides from AI") == 2, tree)
    # On the page: the hidden site's, another's, the one sent there.
    tried = [ask(verb, id=framed["id"], ref=ref, session=session, **more) for ref in ("f1e1", "f3e1") for verb, more in
             (("act", dict(action="click")), ("snapshot", {}), ("agent-download", {}))]
    check("no ref reaches into it", all("error" in got for got in tried) and "FRAMEWORDS" not in json.dumps(tried), tried)
    for format in ("webarchive", "html", "txt"):
        got = ask("agent-pdf", id=framed["id"], format=format, session=session)
        data = Path(got["path"]).read_bytes() if got.get("path") else b""
        check(f"the page saved as {format} is without it", data and b"FRAMEWORDS" not in data, {k: got.get(k) for k in ("path", "error")})
    ask("close", id=framed["id"], session=session)

    # 7. A page asked for with no session, as a signing-in CLI asks.
    before = len(hits)
    got = ask("agent-browse", url=HIDDEN + "/browsed")
    time.sleep(1)
    check("a page asked for with no session is refused", refused(got) and hits[before:] == [], dict(got=got.get("error"), hits=hits[before:]))
    # And with no space left open to AI, no page for a CLI that isn't signing in.
    ask("space", to="Personal")
    time.sleep(.6)
    ask("space", hidden=True)
    before = ask("spaces")
    got = ask("agent-browse", url=BASE + "/browsed")
    check("with every space hidden, a page asked for is refused", "hides that space from AI" in str(got.get("error")) and got.get("hidden"),
          dict(got=got.get("error"), spaces=[(s["name"], s["hiddenFromAI"]) for s in before["spaces"]]))
    ask("space", hidden=False)

    # 8. What the person keeps: a link rule into Hidden, a folder with a
    # bookmark of the site. Made while both could be told, then hidden.
    def native(action, **arguments):
        return ask("agent-native-apply", action=action, target=dict(kind="application", id="app"), arguments=arguments,
                   requestId=uuid.uuid4().hex, session=session)

    away = next(s["id"] for s in ask("spaces")["spaces"] if s["name"] == "Hidden")
    ask("space", to="Hidden")
    time.sleep(.6)
    ask("space", hidden=False, showSite="localhost")
    made = native("links.set_route", site="ruled.example", space=away)
    folder = ask("agent-bookmark-folder-create", title="Fixture folder", session=session)
    marked = ask("agent-bookmark-add", url=HIDDEN + "/marked", title="FRAMEWORDS", folder=folder.get("id"), session=session)
    check("a rule and a bookmark are made", made.get("status") == "verified" and marked.get("id"), dict(made=made, marked=marked))
    ask("space", hidden=True, hideSite="localhost")
    ask("space", to="Personal")
    time.sleep(.6)
    gone, none = native("links.remove_route", site="ruled.example"), native("links.remove_route", site="other.example")
    check("the rule answers as none does", gone.get("error") and gone["error"].replace("ruled", "other") == none.get("error"), dict(gone=gone, none=none))
    tried = [native("links.set_route", site="ruled.example", space="recent"), native("links.set_route", site="new.example", space=away),
             native("links.set_default_space", space=away)]
    check("nor is one set over it, or into the space", all(got.get("status") == "failed" for got in tried), tried)
    got = ask("agent-bookmark-delete", id=folder.get("id"), recursive=True, session=session)
    check("the folder isn't deleted with the bookmark in it", got.get("error") and "FRAMEWORDS" not in json.dumps(got), got)
    ask("space", showSite="localhost")
    kept = ask("agent-bookmarks", session=session)
    ask("space", hideSite="localhost")
    check("and it is still there", "FRAMEWORDS" in json.dumps(kept), str(kept)[:300])

    # 9. An agent's tab signed in as a space that is hidden only then.
    def unseen(got):
        return "hides that space from AI" in str(got.get("error", "")) or "hides this tab's space from AI" in str(got.get("error", ""))

    ask("space", new="Later", own=True)
    ask("space", to="Later")
    time.sleep(.6)
    own = ask("open", url=BASE + "/set?hidden", space="Later", session=session)
    ask("wait", id=own["id"], seconds=10, session=session)
    ask("agent-go", id=own["id"], url=BASE + "/inside", session=session)
    ask("wait", id=own["id"], seconds=10, session=session)
    text = ask("text", id=own["id"], session=session).get("text", "")
    check("before, the agent reads its tab signed in as Later", "hidden=1" in text, dict(text=text[:120], error=own.get("error")))
    ask("space", hidden=True)
    for verb, more in (("text", {}), ("snapshot", {}), ("shot", {}), ("agent-go", dict(url=BASE + "/further")),
                       ("agent-fetch", dict(url=BASE + "/echo")), ("agent-pdf", dict(format="txt"))):
        got = ask(verb, id=own["id"], session=session, **more)
        check(f"Later hidden, {verb} in that tab is refused", unseen(got) and "cookie=" not in json.dumps(got), {k: str(v)[:200] for k, v in got.items()})
    got = ask("agent-read", url=BASE + "/echo", space="Later", session=session)
    check("and a fetch with its sign-ins", unseen(got) and "cookie=" not in json.dumps(got), got)
    check("it is on no list", own["id"] not in json.dumps(ask("agent-tabs", session=session)))
    text = ask("text", id=two["id"], session=session)
    check("a tab with the shared sign-ins goes on", "/two" in json.dumps(text), str(text)[:200])
    ask("space", hidden=False)
    text = ask("text", id=own["id"], session=session).get("text", "")
    check("shown again, the tab is read again", "hidden=1" in text, text[:120])
    ask("space", hidden=True)
    closed = ask("close", id=own["id"], session=session)
    check("hidden, it may be closed", "error" not in closed, closed)
    ask("space", to="Personal")
    time.sleep(.6)

    closed = ask("close", id=landed["id"], session=session)
    check("it may be closed", "error" not in closed, closed)
    stop(p)
    p = launch()
    session = ask("agent-attach", name="fixture-agent").get("session")
    got = ask("open", url=HIDDEN + "/again", session=session)
    check("still hidden after a relaunch", refused(got), got)
    ask("space", showSite="localhost")
    got = ask("open", url=HIDDEN + "/shown", session=session)
    check("shown again, it opens", got.get("id"), got.get("error"))
    stop(p)
finally:
    (OUT / "report.json").write_text(json.dumps(dict(world=world, checks=checks), indent=1))
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    print("world", world)
