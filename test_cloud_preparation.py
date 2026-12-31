"""No network or personal files. Validate private device staging and negative cases."""
from pathlib import Path
import plistlib
import tempfile
import unittest
import classroom
import prepare_cloud as cloud


class DevicePreparation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, cls.files = classroom.inputs()
        cls.original = dict(NEXUS_ALLOW_LOCAL_EMULATORS="NO",
            NEXUS_FIREBASE_DATABASE_URL="https:/$()/example-lab-default-rtdb.europe-west1.firebasedatabase.app",
            NEXUS_FIREBASE_PROJECT_ID="example-lab", NEXUS_FIREBASE_WEB_API_KEY="AIza" + "x"*35,
            NEXUS_HIGHLIGHT_MEDIA_URL="", NEXUS_CLOUDINARY_CLOUD="")

    def test_installed_simulator_check_uses_the_supplied_device_and_private_origin(self):
        from unittest.mock import patch
        import mac_full_build
        import io
        from contextlib import redirect_stdout
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder).resolve()
            (source/'Configuration').mkdir()
            (source/'Configuration/Hosted.xcconfig').write_text(
                '\n'.join(k+' = '+v for k,v in self.original.items()),encoding='utf8')
            installed = source/'NEXUS.app'
            installed.mkdir()
            keys = [cloud.CLIENT_PIN, cloud.SERVER_PIN]
            for key in keys:
                (source/key).parent.mkdir(parents=True,exist_ok=True)
                (source/key).write_bytes(self.files[key])
            uid='1855C332-3549-4F26-81A0-5511BDE994EE'
            output=io.StringIO()
            with patch.object(classroom,'SOURCE',source), \
                 patch.object(classroom,'checked_manifest',return_value=keys), \
                 patch.object(classroom,'PROJECT',classroom.digest(b'example-lab')), \
                 patch.object(classroom.sys,'platform','darwin'), \
                 patch.object(classroom.platform,'machine',return_value='arm64'), \
                 patch.object(classroom.os,'getuid',return_value=(source/'Configuration/Hosted.xcconfig').stat().st_uid,create=True), \
                 patch.object(classroom.sp,'check_output',return_value=str(installed)) as command, \
                 patch.object(classroom,'product') as verify, redirect_stdout(output):
                classroom.installed_product(uid)
                self.assertEqual(command.call_args.args[0],['xcrun','simctl','get_app_container',uid,'BP.NEXUS.Sprint2','app'])
                path,settings,driver=verify.call_args.args
                self.assertEqual(path,installed)
                self.assertIs(driver,mac_full_build)
                self.assertEqual(settings['NEXUS_HIGHLIGHT_MEDIA_URL'].replace('$()',''),cloud.pinned_origin(self.files))
                self.assertNotIn(self.original['NEXUS_FIREBASE_WEB_API_KEY'],output.getvalue())
                with self.assertRaises(ValueError):
                    classroom.installed_product('wrong device')
                command.return_value='{"devices":{"platform.iOS-26":[{"state":"Booted","udid":"a"},{"state":"Booted","udid":"b"}]}}'
                with self.assertRaises(ValueError):
                    classroom.installed_product('booted')
                verify.assert_called_once()

    def test_both_hosted_configurations_and_unsigned_device_are_separate(self):
        project = Path('NEXUS.xcodeproj')
        for mode in ('Debug', 'Release'):
            args = cloud.build_command(project, Path('PrivateBuild'), mode, False)
            self.assertIn('generic/platform=iOS Simulator', args)
            self.assertIn('ARCHS=arm64', args)
            self.assertIn(mode, args)
            self.assertNotIn('CODE_SIGNING_ALLOWED=NO', args)
        device = cloud.build_command(project, Path('PrivateBuild'), 'Debug', True)
        self.assertIn('generic/platform=iOS', device)
        self.assertIn('CODE_SIGNING_ALLOWED=NO', device)
        self.assertRaises(ValueError,cloud.build_command,Path('NEXUS-Class.xcodeproj'),Path('x'),'Debug',True)

    def test_only_offline_mode_uses_a_demo_target(self):
        import mac_full_build as full
        for mode in ('offline','hosted','analytics'):
            args = classroom.simulator_command(full, self.files, mode, Path('PrivateBuild'))
            expected = 'NEXUS-Class.xcodeproj' if mode == 'offline' else 'NEXUS.xcodeproj'
            self.assertEqual(args[2],expected)
            self.assertEqual(args[4],'NEXUS')
        invalid = dict(self.files)
        invalid['NEXUS-Class.xcodeproj/project.pbxproj'] = self.files[full.PBX]
        self.assertRaises(ValueError,classroom.simulator_command,full,invalid,'offline',Path('PrivateBuild'))
        self.assertRaises(ValueError,classroom.simulator_command,full,self.files,'other',Path('PrivateBuild'))

    def test_copy_is_isolated_and_complete(self):
        cloud.layout(self.files)
        config = cloud.settings(self.original)
        self.assertEqual(config["NEXUS_ALLOW_LOCAL_EMULATORS"], "NO")
        with tempfile.TemporaryDirectory() as directory:
            new = Path(directory).resolve() / "Project"
            result = cloud.stage(new, self.files, config)
            self.assertTrue((result / "project.pbxproj").is_file())
            for name, contents in self.files.items():
                if name.startswith(("NEXUS/", "NEXUSUITests/", "Configuration/", "NEXUS.xcodeproj/")):
                    if name.endswith("/NEXUS-Emulator.xcscheme"):
                        self.assertFalse((new / name).exists())
                    else:
                        self.assertEqual((new / name).read_bytes(), contents)
            self.assertFalse((new / "backend").exists())
            self.assertFalse(list(new.rglob("GoogleService-Info.plist")))
            self.assertFalse((new / "Configuration/Local.xcconfig").exists())
            overlay = (new / "Configuration/Hosted.xcconfig").read_text().splitlines()
            self.assertEqual(dict(line.split(" = ",1) for line in overlay), self.original)
            self.assertEqual(config["NEXUS_HIGHLIGHT_MEDIA_URL"].replace("$()", ""), cloud.pinned_origin(self.files))
            self.assertRaises(ValueError, cloud.stage, new, self.files, config)
            self.assertRaises(ValueError, cloud.stage, classroom.ROOT / "bad-output", self.files, config)

    def test_only_dedicated_emulator_scheme_opts_in(self):
        import xml.etree.ElementTree as et
        self.assertNotIn("NEXUS.xcodeproj/xcshareddata/xcschemes/NEXUS-Emulator.xcscheme", self.files)
        for project, name, expected in [("NEXUS","NEXUS", []),("NEXUS-Class","NEXUS", []),
                                         ("NEXUS-Class","NEXUS-Emulator", ["YES"])]:
            prefix = project + ".xcodeproj/xcshareddata/xcschemes/"
            scheme=et.fromstring(self.files[prefix+name+".xcscheme"])
            self.assertTrue(all(item.get("ReferencedContainer") == "container:"+project+".xcodeproj"
                                for item in scheme.findall(".//BuildableReference")))
            optins=[el.get("value") for el in scheme.findall("./LaunchAction/EnvironmentVariables/EnvironmentVariable")
                if el.get("key")=="NEXUS_CLASSROOM_EMULATOR" and el.get("isEnabled")=="YES"]
            self.assertEqual(optins,expected)
            self.assertEqual(scheme.find("LaunchAction").get("buildConfiguration"),"Debug")

    def test_wrong_region_project_or_emulator_is_rejected(self):
        for key, wrong in (("NEXUS_FIREBASE_PROJECT_ID","demo-wrong"),
                           ("NEXUS_FIREBASE_DATABASE_URL","https:/$()/other-default-rtdb.firebaseio.com"),
                           ("NEXUS_ALLOW_LOCAL_EMULATORS","YES"),
                           ("NEXUS_CLOUDINARY_CLOUD","wrong/cloud")):
            self.assertRaises(ValueError,cloud.settings,dict(self.original, **{key:wrong}))
        with tempfile.TemporaryDirectory() as directory:
            overlay = Path(directory).resolve() / "Hosted.xcconfig"
            overlay.write_text("".join(k+" = "+v+"\n" for k,v in self.original.items()))
            overlay.chmod(0o600)
            self.assertRaises(ValueError, classroom.config, overlay)

    def test_device_product_guard(self):
        values = cloud.settings(self.original)
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / "NEXUS").touch()
            info = dict(CFBundleIdentifier="BP.NEXUS.Sprint2", DTPlatformName="iphoneos",
                        UIDeviceFamily=[1,2], MinimumOSVersion="26.0",
                        NSMicrophoneUsageDescription="Voice", NSLocalNetworkUsageDescription="Peer",
                        FIREBASE_ANALYTICS_COLLECTION_ENABLED=False, FirebaseAutomaticScreenReportingEnabled=False,
                        GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED=False, GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS=False)
            info.update({v:values[k].replace("$()", "") for k,v in classroom.FIELDS.items()})
            info["NexusApprovedMediaURL"] = info["NexusHighlightMediaURL"]
            plist = app / "Info.plist"
            plist.write_bytes(plistlib.dumps(info))
            cloud.verify_product(app,values,True)
            self.assertRaises(ValueError,cloud.verify_product,app,values,False)
            for key,bad in (("NexusHighlightMediaURL","http://example.test"), ("NexusApprovedMediaURL","https://wrong.test"),
                            ("NSMicrophoneUsageDescription",""), ("UIDeviceFamily",[1]), ("MinimumOSVersion","27.0"),
                            ("NexusAllowLocalEmulators","YES"), ("NexusFirebaseProjectID","demo-nexus"),
                            ("FIREBASE_ANALYTICS_COLLECTION_ENABLED",True)):
                plist.write_bytes(plistlib.dumps(dict(info, **{key:bad})))
                self.assertRaises(ValueError,cloud.verify_product,app,values,True)


class CloudReleaseRouting(unittest.TestCase):
    def test_reject_unsafe_destination(self):
        for host in ('host.local','127.0.0.1', 'x.test', 'a.example.org','bad@host.net',
                     'localhost','port.test:443','media.org/path','x.example',None):
            self.assertRaises(ValueError,cloud.media_origin,host)

    def test_verified_destination_and_private_lab_are_separate(self):
        key=cloud.SERVER_PIN
        _, files = classroom.inputs()
        current = cloud.media_setting(cloud.pinned_origin(files)).encode()
        client = files[cloud.CLIENT_PIN]
        lab = {key:b'{"host":""}',cloud.CLIENT_PIN:client.replace(current,b"https:/$()/nexus-media.test:9443")}
        self.assertEqual(cloud.pinned_origin(lab),'https://nexus-media.test:9443')
        self.assertRaises(ValueError,cloud.pinned_origin,{**lab,key:b'{"host":"","override":true}'})
        self.assertRaises(ValueError,cloud.pinned_origin,{**lab,key:b'{"host":"other.nexus-lab.org"}'})
        for bad in (client.replace(current,b"https://wrong.test"),client.replace(b"$()",b""),
                    client+b"\nNEXUS_ALLOW_LOCAL_EMULATORS = YES",client.replace(b"Hosted.xcconfig",b"Local.xcconfig")):
            self.assertRaises(ValueError,cloud.layout,{**files,cloud.CLIENT_PIN:bad})
        sample = dict(NEXUS_ALLOW_LOCAL_EMULATORS="NO",
            NEXUS_FIREBASE_DATABASE_URL="https:/$()/example-lab-default-rtdb.europe-west1.firebasedatabase.app",
            NEXUS_FIREBASE_PROJECT_ID="example-lab", NEXUS_FIREBASE_WEB_API_KEY="AIza" + "x"*35,
            NEXUS_HIGHLIGHT_MEDIA_URL="", NEXUS_CLOUDINARY_CLOUD="")
        final=cloud.settings(sample,{key:b'{"host":"media.nexus-lab.org"}',
                                     cloud.CLIENT_PIN:client.replace(current,b"https:/$()/media.nexus-lab.org")})
        self.assertEqual(final['NEXUS_HIGHLIGHT_MEDIA_URL'],'https:/$()/media.nexus-lab.org')
        self.assertEqual([i for i in sample if sample[i]!=final[i]],['NEXUS_HIGHLIGHT_MEDIA_URL'])


    def test_media_repack_only_replaces_url_and_dependent_manifests(self):
        import package_gateway as pkg
        data = pkg.snapshot()
        # The distribution can be regenerated only from the unpinned classroom master.
        if cloud.pinned_origin(data) != cloud.media_origin(""):
            self.assertRaises(ValueError,pkg.repin,data,"media.nexus-lab.org")
            return
        new = pkg.repin(data,"media.nexus-lab.org")
        self.assertEqual({k for k in data if new[k]!=data[k]},
                         {pkg.QA,pkg.ORIGIN,cloud.CLIENT_PIN,"classroom.py","Build-Media.py"})
        self.assertEqual(cloud.pinned_origin(new),"https://media.nexus-lab.org")
        self.assertIn(classroom.digest(new[pkg.QA]).encode(),new["classroom.py"])
        self.assertIn(classroom.digest(new["classroom.py"]).encode(),new["Build-Media.py"])
        self.assertRaises(ValueError,pkg.repin,new,"media.nexus-lab.org")
        self.assertRaises(ValueError,pkg.repin,data,"")
        self.assertRaises(ValueError,pkg.repin,data,"evil.com/route")
        self.assertRaises(ValueError,pkg.package,"media.nexus-lab.org",classroom.ROOT/"test.zip")

if __name__ == "__main__":
    unittest.main()
