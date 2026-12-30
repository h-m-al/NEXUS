"""Exercise the actual Foundation HTTP adapter against a disposable loopback fixture."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Thread

ROOT = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"
PORT = 9099

SWIFT = """
import Foundation

@main struct Probe {
    @MainActor static func main() async throws {
        let service = EmulatorIdentityService()
        let id = try await service.register(email: "local@example.test", password: "fixture123")
        guard id.userID == "fixture-user" else { throw IdentityIssue.badResponse }
        service.signOut()
        let restored = try await service.signIn(email: "local@example.test", password: "fixture123")
        guard restored == id else { throw IdentityIssue.badResponse }
        try await service.requestPasswordReset(email: "unknown@example.test")
        service.signOut()
        do {
            _ = try await service.signIn(email: "redirect@example.test", password: "fixture123")
            throw IdentityIssue.badResponse
        } catch IdentityIssue.unavailable { }
        guard service.identity == nil else { throw IdentityIssue.badResponse }
    }
}
"""


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        method = self.path.partition("/v1/accounts:")[2].partition("?")[0]
        self.server.calls.append(method)
        if method not in {"signInWithPassword", "signUp", "sendOobCode"}:
            self.send_error(404)
            return
        if payload["email"] == "redirect@example.test":
            self.send_response(307)
            self.send_header("Location", f"http://{HOST}:{PORT}/unexpected-redirect")
            self.end_headers()
            return
        status = 200
        reply = {"localId": "fixture-user", "idToken": "memory-only-fixture"}
        if method == "sendOobCode":
            if payload.get("requestType") != "PASSWORD_RESET":
                self.send_error(400)
                return
            status, reply = 400, {"error": {"message": "EMAIL_NOT_FOUND"}}
        encoded = json.dumps(reply).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)


def main():
    scratch = ROOT / ".build"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        folder = Path(directory)
        main_file = folder / "Probe.swift"
        main_file.write_text(SWIFT, encoding="utf-8")
        binary = folder / ("probe.exe" if sys.platform == "win32" else "probe")
        subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5",
                        str(ROOT / "NEXUS/Features/Discovery/Core/FirebaseIdentityService.swift"),
                        str(main_file), "-o", str(binary)], check=True, timeout=120)
        try:
            server = ThreadingHTTPServer((HOST, PORT), Fixture)
        except OSError as error:
            raise SystemExit("Local fixture could not bind port 9099. Existing listeners were left in place.") from error
        with server:
            server.calls = []
            worker = Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                subprocess.run([str(binary)], check=True, timeout=40)
            finally:
                server.shutdown()
                worker.join(timeout=5)
            expected = ["signUp", "signInWithPassword", "sendOobCode", "signInWithPassword"]
            if server.calls != expected:
                raise SystemExit("Unexpected request sequence or redirect follow.")
    print("PASS: Foundation loopback register, sign-in, reset and redirect refusal (HTTP fixture).")


if __name__ == "__main__":
    main()
