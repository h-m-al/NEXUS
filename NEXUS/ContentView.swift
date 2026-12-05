//
//  ContentView.swift
//  NEXUS
//
//  Original starter created by hussain allaith on 27/11/2026.
//  Sprint 1: entry point for the isolated moderation demo.
//

import SwiftUI

struct ContentView: View {
    // @State keeps one view-model instance as SwiftUI redraws the interface.
    @State private var moderation = ModerationViewModel(
        repository: LocalModerationRepository()
    )

    var body: some View {
        ModerationQueueView(viewModel: moderation)
    }
}

#Preview {
    ContentView()
}
