import AVFAudio
import Foundation
import SwiftUI
import WebKit

/// Loads only the bundled voice client. Firebase credentials never enter the web view.
@MainActor
struct LoungeVoiceView: UIViewRepresentable {
    @Environment(\.colorScheme) private var appearance
    @ScaledMetric(relativeTo: .body) var bodySize: CGFloat = 17
    let account: FirebaseIdentityService
    let room: String
    let displayTitle: String?
    let peer: String
    let label: String
    let muteRequest: Int
    let minimized: Bool
    let sending: Bool
    let onState: (StudioCallState, Int) -> Void
    let onFailure: () -> Void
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
        web.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        if let page = context.coordinator.page {
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            web.loadHTMLString("<p>The lounge voice file is missing from this build.</p>", baseURL: nil)
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        web.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
        context.coordinator.setTextSize(bodySize, on: web)
        context.coordinator.muteIfNeeded(muteRequest, in: web)
        context.coordinator.setMinimized(minimized, sending: sending, in: web)
    }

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
        private var bodyPoints = 17
        private var lastMute = 0
        private var docked = false

        func setMinimized(_ value: Bool, sending: Bool, in web: WKWebView) {
            guard !stopped, value != docked else { return }
            docked = value
            // A docked client may keep a confirmed live microphone. An input
            // request still waiting for approval may never start in the dock.
            let script = value ? (sending ? "window.nexusDock(true,true)" : "window.nexusDock(true,false)")
                               : "window.nexusDock(false,false)"
            sendControl(script, in: web)
        }

        func muteIfNeeded(_ request: Int, in web: WKWebView) {
            guard request > lastMute, !stopped else { return }
            lastMute = request
            sendControl("window.nexusQuickMute()", in: web)
        }

        private func sendControl(_ script: String, in web: WKWebView) {
            guard let page, web.url?.standardizedFileURL == page else {
                failClosed(web)
                return
            }
            // Constant invocation only. Never interpolate identifiers, tokens or handles.
            web.evaluateJavaScript(script) { [weak self, weak web] result, error in
                guard let self, let web, !self.stopped else { return }
                if error != nil || (result as? Bool) != true { self.failClosed(web) }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failClosed(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failClosed(webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failClosed(webView)
        }

        private func failClosed(_ web: WKWebView) {
            guard !stopped else { return }
            stop()
            web.setMicrophoneCaptureState(.none, completionHandler: nil)
            view.onFailure()
        }

        // A preference change must not reload WebKit or disconnect an active call.
        func setTextSize(_ size: CGFloat, on web: WKWebView) {
            let points = Int(size.rounded())
            guard points != bodyPoints else { return }
            bodyPoints = points
            if !web.isLoading { applyTextSize(on: web) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyTextSize(on: webView)
        }

        private func applyTextSize(on web: WKWebView) {
            guard !stopped, let page, web.url?.standardizedFileURL == page else { return }
            web.evaluateJavaScript("document.documentElement.style.fontSize = '\(bodyPoints)px'", completionHandler: nil)
        }

        init(_ view: LoungeVoiceView) {
            self.view = view
            owner = view.account.identity?.userID
        }

        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                     initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
            guard !stopped, !docked, type == .microphone, let page, let owner, frame.isMainFrame,
                  frame.request.url?.standardizedFileURL == page,
                  webView.url?.standardizedFileURL == page,
                  view.account.identity?.userID == owner else { return .deny }
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard allowed, !stopped, !docked, webView.url?.standardizedFileURL == page,
                  view.account.identity?.userID == owner else { return .deny }
            return .grant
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
                    guard !stopped, view.account.identity?.userID == owner else { throw CancellationError() }
                    switch op {
                    case "setup":
                        replyHandler(["room": view.displayTitle ?? view.room, "label": view.label,
                                      "offerer": (owner ?? "") < view.peer, "nativeControl": true], nil)
                    case "audioState":
                        guard let raw = args["state"] as? String, let state = StudioCallState(rawValue: raw),
                              let revision = args["revision"] as? Int, revision > 0 else { throw CaseServiceIssue.invalidResponse }
                        view.onState(state, revision)
                        replyHandler(true, nil)
                    case "read":
                        let state = try await lounge.voiceSignal(room: view.room, peer: view.peer)
                        guard !stopped, view.account.identity?.userID == owner else { throw CancellationError() }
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
                        if !stopped, view.account.identity?.userID == owner { view.onLeave() }
                    default: throw CaseServiceIssue.invalidResponse
                    }
                } catch CaseServiceIssue.denied where op == "read" || op == "write" {
                    replyHandler(nil, "Voice ended. Both players must still have access to this room.")
                } catch {
                    // A transport error can include a token-bearing RTDB URL.
                    // No underlying errors or request details cross into WebKit.
                    replyHandler(nil, "Voice could not verify the room. Reconnect from the lounge.")
                }
            }
        }

        private func retire(_ id: String) async {
            guard view.account.identity?.userID == owner else { return }
            _ = try? await lounge.voiceSignal(room: view.room, peer: view.peer, writing: ["session": id, "state": "ended"])
        }

        func stop() {
            guard !stopped else { return }
            stopped = true
            if let session { Task { await retire(session) } }
        }
    }
}
