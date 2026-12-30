import SwiftUI

@MainActor
struct ReportHighlightPreview: View {
    let highlight: GamingHighlight
    @Environment(\.scenePhase) private var scenePhase
    @State private var muted = true

    var body: some View {
        Section {
            StudioHeading(symbol: "film", eyebrow: highlight.game, title: highlight.title, detail: "Catalog reference")
            TacticalClipView(assetID: highlight.id, title: highlight.title, active: scenePhase == .active,
                             selected: true, muted: $muted, activate: {}, bundledPlaybackOnly: true)
        } header: {
            Text("Referenced highlight")
        } footer: {
            Text("This is the bundled catalog clip for the item ID. The reporter’s account of the incident appears separately.")
        }
    }
}
