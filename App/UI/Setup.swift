import SwiftUI
import VisionKit
import CsKit

/// Ersteinrichtung: Server, E-Mail und Passwort – oder einfach den QR-Code aus cs.ERP scannen.
struct Setup: View {
    @Environment(Repo.self) private var repo
    @State private var server = ""
    @State private var email = ""
    @State private var password = ""
    @State private var challenge = ""
    @State private var methods: [String] = []
    @State private var code = ""
    @State private var error = ""
    @State private var busy = false
    @State private var scanning = false

    private func attempt(_ block: @escaping @MainActor () async throws -> Void) {
        error = ""
        perform($busy) {
            do { try await block() } catch let e as ApiError {
                error = e.message
                if e.status == 410 { challenge = "" }
            } catch { self.error = error.localizedDescription }
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("Logo").resizable().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading) {
                        Text(AppIds.name).font(.largeTitle.bold())
                        Text("Mit Ihrem cs.ERP-Server verbinden").foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.clear)
            }
            if !error.isEmpty { Section { Notice(text: error, icon: "exclamationmark.triangle", color: .red) } }
            if challenge.isEmpty { signIn } else { secondFactor }
            // Reste einer früheren Verbindung (Server, Warteschlange) lassen sich hier vollständig entfernen
            if challenge.isEmpty && (!repo.store.server.isEmpty || !repo.outbox.isEmpty) {
                Section { ResetApp() }
            }
        }
        .onAppear {
            if server.isEmpty { server = repo.store.server.replacingOccurrences(of: "https://", with: "") }
            let reason = repo.store.signedOutReason
            if error.isEmpty && !reason.isEmpty { error = reason + (reason == Product.wrongAccount ? "" : " Bitte erneut anmelden.") }
        }
        .sheet(isPresented: $scanning) {
            Scanner { text in
                scanning = false
                switch QrPayload.parse(text) {
                case .pair(let url, let c):
                    server = url.replacingOccurrences(of: "https://", with: "")
                    attempt { _ = try await repo.signIn(server: url, path: "verbinden", body: ["code": .string(c)]) }
                case .invalid(let reason):
                    error = reason
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var signIn: some View {
        Section {
            BusyButton(title: "QR-Code scannen", icon: "qrcode.viewfinder", busy: busy) {
                error = ""
                if Scanner.available { scanning = true } else { error = "Die Kamera steht nicht zur Verfügung." }
            }
            .frame(maxWidth: .infinity)
        } footer: {
            Text(Product.pairHint)
        }
        Section("Oder anmelden") {
            TextField("Server, z. B. erp.firma.de", text: $server)
                .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("E-Mail-Adresse", text: $email)
                .textContentType(.username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("Passwort", text: $password).textContentType(.password)
            BusyButton(title: "Anmelden", icon: "lock", busy: busy) {
                guard let url = Api.normalizeServer(server) else { error = "Diese Serveradresse ist nicht gültig."; return }
                let body = json(("email", .string(email.trimmingCharacters(in: .whitespaces))), ("password", .string(password)))
                attempt {
                    let r = try await repo.signIn(server: url, path: "anmelden", body: body)
                    if r.str("status") == "2fa" {
                        server = url.replacingOccurrences(of: "https://", with: "")
                        methods = r["methods"].strings
                        challenge = r.str("challenge")
                    }
                    password = ""
                }
            }
            .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
        }
    }

    @ViewBuilder private var secondFactor: some View {
        let url = Api.normalizeServer(server) ?? ""
        Section {
            Text(methods == ["email"] ? "Wir haben Ihnen einen Code per E-Mail geschickt." : "Bitte den Code aus Ihrer Authenticator-App eingeben.")
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: code) { _, v in
                    let clean = String(v.filter { $0.isLetter || $0.isNumber }.prefix(12))
                    if clean != v { code = clean }
                }
            BusyButton(title: "Bestätigen", icon: "checkmark", busy: busy) {
                attempt {
                    _ = try await repo.signIn(server: url, path: "anmelden/code", body: json(("challenge", .string(challenge)), ("code", .string(code))))
                    challenge = ""
                }
            }
            .disabled(code.count < 6)
        } header: { Text("Bestätigung") }
        Section {
            if methods.contains("email") {
                Button("Code per E-Mail senden") {
                    attempt {
                        _ = try await Api(server: url, token: nil).call("POST", "/api/v1/app/anmelden/code-senden", body: ["challenge": .string(challenge)])
                        say("Code wurde gesendet.")
                    }
                }
            }
            Button("Zurück") { challenge = ""; code = ""; error = "" }
        }
    }
}

/// QR-Code mit der Kamera lesen (VisionKit, alles auf dem Gerät).
struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    @MainActor static var available: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(_ found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in items {
                if case .barcode(let b) = item, let text = b.payloadStringValue {
                    done = true
                    scanner.stopScanning()
                    found(text)
                    return
                }
            }
        }
    }
}
