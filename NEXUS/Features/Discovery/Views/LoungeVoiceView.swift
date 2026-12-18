import AVFAudio
import Foundation
import SwiftUI
import WebKit

/// Loads only the bundled voice client. Firebase credentials never enter the web view.
@MainActor
struct LoungeVoiceView: UIViewRepresentable {
    let account: FirebaseIdentityService
    let room: String
    let displayTitle: String?
    let peer: String
    let label: String
    let onSuspension: (Date) -> Void
    let onLeave: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "loungeVoice")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        if let page = context.coordinator.page {
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            web.loadHTMLString("<p>The lounge voice file is missing from this build.</p>", baseURL: nil)
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "loungeVoice", contentWorld: .page)
        web.setMicrophoneCaptureState(.none, completionHandler: nil)
        web.uiDelegate = nil
        web.navigationDelegate = nil
        web.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
        let page = Bundle.main.url(forResource: "lounge-voice", withExtension: "html")?.standardizedFileURL
        private let view: LoungeVoiceView
        private let owner: String?
        private var lounge: FirebaseLoungeService { FirebaseLoungeService(account: view.account) }
        private var session: String?
        private var stopped = false

        init(_ view: LoungeVoiceView) {
            self.view = view
            owner = view.account.identity?.userID
        }

        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                     initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
            guard !stopped, type == .microphone, let page, frame.isMainFrame,
                  frame.request.url?.standardizedFileURL == page, view.account.identity?.userID == owner else { return .deny }
            let allowed = await AVAudioApplication.requestRecordPermission()
            return allowed && !stopped ? .grant : .deny
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            let allowed = (url?.isFileURL == true && url?.standardizedFileURL == page) || url?.absoluteString == "about:blank"
            decisionHandler(allowed ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard !stopped, let page, message.frameInfo.isMainFrame,
                  message.frameInfo.request.url?.standardizedFileURL == page,
                  owner != nil, view.account.identity?.userID == owner,
                  let args = message.body as? [String: Any], let op = args["op"] as? String else {
                replyHandler(nil, "Room access ended."); return
            }
            Task {
                do {
                    guard !stopped else { throw CancellationError() }
                    switch op {
                    case "setup":
                        replyHandler(["room": view.displayTitle ?? view.room, "label": view.label, "offerer": (owner ?? "") < view.peer], nil)
                    case "read":
                        let state = try await lounge.voiceSignal(room: view.room, peer: view.peer)
                        replyHandler(state, nil)
                    case "write":
                        guard let packet = args["packet"] as? [String: Any], let id = packet["session"] as? String,
                              UUID(uuidString: id) != nil, session == nil || session == id else { throw CaseServiceIssue.denied }
                        session = id
                        _ = try await lounge.voiceSignal(room: view.room, peer: view.peer, writing: packet)
                        if stopped { await retire(id) }
                        replyHandler(true, nil)
                    case "suspensionEnd":
                        guard let owner else { throw IdentityIssue.signInAgain }
                        if let end = try await view.account.activeLoungeSuspensionEnd(for: owner) {
                            guard !stopped else { throw CancellationError() }
                            view.onSuspension(end)
                            replyHandler(end.timeIntervalSince1970 * 1000, nil)
                        } else { replyHandler(NSNull(), nil) }
                    case "leave":
                        try await lounge.setJoined(false, room: view.room)
                        replyHandler(true, nil)
                        view.onLeave()
                    default: throw CaseServiceIssue.invalidResponse
                    }
                } catch CaseServiceIssue.denied where op == "read" || op == "write" {
                    replyHandler(nil, "Voice ended. Both players must still have access to this room.")
                } catch { replyHandler(nil, error.localizedDescription) }
            }
        }

        private func retire(_ id: String) async {
            guard view.account.identity?.userID == owner else { return }
            _ = try? await lounge.voiceSignal(room: view.room, peer: view.peer, writing: ["session": id, "state": "ended"])
        }

        func stop() {
            stopped = true
            if let session { Task { await retire(session) } }
        }
    }
}
