"""Verify two real Swift event-stream clients against the local demo-nexus Firebase emulators."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    scratch = ROOT / ".build"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        binary = Path(directory) / ("lounge-stream.exe" if sys.platform == "win32" else "lounge-stream")
        core = ROOT / "NEXUS" / "Features" / "Discovery" / "Core"
        sources = [core / name for name in (
            "FirebaseIdentityService.swift", "FirebaseCaseService.swift", "FirebaseLoungeService.swift", "FirebaseSquadMembership.swift", "FirebaseSquadDirectory.swift",
            "FirebaseLoungeEvents.swift", "FirebaseLoungeTransport.swift", "FirebaseLoungeObservation.swift"
        )]
        subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", str(ROOT / "NEXUS/Platform/Core/SharingSafety.swift"), *map(str, sources),
                        str(ROOT / "tools" / "FirebaseLoungeStreamSmoke.swift"), "-o", str(binary)],
                       check=True, timeout=180)
        try:
            subprocess.run([str(binary)], check=True, timeout=60)
        except subprocess.TimeoutExpired:
            raise SystemExit("No complete stream confirmation within 60 seconds. Check Auth on 9099 and Database on 9000 for demo-nexus.")


if __name__ == "__main__":
    main()
