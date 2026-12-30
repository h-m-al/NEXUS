"""Create private build-time settings from the team's public client configuration."""
import argparse
import os
import plistlib
from pathlib import Path
import re


def media_setting(url):
    if not url:
        return ""
    # Keep this public build setting in sync with FirebaseConfiguration.hostedMediaURL.
    label = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
    match = re.fullmatch(r"https://(?:" + label + r"\.)+[A-Za-z]{2,63}(?::([1-9][0-9]{0,4}))?"
                         r"(?:/[A-Za-z0-9_~-][A-Za-z0-9._~-]*)*/?", url)
    if not match or int(match[1] or 443) > 65535:
        raise ValueError("Supply an HTTPS highlight gateway URL with a DNS host and optional route only.")
    return url.replace("https://", "https:/$()/", 1)


def client_settings(env):
    project, key, database, cloud = (env.get("NEXUS_" + name, "") for name in
        ("FIREBASE_PROJECT_ID", "FIREBASE_WEB_API_KEY", "FIREBASE_DATABASE_URL", "CLOUDINARY_CLOUD"))
    gateway = env.get("NEXUS_HIGHLIGHT_MEDIA_URL", "")
    # A fully empty input requests an offline simulator. Reject partial settings
    # before writing a file so they cannot silently select a different workspace.
    if any((project, key, database, cloud, gateway)):
        if (project.startswith("demo-") or not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", project)
                or not re.fullmatch(r"[A-Za-z0-9_-]{20,128}", key)):
            raise ValueError("Supply a non-demo Firebase project ID and its public client API key together.")
    if database:
        host = re.escape(project) + r"-default-rtdb(?:\.firebaseio\.com|\.[a-z0-9-]+\.firebasedatabase\.app)"
        if not re.fullmatch("https://" + host + "/?", database):
            raise ValueError("Supply the HTTPS RTDB address for the configured project.")
        database = database.replace("https://", "https:/$()/", 1)
    if cloud and not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,62}", cloud):
        raise ValueError("Invalid Cloudinary cloud name.")
    # The simulator fallback, device release and Analytics policy must agree.
    # Classroom emulators keep their default by omitting Local.xcconfig entirely.
    return {"NEXUS_ALLOW_LOCAL_EMULATORS": "NO",
            "NEXUS_FIREBASE_PROJECT_ID": project, "NEXUS_FIREBASE_WEB_API_KEY": key,
            "NEXUS_HIGHLIGHT_MEDIA_URL": media_setting(gateway),
            "NEXUS_FIREBASE_DATABASE_URL": database, "NEXUS_CLOUDINARY_CLOUD": cloud}


def apple_settings(data, project_file):
    """Map an Apple Firebase client plist to the REST app's build settings only."""
    try:
        client = plistlib.loads(data)
    except Exception:
        raise ValueError("Unreadable Apple client plist.") from None
    names = ("PLIST_VERSION", "BUNDLE_ID", "GOOGLE_APP_ID", "PROJECT_ID", "GCM_SENDER_ID", "API_KEY", "DATABASE_URL")
    if not isinstance(client, dict) or not all(isinstance(client.get(k), str) and client[k] for k in names):
        raise ValueError("Incomplete Apple client plist.")
    sender = client["GCM_SENDER_ID"]
    bundle = client["BUNDLE_ID"]
    if (client["PLIST_VERSION"] != "1" or not re.fullmatch(r"[0-9]+", sender)
            or not re.fullmatch(r"1:" + sender + r":ios:[0-9a-f]{8,64}", client["GOOGLE_APP_ID"])
            or not re.fullmatch(r"AIza[A-Za-z0-9_-]{35}", client["API_KEY"])
            or not re.fullmatch(r"[A-Za-z0-9.-]+", bundle)
            or project_file.count("PRODUCT_BUNDLE_IDENTIFIER = " + bundle + ";") != 2
            or bundle.endswith("UITests")):
        raise ValueError("Check the Apple app registration against both app configurations.")
    # Deliberately ignore process overrides, Analytics and unrelated plist fields.
    return client_settings({"NEXUS_FIREBASE_PROJECT_ID": client["PROJECT_ID"],
                            "NEXUS_FIREBASE_WEB_API_KEY": client["API_KEY"],
                            "NEXUS_FIREBASE_DATABASE_URL": client["DATABASE_URL"]})


def write_overlay(path, values, source):
    # The caller opts in per build with xcodebuild -xcconfig. Never switch the
    # default project or overwrite an existing team configuration.
    if (path.suffix != ".xcconfig" or not path.is_absolute()
            or path.resolve().is_relative_to(source.resolve())):
        raise ValueError("Choose an absolute .xcconfig path outside the source tree.")
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as output:
        output.writelines(f"{field} = {value}\n" for field, value in values.items())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plist", type=Path, help="Use the Apple client plist without bundling it")
    parser.add_argument("--output", type=Path, help="New external .xcconfig file for an opt-in hosted build")
    args = parser.parse_args()
    if args.plist is not None or args.output is not None:
        if args.plist is None or args.output is None:
            parser.error("Supply --plist and --output together.")
        root = Path(__file__).resolve().parents[1]
        project = (root / "NEXUS.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        values = apple_settings(args.plist.read_bytes(), project)
        write_overlay(args.output, values, root)
        print("Hosted overlay prepared outside the project. Default builds remain unchanged.")
        return
    values = client_settings(os.environ)
    path = Path(__file__).resolve().parents[1] / "Configuration/Local.xcconfig"
    with path.open("x", encoding="utf-8") as output:
        output.writelines(f"{field} = {value}\n" for field, value in values.items())
    print("Hosted client settings prepared. Check the displayed Firebase project on a clean simulator."
          if values["NEXUS_FIREBASE_PROJECT_ID"] else "Offline simulator settings prepared. Local emulators are disabled.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError):
        raise SystemExit("No configuration written. Check the client settings and use a new, writable output path.") from None
