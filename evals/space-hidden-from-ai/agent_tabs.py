#!/usr/bin/env python3
"""An agent's tab never lands in a space hidden from AI.

Fixture world of its own (YAB_PROBE), never the real browser. Spaces:
Personal (shared sign-ins), Hidden (own sign-ins, Hide from AI on).
Hidden is put on screen; an agent session opens a page with no space,
on a site signed in nowhere (the 2026-11-27 Home Assistant case).

Checks: which row the agent tab sits in while Hidden is on screen,
which cookie store its page wrote to, and whether it follows a switch
into Hidden from Personal.

  agent_tabs.py APP_BINARY OUT_DIR   (build/yab.app/Contents/MacOS/yab)
"""
import http.server
import json
import os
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


class Page(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body = f"<title>fixture {self.path}</title><p id=c>cookie=[{self.headers.get('Cookie') or ''}]</p>"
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
    stop(p)
finally:
    (OUT / "report.json").write_text(json.dumps(dict(world=world, checks=checks), indent=1))
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    print("world", world)
