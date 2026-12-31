import Foundation
@preconcurrency import WatchConnectivity
import CsKit

/**
 Verbindung zur Apple Watch. Die Uhr verbindet sich mit einem Einmal-Code von hier selbst mit cs.ERP (eigenes Token, eigenes
 Gerät) und arbeitet dann ohne iPhone. Zusätzlich bekommt sie eine Übersicht der Termine (`WatchSnapshot`, kein Token) und kann
 Ein-/Auschecken hierher schicken, wenn sie selbst kein Netz hat; gebucht wird dann über die Warteschlange des iPhones.
 */
@MainActor
enum WatchLink {
    private static let delegate = WatchDelegate()
    private static var pending: Task<Void, Never>?

    static func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = delegate
        WCSession.default.activate()
    }

    /// Nach Änderungen den neuen Stand an die Uhr geben (gebündelt).
    static func changed() {
        guard WCSession.isSupported() else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            publish(snapshot())
        }
    }

    private static func publish(_ s: WatchSnapshot) {
        let w = WCSession.default
        guard w.activationState == .activated, w.isPaired, w.isWatchAppInstalled else { return }
        try? w.updateApplicationContext(["snapshot": s.json.data()])
    }

    static func snapshot() -> WatchSnapshot {
        let repo = Repo.shared
        guard let s = repo.session else { return .signedOut }
        return Product.watchSnapshot(s, pending: repo.outbox.filter { $0.error == nil }.count)
    }

    /// Anfrage der Uhr ausführen.
    static func handle(_ r: WatchRequest) async -> WatchReply {
        let repo = Repo.shared
        guard let s = repo.session else { return WatchReply(ok: false, text: "Die App auf dem iPhone ist nicht verbunden.", snapshot: .signedOut) }
        var reply = WatchReply(ok: true)
        if r.action == .pair {
            // Nur einen Einmal-Code weitergeben; die Uhr löst ihn selbst ein und bekommt ein eigenes Token
            do {
                let d = try await repo.direct("POST", "/api/v1/app/koppeln")["data"]
                return WatchReply(ok: true, server: d.str("server").isEmpty ? repo.store.server : d.str("server"), code: d.str("code"),
                                  kind: s.customer ? "customer" : "staff")
            } catch {
                return WatchReply(ok: false, text: error.localizedDescription)
            }
        }
        if r.action == .refresh {
            do { _ = try await repo.fetch(Product.watchPath) } catch { reply = WatchReply(ok: false, text: error.localizedDescription) }
        } else {
            reply = await Product.watchAction(r, s)
        }
        let now = snapshot()
        publish(now)
        reply.snapshot = now
        return reply
    }
}

private final class WatchDelegate: NSObject, WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchLink.changed() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) { session.activate() }      // Uhr gewechselt

    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in WatchLink.changed() }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let request = WatchRequest(message: message)
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in reply(await WatchLink.handle(request).message) }
    }
}
