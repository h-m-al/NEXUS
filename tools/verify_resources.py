#!/usr/bin/env python3
"""Read-only checks for NEXUS Sprint 2's packaged resources. Run with Python 3.9+."""
import json
import math
import plistlib
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "NEXUS"
ASSETS = APP / "Assets.xcassets"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_pbxproj(path):
    """Read the dictionaries, arrays and strings of an Xcode OpenStep project."""
    pattern = r'"(?:\\.|[^"\\])*"|/\*[\s\S]*?\*/|//[^\n]*|[{}=;(),]|[^\s{}=;(),"]+'
    tokens = iter(t for t in re.findall(pattern, path.read_text(encoding="utf-8"))
                  if not t.startswith(("/*", "//")))

    def expect(token):
        require(next(tokens) == token, f"expected {token} in {path.name}")

    def value(token):
        if token == "{":
            result = {}
            for key in tokens:
                if key == "}":
                    return result
                expect("=")
                result[key.strip('"')] = value(next(tokens))
                expect(";")
        elif token == "(":
            result = []
            for item in tokens:
                if item == ")":
                    return result
                if item != ",":
                    result.append(value(item))
        else:
            return token.strip('"')
        raise ValueError(f"unfinished container in {path.name}")

    project = value(next(tokens))
    require(next(tokens, None) is None, "unexpected trailing project data")
    return project


def project_settings():
    project_dir = ROOT / "NEXUS.xcodeproj"
    project = read_pbxproj(project_dir / "project.pbxproj")
    objects = project["objects"]
    root = objects[project["rootObject"]]
    scheme = ET.parse(project_dir / "xcshareddata/xcschemes/NEXUS.xcscheme")
    refs = scheme.findall(".//BuildableReference")
    for action in ("BuildAction", "LaunchAction", "ProfileAction"):
        require(scheme.find(f"{action}//BuildableReference") is not None, f"missing {action} reference")
    target_id = refs[0].attrib["BlueprintIdentifier"]
    target = objects[target_id]
    require(target_id in root["targets"] and target["isa"] == "PBXNativeTarget"
            and target["productType"] == "com.apple.product-type.application", "invalid app target")
    product = objects[target["productReference"]]["path"]
    ui_targets = [key for key in root["targets"] if objects[key]["productType"] == "com.apple.product-type.bundle.ui-testing"]
    require(len(ui_targets) == 1, "expected one native UI test target")
    ui_id = ui_targets[0]
    ui = objects[ui_id]
    require(ui["isa"] == "PBXNativeTarget" and ui["name"] == "NEXUSUITests"
            and objects[ui["productReference"]]["path"] == "NEXUSUITests.xctest", "invalid native UI test product")
    for ref in refs:
        blueprint = ref.get("BlueprintIdentifier")
        require(blueprint in {target_id, ui_id}, "unexpected shared scheme target")
        native = objects[blueprint]
        expected = {"BlueprintName": native["name"], "BuildableName": objects[native["productReference"]]["path"],
                    "ReferencedContainer": "container:" + project_dir.name}
        require(all(ref.get(k) == v for k, v in expected.items()), "shared scheme target mismatch")
    for action in ("LaunchAction", "ProfileAction"):
        require(scheme.find(f"{action}//BuildableReference").get("BlueprintIdentifier") == target_id,
                f"{action} must use the application")
    entries = scheme.findall("BuildAction/BuildActionEntries/BuildActionEntry")
    build = {entry.find("BuildableReference").get("BlueprintIdentifier"): entry for entry in entries}
    flags = ("buildForTesting", "buildForRunning", "buildForProfiling", "buildForArchiving", "buildForAnalyzing")
    require(len(entries) == 2 and set(build) == {target_id, ui_id}
            and all(build[target_id].get(flag) == "YES" for flag in flags)
            and build[ui_id].get(flags[0]) == "YES" and all(build[ui_id].get(flag) == "NO" for flag in flags[1:]),
            "invalid application or UI test build actions")
    testables = scheme.findall("TestAction/Testables/TestableReference")
    require(len(testables) == 1 and testables[0].get("skipped") == "NO"
            and testables[0].find("BuildableReference").get("BlueprintIdentifier") == ui_id,
            "shared scheme does not execute NEXUSUITests")
    dependencies = [objects[key] for key in ui["dependencies"]]
    require(len(dependencies) == 1 and dependencies[0]["isa"] == "PBXTargetDependency"
            and dependencies[0]["target"] == target_id
            and objects[dependencies[0]["targetProxy"]]["remoteGlobalIDString"] == target_id
            and root["attributes"]["TargetAttributes"][ui_id]["TestTargetID"] == target_id,
            "UI test target must run against the NEXUS application")
    ui_configs = [objects[key] for key in objects[ui["buildConfigurationList"]]["buildConfigurations"]]
    require({item["name"] for item in ui_configs} == {"Debug", "Release"} and
            all(item["buildSettings"]["TEST_TARGET_NAME"] == target["name"] for item in ui_configs),
            "UI test host configuration mismatch")
    require(any(objects[key].get("path") == "NEXUSUITests" and
                objects[key]["isa"] == "PBXFileSystemSynchronizedRootGroup" for key in ui["fileSystemSynchronizedGroups"])
            and (ROOT / "NEXUSUITests/DemoInteractionTests.swift").is_file()
            and any(objects[key]["isa"] == "PBXSourcesBuildPhase" for key in ui["buildPhases"]),
            "UI test source is missing from the test target")
    require(any(objects[key]["isa"] == "PBXFileSystemSynchronizedRootGroup" and
                objects[key]["path"] == APP.name and not objects[key].get("exceptions")
                for key in target["fileSystemSynchronizedGroups"]), "verify synchronized NEXUS resources")
    require(any(objects[key]["isa"] == "PBXResourcesBuildPhase" for key in target["buildPhases"]),
            "missing app resources build phase")
    print(f"Shared scheme: {product} and {ui['name']} reference the application and native UI test targets")
    configs = [objects[key] for key in objects[target["buildConfigurationList"]]["buildConfigurations"]]
    names = {config["name"] for config in configs}
    require(names == {"Debug", "Release"} and len(configs) == 2, "unexpected target configurations")
    for action in ("TestAction", "LaunchAction", "ProfileAction", "AnalyzeAction", "ArchiveAction"):
        require(scheme.find(action).get("buildConfiguration") in names, f"invalid {action} configuration")
    products = {objects[item]["productName"] for item in target["packageProductDependencies"]}
    require(products == {"FirebaseCore", "FirebaseAnalyticsCore"}, "unexpected Firebase products")
    require(len(root["packageReferences"]) == 1 and objects[root["packageReferences"][0]]["requirement"]
            == {"kind": "exactVersion", "version": "12.6.0"}, "unexpected Firebase SDK requirement")
    info = plistlib.loads((ROOT / "Configuration/Info.plist").read_bytes())
    require(info.get("FIREBASE_ANALYTICS_COLLECTION_ENABLED") is False and
            info.get("GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED") is False and
            info.get("FirebaseAutomaticScreenReportingEnabled") is False, "analytics defaults changed")
    require((ASSETS / (info["UILaunchScreen"]["UIImageName"] + ".imageset") / "Contents.json").is_file(),
            "missing branded launch resource")
    for config in configs:
        settings = config["buildSettings"]
        bundle = settings["PRODUCT_BUNDLE_IDENTIFIER"]
        purpose = settings["INFOPLIST_KEY_NSMicrophoneUsageDescription"]
        require(bundle == "BP.NEXUS.Sprint2" and settings["GENERATE_INFOPLIST_FILE"] == "YES",
                f"{config['name']} app bundle or generated Info.plist changed")
        require("microphone" in purpose.lower() and "device" in purpose.lower(),
                f"{config['name']} microphone purpose missing")
        print(f"{config['name']}: {bundle}. {purpose}")


def privacy():
    with (APP / "PrivacyInfo.xcprivacy").open("rb") as manifest:
        settings = plistlib.load(manifest)
    declarations = settings["NSPrivacyAccessedAPITypes"]
    require(any(item["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
                and "CA92.1" in item["NSPrivacyAccessedAPITypeReasons"] for item in declarations),
            "missing UserDefaults reason CA92.1")
    require(not settings.get("NSPrivacyTracking") and not settings.get("NSPrivacyTrackingDomains"),
            "unexpected cross-app tracking declaration")
    print(f"Privacy manifest: valid plist; UserDefaults CA92.1; {len(declarations)} API declaration(s)")


def asset_files():
    manifests = sorted(ASSETS.rglob("Contents.json"))
    references = 0
    app_icon = False
    for manifest in manifests:
        data = json.loads(manifest.read_text(encoding="utf-8"))
        require(data["info"]["version"] == 1, f"unsupported catalogue version in {manifest}")
        for item in data.get("images", []):
            if "filename" not in item:
                continue
            filename = item["filename"]
            require(Path(filename).name == filename and "/" not in filename and "\\" not in filename,
                    f"unexpected asset path {filename}")
            source = manifest.parent / filename
            require(source.is_file() and source.stat().st_size > 0, f"missing or empty {source.name}")
            references += 1
            if manifest.parent.name == "AppIcon.appiconset" and item.get("size") == "1024x1024":
                with source.open("rb") as image:
                    header = image.read(24)
                require(header[:8] == b"\x89PNG\r\n\x1a\n" and header[8:16] == b"\0\0\0\rIHDR"
                        and struct.unpack(">II", header[16:24]) == (1024, 1024), "invalid 1024px PNG icon")
                app_icon = True
            if source.suffix.lower() == ".svg":
                require(ET.parse(source).getroot().tag.rsplit("}", 1)[-1] == "svg", f"invalid {filename}")
    require(app_icon and (ASSETS / "NexusMark.imageset/Contents.json").is_file(), "missing app icon or mark")
    print(f"Asset catalogue: {len(manifests)} JSON manifests, {references} image references, 1024x1024 PNG icon")


def luminance(entry):
    require(entry["color-space"] == "srgb", "contrast check supports sRGB tokens")
    channels = entry["components"]

    def component(name):
        raw = str(channels[name])
        fraction = int(raw, 16) / 255 if raw.lower().startswith("0x") else float(raw)
        require(0 <= fraction <= 1, "invalid sRGB component")
        return fraction

    require(component("alpha") == 1, "contrast calculation needs opaque theme tokens")
    values = [component(name) for name in ("red", "green", "blue")]
    linear = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in values]
    return sum(x * y for x, y in zip(linear, (0.2126, 0.7152, 0.0722)))


def contrast():
    tokens = {}
    for path in sorted(ASSETS.glob("*.colorset/Contents.json")):
        token = path.parent.stem
        tokens[token] = {}
        for entry in json.loads(path.read_text(encoding="utf-8"))["colors"]:
            appearances = entry.get("appearances", [])
            mode = next((a["value"] for a in appearances if a["appearance"] == "luminosity"), "light")
            require(mode not in tokens[token], f"ambiguous {mode} color for {token}")
            tokens[token][mode] = luminance(entry["color"])
    pairs = [(fore, back) for back in ("NexusBackground", "NexusSurface", "NexusRaised")
             for fore in ("NexusText", "NexusSecondary", "AccentColor", "NexusGold", "NexusDanger")]
    pairs.append(("NexusOnAccent", "AccentColor"))
    for mode in ("light", "dark"):
        ratios = []
        for fore, back in pairs:
            low, high = sorted((tokens[fore][mode], tokens[back][mode]))
            ratio = (high + 0.05) / (low + 0.05)
            require(ratio >= 4.5, f"{mode} {fore} on {back}: {ratio:.3f} below 4.5")
            ratios.append((ratio, fore, back))
        least, fore, back = min(ratios)
        print(f"{mode.title()} contrast: {len(ratios)} pairs >= 4.5:1; minimum {least:.3f}:1 "
              f"({fore} on {back}), maximum {max(ratios)[0]:.3f}:1")


def command(args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=60, check=False)
    require(result.returncode == 0, f"{Path(args[0]).stem} failed: {result.stderr.strip()}")
    return result.stdout


def highlight_media():
    feature = APP / "Features/Discovery"
    source = (feature / "Core/HighlightFeed.swift").read_text(encoding="utf-8")
    identifiers = re.findall(r'GamingHighlight\s*\(\s*id:\s*"([\w-]+)"', source)
    require(len(identifiers) == len(set(identifiers)) == 4, "expected four unique catalogue entries")
    media = feature / "Media"
    require({p.stem for p in media.glob("*.mp4")} == set(identifiers), "clip catalogue mismatch")
    require({p.name for p in media.glob("*.jpg")} == {i + "-poster.jpg" for i in identifiers},
            "poster catalogue mismatch")
    probe, decode = shutil.which("ffprobe"), shutil.which("ffmpeg")
    for tool, found in (("ffprobe stream checks", probe), ("ffmpeg full decoding", decode)):
        if not found:
            print(f"SKIP {tool}: executable unavailable")
    for name in identifiers:
        clip, poster = media / (name + ".mp4"), media / (name + "-poster.jpg")
        with clip.open("rb") as file:
            require(file.read(8)[4:8] == b"ftyp", f"{name}: invalid MP4 header")
        with poster.open("rb") as file:
            require(file.read(2) == b"\xff\xd8", f"{name}: invalid JPEG header")
        metadata = []
        if probe:
            for file, codec in ((clip, "h264"), (poster, "mjpeg")):
                result = json.loads(command([probe, "-v", "error", "-select_streams", "v:0", "-show_entries",
                    "stream=codec_name,width,height:format=duration", "-of", "json", str(file)]))
                stream = result["streams"][0]
                width, height = stream["width"], stream["height"]
                require(stream["codec_name"] == codec and min(width, height) > 0, f"invalid {file.name} stream")
                metadata.append(f"{codec} {width}x{height}")
                if file == clip:
                    duration = float(result["format"]["duration"])
                    require(math.isfinite(duration) and duration > 0, f"invalid {name} duration")
                    metadata.append(f"{duration:.3f}s")
        if decode:
            for file in (clip, poster):
                command([decode, "-nostdin", "-v", "error", "-xerror", "-i", str(file), "-f", "null", "-"])
            metadata.append("clip and poster decoded")
        print(name + ": " + ", ".join(metadata or ["headers checked"]))


def main():
    failures = 0
    for check in (project_settings, privacy, asset_files, contrast, highlight_media):
        try:
            check()
        except (OSError, ValueError, KeyError, IndexError, StopIteration, ET.ParseError,
                plistlib.InvalidFileException, subprocess.TimeoutExpired, AttributeError, TypeError) as exc:
            print(f"FAIL {check.__name__}: {exc}", file=sys.stderr)
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
