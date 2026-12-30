"""Offline operator regression tests. No customer settings, SDK execution or events."""
from pathlib import Path
import plistlib
import tempfile
import unittest

import classroom


class PrivateClient(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        full, files = classroom.inputs()
        cls.project = files[full.PBX]
        cls.info = plistlib.loads(files['Configuration/Info.plist'])

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name).resolve()/'GoogleService-Info.plist'
        self.original = dict(PLIST_VERSION='1', BUNDLE_ID='BP.NEXUS.Sprint2',
                             GOOGLE_APP_ID='1:123:ios:abc12345', GCM_SENDER_ID='123',
                             PROJECT_ID='example-lab', API_KEY='AIza' + 'x' * 35,
                             DATABASE_URL='https://example-lab-default-rtdb.europe-west1.firebasedatabase.app',
                             IS_ANALYTICS_ENABLED=True)
        from scripts.configure_hosted_simulator import apple_settings
        self.settings = apple_settings(plistlib.dumps(self.original), self.project.decode())

    def client(self, **overrides):
        self.path.write_bytes(plistlib.dumps({**self.original, **overrides}))
        self.path.chmod(0o600)
        return classroom.analytics_client(self.path, self.settings, self.project)

    def test_only_client_fields(self):
        self.assertEqual(plistlib.loads(self.client(UNKNOWN='omit')), self.original)

    def test_wrong_registration(self):
        for changes in [dict(PROJECT_ID='wrong-project'),dict(BUNDLE_ID='other.bundle'),
                        dict(GOOGLE_APP_ID='1:124:ios:abc12345'),dict(API_KEY='AIza'+'z'*35),
                        dict(DATABASE_URL='https://example.invalid')]:
            with self.assertRaises(ValueError):
                self.client(**changes)

    def test_disabled_or_wrong_type(self):
        for invalid in [False, 1, 'YES']:
            with self.assertRaises(ValueError):
                self.client(IS_ANALYTICS_ENABLED=invalid)

    def test_offline_and_normal_hosted_reject_client(self):
        classroom.verify_analytics_product(self.path.parent, self.info, None)
        self.client()
        with self.assertRaises(ValueError):
            classroom.verify_analytics_product(self.path.parent, self.info, None)

    def test_opt_in_required(self):
        data = self.client()
        classroom.verify_analytics_product(self.path.parent, self.info, data)
        for name in ['FIREBASE_ANALYTICS_COLLECTION_ENABLED', 'FirebaseAutomaticScreenReportingEnabled',
                     'GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED', 'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS']:
            with self.assertRaises(ValueError):
                classroom.verify_analytics_product(self.path.parent, {**self.info, name:True}, data)

    def test_changed_or_missing_product(self):
        data = self.client()
        self.path.write_bytes(plistlib.dumps({}))
        with self.assertRaises(ValueError):
            classroom.verify_analytics_product(self.path.parent, self.info, data)
        self.path.unlink()
        with self.assertRaises(ValueError):
            classroom.verify_analytics_product(self.path.parent, self.info, data)


if __name__ == '__main__':
    unittest.main()
