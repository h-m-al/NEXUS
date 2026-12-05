//
//  NEXUSApp.swift
//  NEXUS
//
//  Created by hussain allaith on 27/11/2026.
//

import SwiftUI

@main
@MainActor
struct NEXUSApp: App {
    @State private var session = DemoSessionViewModel()
    @State private var reports = ModerationViewModel(repository: LocalModerationRepository())
    @State private var applications = CoachVerificationViewModel(repository: LocalCoachVerificationRepository())

    var body: some Scene {
        WindowGroup {
            ContentView(session: session, reports: reports, applications: applications)
        }
    }
}
