"""Run the actual Swift Firebase clients against a running demo-nexus Emulator Suite."""
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/"


class BlockRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def post(path, data, headers=None):
    request = urllib.request.Request(AUTH + path, data=json.dumps(data).encode(), method="POST",
                                     headers={"Content-Type": "application/json", **(headers or {})})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), BlockRedirect())
    try:
        with opener.open(request, timeout=10) as response:
            return json.load(response)
    except (OSError, urllib.error.URLError) as exc:
        raise SystemExit("Local emulator setup failed. Start Auth, Firestore and Database for demo-nexus first.") from exc


def main():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--review-queue", action="store_true", help="run the individual moderation and verification probe")
    parser.add_argument("--booking", action="store_true", help="run the two-account Swift booking journey")
    parser.add_argument("--messages", action="store_true", help="run the private two-account message and receipt probe")
    parser.add_argument("--coach-approval", action="store_true", help="run application through automatic coach fulfillment and Studio sign-in")
    args = parser.parse_args()
    source = "IndividualReviewQueueSmoke.swift" if args.review_queue else "FirebaseWorkspaceSmoke.swift"
    if args.booking:
        source = "FirebaseBookingSmoke.swift"
    if args.coach_approval:
        source = "FirebaseCoachApprovalSmoke.swift"
    scratch = ROOT / ".build"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        exe = Path(directory) / ("firebase-smoke.exe" if sys.platform == "win32" else "firebase-smoke")
        core = ROOT / "NEXUS/Features/Discovery/Core"
        # All five probes compile FirebaseBookingService. Its participant
        # labels use GamerCard and therefore the card, messaging and preference models.
        sources = [
            str(ROOT / "NEXUS/Platform/Core/NexusPreferences.swift"),
            str(core / "FirebaseDirectMessages.swift"),
            str(core / "FirebaseGamerCards.swift"),
            str(core / "FirebasePrivatePreferences.swift"),
        ]
        if args.coach_approval:
            sources.append(str(core / "FirebaseWorkspaceNavigation.swift"))
        if args.booking:
            sources.append(str(core / "FirebasePracticePlanService.swift"))
        if args.messages:
            source = "FirebaseDirectMessageSmoke.swift"
        subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", str(ROOT / "NEXUS/Platform/Core/SharingSafety.swift"), str(core / "FirebaseIdentityService.swift"),
                        str(core / "FirebaseCaseService.swift"), str(core / "FirebaseLoungeService.swift"), str(core / "FirebaseSquadMembership.swift"), str(core / "FirebaseSquadDirectory.swift"),
                        str(core / "FirebaseBookingService.swift"), *sources, str(ROOT / "tools" / source), "-o", str(exe)], check=True, timeout=180)
        if args.coach_approval:
            subprocess.run(["node", str(ROOT / "backend/tools/run-coach-approval-probe.mjs"), str(exe)], check=True, timeout=90)
            return
        if args.booking:
            subprocess.run(["node", str(ROOT / "backend/tools/run-booking-probe.mjs"), str(exe)], check=True, timeout=130)
            return
        if args.messages:
            subprocess.run([str(exe)], check=True, timeout=90)
            return
        suffix = uuid4().hex
        reviewer = f"reviewer-{suffix}@example.test"
        password = secrets.token_urlsafe(24) + "4A"
        account = post("accounts:signUp?key=demo-local", {"email": reviewer, "password": password, "returnSecureToken": True})
        # Emulator-only administrative setup. All tested app calls use ordinary end-user tokens.
        post("projects/demo-nexus/accounts:update", {"localId": account["localId"], "customAttributes": '{"moderator":true}'},
             {"Authorization": "Bearer owner"})
        env = dict(os.environ, NEXUS_SMOKE_PLAYER_EMAIL=f"player-{suffix}@example.test",
                   NEXUS_SMOKE_REVIEWER_EMAIL=reviewer, NEXUS_SMOKE_PASSWORD=password)
        subprocess.run([str(exe)], env=env, check=True, timeout=90)


if __name__ == "__main__":
    main()
