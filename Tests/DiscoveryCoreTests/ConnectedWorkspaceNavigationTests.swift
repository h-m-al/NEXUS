import Foundation
import Testing
@testable import NexusDiscoveryCore

struct ConnectedWorkspaceNavigationTests {
    @Test func coachingSheetIdentityUsesTheActionAndRecordRatherThanCalendarRevision() {
        func request(_ id: String, version: String) -> ConnectedBooking {
            ConnectedBooking(id: id, coachUID: "coach", playerUID: "player", slotID: "slot",
                startEpoch: 1_900_000_800, minutes: 30, focus: "Spacing", status: "requested",
                createdAt: "", version: version)
        }
        let first = request("a", version: "one")
        let refreshed = request("a", version: "two")
        let other = request("b", version: "one")
        let actions: [CoachingPanel] = [.details(first), .move(first), .decline(first),
            .offer(.init(id: "a", name: "Coach", game: "Rocket League"))]
        #expect(Set(actions.map(\.id)).count == actions.count)
        #expect(CoachingPanel.move(first).id == CoachingPanel.move(refreshed).id)
        #expect(CoachingPanel.details(first).id == CoachingPanel.details(refreshed).id)
        #expect(CoachingPanel.decline(first).id == CoachingPanel.decline(refreshed).id)
        #expect(CoachingPanel.details(first).id != CoachingPanel.details(other).id)
        // The original revision remains available for a conflict-checked write.
        var calendar = [first]
        let panel = CoachingPanel.decline(calendar[0])
        calendar = [other, refreshed]
        guard case let .decline(retained) = panel else { Issue.record("Changed operation"); return }
        #expect(retained.version == "one")
        #expect(retained.id == calendar[1].id)
        #expect(retained.version != calendar[1].version)
    }

    @Test func classroomSchemeRequiresIsolatedDebugSimulator() {
        let isolated = ["NexusAllowLocalEmulators": "EXPLICIT"]
        let optIn = ["NEXUS_CLASSROOM_EMULATOR": "YES"]
        #expect(launch(isolated) == .coursework)
        #expect(launch(isolated, environment: optIn) == .coursework)
        #expect(launch(isolated, environment: optIn, debug: false) == .unavailable)
        #expect(launch(isolated, environment: optIn, simulator: false) == .unavailable)
        #expect(launch(isolated, environment: optIn, rehearsal: false) == .unavailable)
        #expect(launch(isolated, environment: ["NEXUS_CLASSROOM_EMULATOR": "unknown"]) == .unavailable)
        #expect(launch(isolated, environment: ["NEXUS_FIREBASE_PROJECT_ID": "example-lab"]) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators":"EXPLICIT","NexusFirebaseProjectID":"partial"]) == .unavailable)
    }

    @Test func hostedLaunchRequiresTheApprovedGatewayAndExplicitRegionalDatabase() {
        let database = "https://example-lab-default-rtdb.europe-west1.firebasedatabase.app"
        let gateway = "https://media.example.org"
        let settings = ["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":"example-lab",
                        "NexusFirebaseWebAPIKey":"AIza" + String(repeating: "x", count: 35),
                        "NexusFirebaseDatabaseURL":database, "NexusHighlightMediaURL":gateway,
                        "NexusApprovedMediaURL":gateway]
        guard case .hosted(let app) = launch(settings, rehearsal: false) else {
            Issue.record("Expected a syntactically valid hosted configuration")
            return
        }
        #expect(WorkspaceLaunch.matchesHostedEndpoints(app, settings: settings))
        for (key,value) in [("NexusAllowLocalEmulators","YES"), ("NexusFirebaseDatabaseURL",""),
                            ("NexusFirebaseDatabaseURL",database.replacingOccurrences(of:"europe-west1", with:"us-east1")),
                            ("NexusHighlightMediaURL","https://other.example.org"),
                            ("NexusApprovedMediaURL",""), ("NexusCloudinaryCloud","private")] {
            var invalid = settings
            invalid[key] = value
            #expect(!WorkspaceLaunch.matchesHostedEndpoints(app, settings: invalid))
        }
        #expect(!WorkspaceLaunch.matchesHostedEndpoints(.emulator, settings: settings))
    }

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

    @Test func bareFullProjectRequiresExplicitEmulatorSchemeOrHostedSettings() {
        let local = ["NexusAllowLocalEmulators": "YES"]
        let optIn = ["NEXUS_CLASSROOM_EMULATOR": "YES"]
        #expect(launch([:], rehearsal: false) == .unavailable)
        #expect(launch([:], debug: false, rehearsal: false) == .unavailable)
        #expect(launch([:], simulator: false, rehearsal: false) == .unavailable)
        #expect(launch(local, rehearsal: false) == .unavailable)
        #expect(launch(local, environment: optIn, rehearsal: false) == .coursework)
        #expect(launch(local, environment: optIn, debug: false, rehearsal: false) == .unavailable)
        #expect(launch(local, environment: optIn, simulator: false, rehearsal: false) == .unavailable)
        #expect(launch(local, environment: optIn, rehearsal: true) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "NO"], environment: optIn, rehearsal: false) == .unavailable)
        #expect(launch(["NexusAllowLocalEmulators": "YES", "NexusFirebaseProjectID": "partial"],
                       environment: optIn, rehearsal: false) == .unavailable)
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
            #expect(select(["NexusAllowLocalEmulators":"NO", "NexusFirebaseProjectID":""]) == .unavailable)
            #expect(select(settings, ["NEXUS_CLASSROOM_EMULATOR": "YES"]) == .unavailable)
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

    @Test func onlyInlineDirectoryRetapsRequestAReturnWithoutChangingPages() {
        var player = FirebaseWorkspaceNavigation(account: .init(userID: "player"))
        player.select(.play)
        #expect(player.detailReturnRequest == 0)
        player.select(.play)
        #expect(player.detailReturnRequest == 1 && player.page == .squads)
        player.open(.lounge)
        player.select(.play)
        player.select(.coaching)
        #expect(player.detailReturnRequest == 1)
        player.select(.coaching)
        #expect(player.detailReturnRequest == 2 && player.page == .sessions)
        player.select(.play)
        #expect(player.page == .lounge && player.detailReturnRequest == 2)
        for page in [FirebaseWorkspacePage.report, .receipt, .coach, .profile, .messages, .highlights] {
            player.open(page)
            let tab = player.selected
            player.select(tab)
            #expect(player.page == page && player.detailReturnRequest == 2)
        }
        var coach = FirebaseWorkspaceNavigation(account: .init(userID: "coach", isCoach: true))
        coach.select(.coaching)
        #expect(coach.detailReturnRequest == 1 && coach.page == .sessions)
        var admin = FirebaseWorkspaceNavigation(account: .init(userID: "reviewer", isReviewer: true))
        admin.select(.reports)
        admin.select(.verify)
        admin.select(.verify)
        admin.select(.coaching)
        #expect(admin.page == .verify && admin.moderating && admin.detailReturnRequest == 0)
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
