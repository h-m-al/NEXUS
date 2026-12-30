"""Local operator-led rehearsal for the TWO native clients. Never mutates app data.
Run next to backend/ only in a fresh, seeded demo-nexus emulator project.
"""
from pathlib import Path
from http.client import HTTPConnection
from urllib.parse import urlencode
import getpass
import json
import re
import sys
import time

BASE = Path(__file__).resolve().parent
ROOM = "voice-rl-doubles"
CLIPS = ("rl-backboard", "val-retake")
DB = "/v1/projects/demo-nexus/databases/(default)/documents/"
STAGE = "checking local demo fixtures"


def require(value):
    if not value:
        raise RuntimeError("Check failed")


def local(port, path, token=None, payload=None, missing=False, denied=False):
    connection = HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        connection.request("POST" if payload else "GET", path,
                           body=json.dumps(payload) if payload else None, headers=headers)
        response = connection.getresponse()
        if denied:
            require(response.status == 403)
            response.read()
            return None
        if missing and response.status == 404:
            return None
        require(response.status == 200)
        return json.loads(response.read())
    finally:
        connection.close()


def actors(roles=("player","teammate")):
    file = BASE / "backend/.runtime/demo-accounts.json"
    require(file.is_file() and file.resolve() == file)
    data = json.loads(file.read_bytes())
    users = []
    for role in roles:
        require(role in ("player","teammate","coach"))
        fixture = data[role]
        require(re.fullmatch("nexus-" + role + r"-[0-9a-f-]{36}@example\.test", fixture["email"]))
        require(re.fullmatch(r"[0-9a-f-]{36}", fixture["password"]))
        result = local(9099, "/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo-local",
                       payload=dict(email=fixture["email"], password=fixture["password"], returnSecureToken=True))
        require(re.fullmatch(r"[A-Za-z0-9_-]+", result["localId"]))
        users.append((result["localId"], result["idToken"]))
    require(len({u[0] for u in users}) == len(roles) and len(users) >= 2)
    return users


def bookmarks(user):
    uid, token = user
    rows = local(8080, DB + "privateHighlightReactions/" + uid + "/clips?pageSize=100", token)
    require(not rows.get("nextPageToken"))
    return {row["name"].split("/")[-1] for row in rows.get("documents", [])
            if row["fields"].get("saved", {}).get("booleanValue") is True}


def roster(user, expected):
    row = local(8080, DB + "squadRosters/rl-doubles", user[1], missing=True)
    fields = row["fields"] if row is not None else {}
    members = [v["stringValue"] for v in fields.get("members", {}).get("arrayValue", {}).get("values", [])]
    require(not fields.get("waiting", {}).get("arrayValue", {}).get("values"))
    require(sorted(members) == sorted(u[0] for u in expected))


def realtime(user, path):
    return local(9000, "/" + path + ".json?" + urlencode({"ns": "demo-nexus-default-rtdb", "auth": user[1]}))


def present(user, expected):
    members = realtime(user, "squadLounges/" + ROOM + "/presence") or {}
    require(members == {u[0]: True for u in expected})


def paired(a, b):
    # Read only packets addressed to the authenticated receiving user.
    packets = [realtime(dst, "loungeVoice/" + ROOM + "/" + src[0] + "/" + dst[0])
               for src, dst in [(a, b), (b, a)]]
    require(all(packets))
    require({p.get("state") for p in packets} == {"offer", "answer"})
    for item, other in zip(packets, reversed(packets)):
        require(item.get("target") and item["target"] == other.get("session"))
        require(abs(time.time() - item["stamp"] / 1000) < 45)


def observe(text):
    global STAGE
    STAGE = text
    print("\n" + text)
    require(getpass.getpass("After observing this in the app, type OK (hidden). Anything else stops. ").strip() == "OK")


def main():
    global STAGE
    a, b = actors()
    require(not bookmarks(a) and not bookmarks(b))
    roster(a, [])
    print("Two distinct emulator logins, empty bookmarks and an empty roster verified.")
    if sys.argv[1:] == ["--check-fixtures"]:
        print("Fixture check only. Native steps pending.")
        return
    require(not sys.argv[1:] and sys.stdin.isatty())
    print("Use the two temporary Debug simulators just launched on this Mac. Read only the local player and teammate sign-ins privately.")
    print("Keep software keyboards visible while entering each login. Do not paste credentials here.")
    observe("A / player. With the keyboard up, scroll to the Log in submit button below Password. Tap it and verify Reels and your Profile.")
    observe("A. Save The second touch once. Tap Refresh highlights then Saved. Verify exactly one copy.")
    require(bookmarks(a) == {CLIPS[0]} and bookmarks(b) == set())
    observe("A. Find Rocket League teammates → Bahrain doubles → Join squad. Verify You have a seat.")
    roster(a, [a])
    observe("A. Back to squads → reopen Bahrain doubles. Verify the seat and no Join squad. Choose Leave squad → Stay in squad.")
    roster(a, [a])
    observe("A. Open squad lounge → Join lounge. Leave this client running.")
    present(a, [a])
    observe("B / teammate. With the keyboard up, tap Log in below Password. Check your Profile and an empty Reels → Saved.")
    require(not bookmarks(b))
    observe("B. Save Five seconds of patience. Refresh highlights → Saved. Verify only that clip.")
    require(bookmarks(b) == {CLIPS[1]} and bookmarks(a) == {CLIPS[0]})
    observe("B. Play → Squad finder → Bahrain doubles → Join squad → Open squad lounge → Join lounge. Confirm each can see the other.")
    for user in (a, b):
        roster(user, [a, b])
        present(user, [a, b])
    observe("Open Voice with the other player on each client. On A tap Join voice muted and allow the mic only if authorized. On B tap Listen only. Check that both connect, neither transmits and B receives no microphone prompt.")
    paired(a, b)
    observe("A. In voice choose Leave → Stay in lounge. Then Leave → Leave lounge. Confirm B remains.")
    present(b, [b])
    roster(a, [a, b])
    observe("A. Reopen the squad, verify You have a seat and no Join squad. Check Saved again on both clients.")
    roster(a, [a, b])
    require(bookmarks(a) == {CLIPS[0]} and bookmarks(b) == {CLIPS[1]})
    print("Verified independent saves, membership, presence, exchanged signals and retained seats.")
    print("Keyboard, screens, listen-only and mute were operator observations. Use an authorized audio setup for a real audibility check.")
    print("Network interruption and retry are separate service tests. No failure was injected into either app.")


if __name__ == "__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt):
        sys.exit("Stopped or check failed during " + STAGE + ". Inspect only locally. No credentials or responses logged.")
