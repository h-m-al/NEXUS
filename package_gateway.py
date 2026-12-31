"""Produce a separate review ZIP for one already approved media host. Never deploy or contact it."""
from pathlib import Path, PurePosixPath
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import argparse
import json
import re
import stat

import classroom
import prepare_cloud as cloud

ORIGIN = cloud.SERVER_PIN
QA = "scripts/qa-inputs.json"
ROOT = classroom.ROOT


def snapshot():
    # Only approved distribution entries are allowed, even if the operator
    # has subsequently created local settings, logs, build products or keys.
    _, inputs = classroom.inputs()
    cloud.layout(inputs)
    items = {}
    manifest = (ROOT / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    for row in manifest:
        expected, name = row.split("  ", 1)
        path = PurePosixPath(name)
        source = ROOT / name
        cloud.check(re.fullmatch("[0-9a-f]{64}",expected) and name == path.as_posix()
                    and name not in items and not path.is_absolute() and ".." not in path.parts
                    and ":" not in name and "\\" not in name and source.resolve() == source and source.is_file()
                    and source.name not in ("SHA256SUMS", "Hosted.xcconfig", "Local.xcconfig", "GoogleService-Info.plist",
                                            ".env", "README.txt")
                    and not source.name.endswith((".p8", ".p12", ".key", ".pem", ".mobileprovision")),
                    "Unexpected release entry.")
        data = source.read_bytes()
        cloud.check(classroom.digest(data) == expected, "Modified file. Use the clean team ZIP.")
        items[name] = data
    cloud.check(inputs.keys() <= items.keys() and all(items[k]==v for k,v in inputs.items())
                and classroom.digest(items[QA]) == classroom.MANIFEST,
                "Wrong release or inconsistent input set.")
    return items


def repin(items, host):
    cloud.check(host and cloud.media_origin(host) != cloud.media_origin(""), "A reviewed HTTPS host is required.")
    cloud.check(cloud.pinned_origin(items) == cloud.media_origin(""), "Start with the original private lab ZIP.")
    result = items.copy()
    result[ORIGIN] = (json.dumps({"host": host}, separators=(",",":")) + "\n").encode()
    qa = json.loads(items[QA])
    old_pin = cloud.media_setting(cloud.media_origin("")).encode()
    new_pin = cloud.media_setting(cloud.media_origin(host)).encode()
    result[cloud.CLIENT_PIN] = items[cloud.CLIENT_PIN].replace(old_pin, new_pin, 1)
    cloud.check(cloud.pinned_origin(result) == cloud.media_origin(host), "Updated host mismatch.")
    for name in (ORIGIN, cloud.CLIENT_PIN):
        cloud.check(qa[name] == classroom.digest(items[name]), "Original host mismatch.")
        qa[name] = classroom.digest(result[name])
    result[QA] = (json.dumps(qa,indent=2,sort_keys=True)+"\n").encode()
    for script, key, target in [("classroom.py","MANIFEST",QA),("Build-Media.py","PIN","classroom.py")]:
        old = f"{key} = '{classroom.digest(items[target])}'".encode()
        new = f"{key} = '{classroom.digest(result[target])}'".encode()
        cloud.check(items[script].count(old) == 1, "Unexpected source pin.")
        result[script] = items[script].replace(old, new, 1)
    result["SHA256SUMS"] = "".join(classroom.digest(result[k])+"  "+k+"\n" for k in sorted(result)).encode()
    return result


def package(host, destination):
    target = destination.resolve()
    cloud.check(not target.is_relative_to(ROOT) and target.suffix == ".zip"
                and not destination.is_symlink(), "Use a new ZIP outside this directory.")
    items = repin(snapshot(), host)
    with target.open("xb") as out:
        with ZipFile(out,"w") as z:
            for name, data in sorted(items.items()):
                entry = ZipInfo("NEXUS/" + name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | (0o755 if name=="Open NEXUS.command" else 0o644)) << 16
                z.writestr(entry,data,compress_type=ZIP_DEFLATED)
    with ZipFile(target) as z:
        cloud.check(z.testzip() is None and len(z.namelist()) == len(items)
                    and all(z.read("NEXUS/"+k) == v for k,v in items.items()), "Verification failed.")
    return classroom.digest(target.read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--approved-host",required=True,help="Reviewed DNS name only. The app sends Firebase user tokens to this host.")
    parser.add_argument("--output",type=Path,required=True)
    args = parser.parse_args()
    try:
        print("New test ZIP SHA-256", package(args.approved_host, args.output))
        print("No service has been deployed or tested. Check the DNS name independently before installing.")
    except (ValueError, KeyError, OSError):
        raise SystemExit("Stopped. Check the approved hostname, clean lab package and new output path.") from None
