"""Fixture and isolation guards for the Release 21 runner. No native or live traffic."""
import copy
import unittest
import review_mac
import verify_release as gate


class IsolationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = review_mac.verified()

    def test_project_floor_and_format(self):
        key = "NEXUS.xcodeproj/project.pbxproj"
        for old, new in ((b"objectVersion = 77;",b"objectVersion = 110;"),
                         (b"TARGET = 26.0;",b"TARGET = 27.0;"),
                         (b"SWIFT_VERSION = 5.0;",b"SWIFT_VERSION = 6.0;"),
                         (b"SDKROOT = iphoneos;",b"SDKROOT = iphoneos27.0;")):
            with self.subTest(setting=old), self.assertRaises(ValueError):
                review_mac.verify_test_route({**self.files, key:self.files[key].replace(old,new,1)})

    def test_course_toolchains(self):
        for code, sdk, compiler in [("26.6","26.5","6.3.2"),("26.6.1","26.5.1","6.3"),
                                    ("27","27.0","6.4"),("27.3","27.2","6.4.1")]:
            gate.check_toolchain("Xcode "+code+"\nBuild version example",sdk,
                                 "Apple Swift version "+compiler+" (swiftlang)")
        for code, sdk, compiler in [("26.5","26.5","6.3"),("26.6","27.0","6.4"),
                                    ("26.6","26.5","6.2"),("27","26.5","6.4"),
                                    ("26.6 beta","26.5","6.3"),("26.60","26.5","6.3")]:
            with self.subTest(xcode=code), self.assertRaises(ValueError):
                gate.check_toolchain("Xcode "+code,sdk,"Apple Swift version "+compiler)

    def test_selected_tablet(self):
        prefix = "com.apple.CoreSimulator.SimDeviceType.iPad-"
        m4 = prefix+"Air-11-inch-M4"
        m3 = prefix+"Air-11-inch-M3"
        self.assertEqual(gate.demo.tablet_choice([m3,m4], {m3,m4}),m4)
        self.assertEqual(gate.demo.tablet_choice([m3], {m3}),m3)

    def test_inventory_is_complete(self):
        gate.inventory(self.files)
        broken = dict(self.files)
        path = 'NEXUSUITests/ConnectedPracticeTests.swift'
        broken[path] = broken[path].replace(b"func test", b"func missing", 1)
        with self.assertRaises(ValueError):
            gate.inventory(broken)

    def test_test_action_cannot_use_sign_in_build(self):
        scheme = 'NEXUS.xcodeproj/xcshareddata/xcschemes/NEXUS.xcscheme'
        for old, new in ((b'LocalTests',b'Debug'), (b'LaunchAction buildConfiguration="Debug"',b'LaunchAction buildConfiguration="LocalTests"')):
            broken = dict(self.files)
            broken[scheme] = self.files[scheme].replace(old,new)
            with self.assertRaises(ValueError):
                review_mac.verify_test_route(broken)

    def test_reject_link_to_hosted_overlay(self):
        for key in ['Configuration/LocalTests.xcconfig','Configuration/Sprint2.xcconfig']:
            bad = dict(self.files)
            bad[key] += b'\n#include "Hosted.xcconfig"\n'
            with self.assertRaises(ValueError):
                review_mac.verify_test_route(bad)

    def test_compiled_settings_never_allow_private_or_emulator_target(self):
        good = {'CFBundleIdentifier':'BP.NEXUS.Sprint2.LocalTests','DTPlatformName':'iphonesimulator',
                'NexusAllowLocalEmulators':'NO','FIREBASE_ANALYTICS_COLLECTION_ENABLED':False,
                'MinimumOSVersion':'26.0','UIDeviceFamily':[1,2]}
        gate.local_product(good)
        for name in list(gate.classroom.FIELDS.values())+list(good)+['NexusApprovedMediaURL']:
            with self.assertRaises(ValueError):
                gate.local_product({**good,name:'unexpected'})

    def test_environment(self):
        self.assertEqual(gate.clean_environment({'HOME':'ok','NEXUS_CLASSROOM_EMULATOR':'YES',
            'NEXUS_FIREBASE_PROJECT_ID':'unexpected','NEXUS_DEMO_TEST_RUN':'no'}),{'HOME':'ok'})

    def test_no_accidental_test_loss(self):
        cases = gate.demo.TESTS + gate.AUDIT_CASES
        tree = {'testNodes':[{'nodeType':'Test Case','nodeIdentifier':n+'()','result':'Passed'} for n in cases]}
        summary = {'result':'Passed','passedTests':10,'failedTests':0,'skippedTests':0}
        self.assertEqual(gate.demo.verify_cases(summary,tree,cases),list(cases))
        for field in ('skippedTests','expectedFailures','failedTests'):
            with self.assertRaises(ValueError):
                gate.demo.verify_cases({**summary,field:1},tree,cases)
        clone = copy.deepcopy(tree)
        clone['testNodes'][0] = clone['testNodes'][1]
        with self.assertRaises(ValueError):
            gate.demo.verify_cases(summary,clone,cases)

if __name__ == '__main__':
    unittest.main()
