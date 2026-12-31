import SwiftUI
import LocalAuthentication

/// App-Sperre: Face ID / Touch ID oder Gerätecode (LocalAuthentication). Eine Minute im Hintergrund bleibt sie offen.
@MainActor @Observable
final class AppLock {
    static let shared = AppLock()
    static let grace: TimeInterval = 60

    var locked = UserDefaults.standard.bool(forKey: "appLock")
    private var hiddenAt: Date?

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "appLock") }
        set { UserDefaults.standard.set(newValue, forKey: "appLock") }
    }

    static var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    func background() { if !locked { hiddenAt = Date() } }

    func foreground() {
        if enabled, let h = hiddenAt, Date().timeIntervalSince(h) > Self.grace { locked = true }
        hiddenAt = nil
    }

    /// Fragt Face ID / Touch ID bzw. den Gerätecode ab.
    static func authenticate(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    func unlock() async {
        if await Self.authenticate("\(AppIds.name) entsperren") { locked = false }
    }
}

struct LockView: View {
    @State private var lock = AppLock.shared

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 48)).foregroundStyle(Color.accentColor)
            Text("\(AppIds.name) ist gesperrt").font(.title2.weight(.semibold))
            Muted("Mit Face ID, Touch ID oder dem Gerätecode entsperren.")
            Button { Task { await lock.unlock() } } label: { Label("Entsperren", systemImage: "faceid") }
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .task { await lock.unlock() }
    }
}

struct LockSettings: View {
    @State private var on = AppLock.shared.enabled

    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { want in
            Task {
                guard want else {
                    if await AppLock.authenticate("App-Sperre ausschalten") { AppLock.shared.enabled = false; on = false }
                    return
                }
                guard AppLock.available else { say("Bitte zuerst in den iOS-Einstellungen einen Code bzw. Face ID einrichten."); return }
                if await AppLock.authenticate("App-Sperre einschalten") { AppLock.shared.enabled = true; on = true; say("App-Sperre ist eingeschaltet.") }
            }
        })) {
            VStack(alignment: .leading) {
                Text("Beim Öffnen entsperren")
                Muted("Face ID, Touch ID oder Gerätecode; eine Minute nach dem Wechsel in eine andere App wieder gesperrt")
            }
        }
    }
}
