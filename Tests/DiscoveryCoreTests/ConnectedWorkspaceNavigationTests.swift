import Testing
@testable import NexusDiscoveryCore

struct ConnectedWorkspaceNavigationTests {
    private func launch(_ settings: [String: Any], environment: [String: String] = [:],
                        simulator: Bool = true, debug: Bool = true, rehearsal: Bool = true) -> WorkspaceLaunch {
        WorkspaceLaunch.select(simulator: simulator, debug: debug, rehearsal: rehearsal,
                               settings: settings, environment: environment)
    }

    @Test func bothPrivateSimulatorModesRequireLocalOnlySettings() {
        for value in ["NO", "YES"] {
            let clean = ["NexusAllowLocalEmulators": value, "NexusFirebaseProjectID": "",
                         "NexusFirebaseWebAPIKey": "", "NexusHighlightMediaURL": "",
                         "NexusCloudinaryCloud": "", "NexusFirebaseDatabaseURL": ""]
            #expect(launch(clean, environment: ["NEXUS_DEMO_TEST_RUN": "fixture"]) == .coursework)
            #expect(launch(clean, simulator: false) == .unavailable)
            for key in clean.keys where key != "NexusAllowLocalEmulators" {
                var contaminated = clean
                contaminated[key] = "unexpected"
                #expect(launch(contaminated) == .unavailable)
            }
            for key in ["NEXUS_FIREBASE_PROJECT_ID","NEXUS_FIREBASE_WEB_API_KEY","NEXUS_FIREBASE_DATABASE_URL",
                        "NEXUS_CLOUDINARY_CLOUD","NEXUS_HIGHLIGHT_MEDIA_URL"] {
                #expect(launch(clean, environment: [key: "unexpected"]) == .unavailable)
            }
        }
        #expect(launch([:]) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "MAYBE"]) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "NO", "NexusFirebaseProjectID": 1]) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "YES"], debug: false) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "YES"], environment: ["NEXUS_FIREBASE_PROJECT_ID":""]) == .unavailable)
    }

    @Test func courseworkSimulatorsAndDebugDevicesKeepTheOriginalEntry() {
        #expect(launch([:], rehearsal: false) == .coursework)
        #expect(launch([:], debug: false, rehearsal: false) == .coursework)
        #expect(launch([:], simulator: false, rehearsal: false) == .coursework)
    }

    @Test func configuredSimulatorAndDebugDeviceBypassSavedDemoAndRejectOverrides() {
        let project = "studio-fixture"
        let settings = ["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":project,
                        "NexusFirebaseWebAPIKey":String(repeating:"x", count:35),
                        "NexusFirebaseDatabaseURL":"https://studio-fixture-default-rtdb.europe-west1.firebasedatabase.app"]
        for (simulator, debug) in [(true,true), (true,false), (false,true)] {
            func select(_ bundle: [String:String], _ shell: [String:String] = [:]) -> WorkspaceLaunch {
                launch(bundle, environment: shell, simulator: simulator, debug: debug, rehearsal: false)
            }
            guard case .hosted(let config) = select(settings) else {
                Issue.record("Configured development build must enter the Firebase account flow")
                return
            }
            #expect(config.projectID == project && !config.isEmulator)
            #expect(config.databaseOrigin.absoluteString == settings["NexusFirebaseDatabaseURL"])
            #expect(select(settings, ["NEXUS_FIREBASE_PROJECT_ID":"another-project"]) == .unavailable)
            #expect(select(settings, ["NEXUS_HIGHLIGHT_MEDIA_URL":"https://other.example.org"]) == .unavailable)
            var partial = settings
            partial["NexusFirebaseWebAPIKey"] = ""
            #expect(select(partial) == .unavailable)
            var mixed = settings
            mixed["NexusAllowLocalEmulators"] = "YES"
            #expect(select(mixed) == .unavailable)
            #expect(select(["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":""]) == .coursework)
        }
        #expect(launch(settings, rehearsal: true) == .unavailable)
    }

    @Test func analyticsRequiresMatchingHostedConfigurationEvenWithAValidBundleID() {
        var settings = ["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":"studio-fixture",
                        "NexusFirebaseWebAPIKey":String(repeating:"x",count:30)]
        func allowed(_ id: String?, env: [String:String] = [:]) -> Bool {
            WorkspaceLaunch.permitsAnalytics(projectID: id, settings: settings, environment: env)
        }
        #expect(allowed("studio-fixture"))
        #expect(!allowed(nil) && !allowed("unrelated-project"))
        #expect(!allowed("studio-fixture", env: ["NEXUS_FIREBASE_PROJECT_ID": "override"]))
        settings["NexusAllowLocalEmulators"] = "YES"
        #expect(!allowed("studio-fixture"))
        settings.removeAll()
        #expect(!allowed("studio-fixture"))
    }

    @Test func deviceReleaseNeverFallsBackToTheDemoOrAnEmulator() {
        func device(_ settings: [String: String], env: [String: String] = [:]) -> WorkspaceLaunch {
            launch(settings, environment: env, simulator: false, debug: false, rehearsal: false)
        }
        let clean = ["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":"studio-fixture",
                     "NexusFirebaseWebAPIKey":String(repeating:"x",count:30)]
        #expect(device([:]) == .unavailable)
        #expect(device(["NexusAllowLocalEmulators":"NO"]) == .unavailable)
        #expect(device(clean, env:["NEXUS_FIREBASE_WEB_API_KEY":"override"]) == .unavailable)
        for (name,value) in [("NexusFirebaseProjectID","demo-nexus"),("NexusAllowLocalEmulators","YES"),
                             ("NexusFirebaseWebAPIKey",""),("NexusFirebaseDatabaseURL","http://127.0.0.1:9000"),
                             ("NexusHighlightMediaURL","http://example.test/upload")] {
            var invalid = clean
            invalid[name] = value
            #expect(device(invalid) == .unavailable)
        }
        guard case .hosted(let app) = device(clean) else {
            Issue.record("A complete bundled project should use the hosted entry")
            return
        }
        #expect(!app.isEmulator && app.projectID == "studio-fixture")
        #expect(app.highlightMediaBaseURL.absoluteString == "https://us-central1-studio-fixture.cloudfunctions.net/highlightMedia")
        var custom = clean
        custom["NexusHighlightMediaURL"] = "https://example.test/media"
        guard case .hosted(let override) = device(custom) else {
            Issue.record("A valid bundled HTTPS media service must still be selectable")
            return
        }
        #expect(override.highlightMediaBaseURL.absoluteString == custom["NexusHighlightMediaURL"])
    }

    @Test func normalAccountsKeepTheirFiveTabsAndDistinctStartingScreens() {
        let player = FirebaseWorkspaceNavigation(account: .init(userID: "player"))
        let coach = FirebaseWorkspaceNavigation(account: .init(userID: "coach", isCoach: true))
        #expect(player.tabs == [.reels, .play, .coaching, .inbox, .profile])
        #expect(coach.tabs == player.tabs)
        #expect(player.page == .highlights)
        #expect(coach.page == .sessions)
        #expect(!coach.pages(in: .profile).contains(.coach))
        #expect(player.pages(in: .profile).contains(.coach))
        var routes = player
        routes.open(.review)
        routes.select(.verify)
        routes.switchWorkspace()
        #expect(routes.selected == .reels && !routes.moderating)
    }

    @Test func clipRoomPeerAndReceiptHandoffsSelectTheirTabs() {
        var routes = FirebaseWorkspaceNavigation(account: .init(userID: "player"))
        for (page, tab) in [(FirebaseWorkspacePage.report, FirebaseWorkspaceTab.profile),
                            (.receipt, .profile), (.lounge, .play), (.messages, .inbox)] {
            routes.open(page)
            #expect(routes.selected == tab && routes.page == page)
        }
        routes.select(.play)
        #expect(routes.page == .lounge)
        let next = FirebaseWorkspaceNavigation(account: .init(userID: "another"))
        #expect(next.page == .highlights)
        #expect(next.account.userID != routes.account.userID)
    }

    @Test func moderatorCanReviewBothQueuesAndUseOrdinaryAccountTools() {
        var routes = FirebaseWorkspaceNavigation(account: .init(userID: "moderator", isReviewer: true))
        #expect(routes.tabs == [.reports, .verify, .profile])
        #expect(routes.page == .review)
        routes.select(.verify)
        #expect(routes.page == .verify)
        routes.open(.gamer)
        routes.open(.messages)
        #expect(routes.selected == .inbox && !routes.moderating)
        routes.switchWorkspace()
        #expect(routes.page == .review && routes.moderating)
    }
}
