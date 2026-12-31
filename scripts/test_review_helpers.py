"""Offline checks for client configuration and manual review logs."""

from contextlib import redirect_stdout
import io
import json
import plistlib
import tempfile
from pathlib import Path
import unittest
from unittest.mock import Mock, call, patch

from configure_hosted_simulator import apple_settings, client_settings, write_overlay
import private_mac


CONFIG = Path(__file__).resolve().parents[1] / "Configuration"
PAIR = {"NEXUS_FIREBASE_PROJECT_ID": "nexus-sample", "NEXUS_FIREBASE_WEB_API_KEY": "a" * 24}
POLICY = "NEXUS_ALLOW_LOCAL_EMULATORS"


class ConfigurationTests(unittest.TestCase):
    def test_empty_input_matches_offline_template_and_keeps_classroom_defaults(self):
        template = (CONFIG / "Local.xcconfig.example").read_text(encoding="utf-8")
        settings = dict(tuple(part.strip() for part in line.split("=", 1))
                        for line in template.splitlines() if line.strip() and not line.startswith("//"))
        self.assertEqual(client_settings({}), settings)
        self.assertEqual(settings.pop(POLICY), "NO")
        self.assertFalse(any(settings.values()))
        defaults = (CONFIG / "Sprint2.xcconfig").read_text(encoding="utf-8")
        self.assertNotIn("#include", defaults)
        self.assertIn(POLICY + " = NO", defaults)
        hosted = (CONFIG / "HostedDefaults.xcconfig").read_text(encoding="utf-8")
        self.assertLess(hosted.index('#include? "Hosted.xcconfig"'), hosted.index(POLICY + " = NO"))
        self.assertNotIn('Local.xcconfig', hosted)

    def test_hosted_pair_disables_fallback_and_excludes_unrelated_settings(self):
        inputs = {**PAIR, POLICY: "YES", "UNRELATED": "ignore"}
        self.assertEqual(client_settings(inputs), {
            **PAIR, POLICY: "NO", "NEXUS_FIREBASE_DATABASE_URL": "",
            "NEXUS_HIGHLIGHT_MEDIA_URL": "", "NEXUS_CLOUDINARY_CLOUD": "",
        })

    def test_hosted_urls_are_escaped_for_xcode(self):
        db = "nexus-sample-default-rtdb.europe-west1.firebasedatabase.app/"
        media = "media.example.org:8443/highlightMedia"
        result = client_settings(dict(PAIR, NEXUS_FIREBASE_DATABASE_URL="https://" + db,
                                      NEXUS_HIGHLIGHT_MEDIA_URL="https://" + media,
                                      NEXUS_CLOUDINARY_CLOUD="sample-cloud"))
        self.assertEqual(result["NEXUS_FIREBASE_DATABASE_URL"], "https:/$()/" + db)
        self.assertEqual(result["NEXUS_HIGHLIGHT_MEDIA_URL"], "https:/$()/" + media)
        self.assertEqual(result["NEXUS_CLOUDINARY_CLOUD"], "sample-cloud")

    def test_incomplete_or_demo_hosted_project_is_rejected(self):
        for values in ({name: value} for name, value in PAIR.items()):
            with self.assertRaises(ValueError):
                client_settings(values)
        for values in ({"NEXUS_FIREBASE_DATABASE_URL": "https://nexus-sample-default-rtdb.firebaseio.com"},
                       {"NEXUS_HIGHLIGHT_MEDIA_URL": "https://media.example.org"},
                       {"NEXUS_CLOUDINARY_CLOUD": "sample"},
                       dict(PAIR, NEXUS_FIREBASE_PROJECT_ID="demo-sample")):
            with self.assertRaises(ValueError):
                client_settings(values)

    def test_invalid_provider_overrides_are_rejected(self):
        for field, value in (
            ("NEXUS_FIREBASE_DATABASE_URL", "https://other-project-default-rtdb.firebaseio.com"),
            ("NEXUS_CLOUDINARY_CLOUD", "invalid/cloud"),
            ("NEXUS_HIGHLIGHT_MEDIA_URL", "http://media.example.org"),
            ("NEXUS_HIGHLIGHT_MEDIA_URL", "https://name@media.example.org"),
            ("NEXUS_HIGHLIGHT_MEDIA_URL", "https://media.example.org/../path"),
            ("NEXUS_HIGHLIGHT_MEDIA_URL", "https://media.example.org:65536"),
        ):
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                client_settings({**PAIR, field: value})


class AppleOverlayTests(unittest.TestCase):
    def setUp(self):
        self.bundle = "test.fixture.client"
        self.project = ("PRODUCT_BUNDLE_IDENTIFIER = " + self.bundle + ";\n") * 2
        self.data = dict(PLIST_VERSION="1", BUNDLE_ID=self.bundle, GOOGLE_APP_ID="1:123:ios:abc0123456789",
                         PROJECT_ID="nexus-sample", GCM_SENDER_ID="123", API_KEY="AI" + "za" + "x" * 35,
                         DATABASE_URL="https://nexus-sample-default-rtdb.europe-west1.firebasedatabase.app",
                         IS_ANALYTICS_ENABLED=True, EXTRA="unused")

    def settings(self, **changes):
        return apple_settings(plistlib.dumps({**self.data, **changes}), self.project)

    def test_only_client_settings_are_mapped_and_emulator_fallback_is_disabled(self):
        result = self.settings()
        self.assertEqual(result, client_settings({**PAIR, "NEXUS_FIREBASE_WEB_API_KEY": self.data["API_KEY"],
                                                 "NEXUS_FIREBASE_DATABASE_URL": self.data["DATABASE_URL"]}))
        self.assertEqual(result[POLICY], "NO")
        self.assertNotIn("unused", result.values())

    def test_malformed_input_is_rejected_without_echoing_client_values(self):
        for changes in [dict(PLIST_VERSION="2"), dict(BUNDLE_ID="other.app"), dict(GOOGLE_APP_ID="1:123:android:abc0123456789"),
                        dict(GCM_SENDER_ID="321"), dict(PROJECT_ID="other-project"), dict(API_KEY="invalid"), dict(API_KEY=42),
                        dict(DATABASE_URL=""), dict(DATABASE_URL=self.data["DATABASE_URL"] + "?secret=extra")]:
            with self.subTest(field=next(iter(changes))), self.assertRaises(ValueError) as error:
                self.settings(**changes)
            self.assertNotIn(self.data["API_KEY"], str(error.exception))
        with self.assertRaises(ValueError):
            apple_settings(b"unreadable", self.project)

    def test_overlay_is_external_private_and_exclusive(self):
        with tempfile.TemporaryDirectory() as name:
            parent = Path(name).resolve()
            root, output = parent / "Source", parent / "Hosted.xcconfig"
            root.mkdir()
            for invalid in [root/"Local.xcconfig", parent/"Hosted.txt", Path("Hosted.xcconfig")]:
                with self.assertRaises(ValueError):
                    write_overlay(invalid, self.settings(), root)
            write_overlay(output, self.settings(), root)
            original = output.read_bytes()
            self.assertIn(b"https:/$()/", original)
            self.assertNotIn(b"unused", original)
            with self.assertRaises(FileExistsError):
                write_overlay(output, client_settings({}), root)
            self.assertEqual(output.read_bytes(), original)
            self.assertFalse(any(root.iterdir()))


class HostedRulesInputs(unittest.TestCase):
    """Check the deployment inputs. The emulator alone does not enforce composite indexes."""
    backend = CONFIG.parent / "backend"

    def test_rules_and_index_paths_are_local_and_realtime_root_stays_locked(self):
        config = json.loads((self.backend / "firebase.json").read_bytes())
        self.assertEqual(config["firestore"]["rules"], "firestore.rules")
        self.assertEqual(config["firestore"]["indexes"], "firestore.indexes.json")
        self.assertEqual(config["database"]["rules"], "database.rules.json")
        rules = json.loads((self.backend / "database.rules.json").read_bytes())["rules"]
        self.assertIs(rules[".read"], False)
        self.assertIs(rules[".write"], False)
        for name in ("firestore.rules", "database.rules.json"):
            text = (self.backend / name).read_text(encoding="utf-8")
            for local in ("demo-nexus", "localhost", "127.0.0.1"):
                self.assertNotIn(local, text)

    def test_sorted_queries_have_collection_indexes(self):
        # Equality-only profile filters can merge automatic single-field indexes.
        # A same-direction trailing document ID is implicit in these definitions.
        spec = json.loads((self.backend / "firestore.indexes.json").read_bytes())
        self.assertEqual(spec["fieldOverrides"], [])
        asc, desc = "ASCENDING", "DESCENDING"
        status = ("status", asc)
        required = {
            ("directMessages", ("senderUID", asc), ("sentAt", desc)),
            ("directMessages", ("recipientUID", asc), ("sentAt", desc)),
            ("directMessages", ("senderUID", asc), ("recipientUID", asc), ("sentAt", desc)),
            ("moderationReports", ("reporterUID", asc), ("createdAt", desc)),
        }
        for collection in ("moderationReports", "coachApplications", "communityHighlights"):
            for direction in (asc, desc):
                required.add((collection, status, ("createdAt", direction)))
            if collection != "communityHighlights":
                required.add((collection, status, ("reviewedAt", desc)))
        available = {(index["collectionGroup"], *((f["fieldPath"], f.get("order")) for f in index["fields"]))
                     for index in spec["indexes"] if index["queryScope"] == "COLLECTION"}
        self.assertFalse(required - available, "An ordered Firebase query lost its composite index")


class ReviewLogTests(unittest.TestCase):
    def replay(self, checkpoints):
        server = Mock()
        server.check.side_effect = checkpoints.__getitem__
        with patch("builtins.input", side_effect=[*checkpoints, "END"]), \
                patch.object(private_mac, "log") as logged, redirect_stdout(io.StringIO()):
            private_mac.live_checks(server)
        self.assertEqual(server.check.call_args_list, [call(step) for step in checkpoints])
        return [entry.args[0] for entry in logged.call_args_list]

    def test_appeal_does_not_require_or_log_media_fields(self):
        for outcome in ("upheld", "withdrawn"):
            with self.subTest(outcome=outcome):
                lines = self.replay({"report": {"id": "one"}, "appeal": {"id": "one", "outcome": outcome}})
                self.assertIn("Verified warning outcome / " + outcome, lines)
                self.assertFalse(any("Original MP4" in line for line in lines))
                self.assertIn("report, appeal", lines[-1])

    def test_mismatched_or_unknown_appeal_is_rejected(self):
        for other in ({"id": "other", "outcome": "upheld"}, {"id": "one", "outcome": "unknown"}):
            with self.assertRaises(private_mac.CheckFailed):
                self.replay({"report": {"id": "one"}, "appeal": other})

    def test_pending_and_approved_still_require_identical_media(self):
        clip = {"id": "clip", "bytes": 24, "sha256": "a" * 64}
        lines = self.replay({"pending": clip, "approved": clip.copy()})
        self.assertEqual(lines.count("Original MP4 24 bytes / SHA-256 " + clip["sha256"]), 2)
        with self.assertRaises(private_mac.CheckFailed):
            self.replay({"pending": clip, "approved": dict(clip, bytes=25)})


if __name__ == "__main__":
    unittest.main()
