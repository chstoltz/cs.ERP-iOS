import AVFoundation
import CallKit
import Observation
import PushKit
import SwiftUI
import linphonesw
import CsKit

/**
 Telefonieren mit der eigenen Nebenstelle. cs.ERP vergibt den Zugang; Anmeldung und Ton (SRTP) laufen über HTTPS zur Telefonvermittlung in cs.ERP (Tunnel).
 Zwei Gespräche zugleich gehen (Anklopfen, Rückfrage, Konferenz); weitere Anrufe bekommen „besetzt“.
 Angemeldet ist die App nur, solange sie offen ist, ein Anruf sie weckt (PushKit) oder ein Gespräch läuft. Anrufe zeigt iOS selbst an (CallKit).
 */
@MainActor @Observable
final class Phone: NSObject {
    static let shared = Phone()

    enum Line { case off, connecting, ready, failed }
    enum Phase { case ringing, calling, active, held }
    enum Transfer { case none, running, failed }
    struct Talk: Equatable, Identifiable {
        let id: UUID
        var phase: Phase
        let incoming: Bool
        var number: String
        var name = ""
        var url = ""
        var since: Date?
        var muted = false
        var speaker = false
        var conference = false
        var transfer = Transfer.none
        var recording: Date?                                                    // Beginn der laufenden Aufnahme
        var recordingBusy = false
        var talking: Bool { phase == .active || phase == .held }
        var title: String { !name.isEmpty ? name : number.isEmpty ? "Rufnummer unterdrückt" : number }
    }

    private(set) var line = Line.off
    private(set) var trouble = ""                                              // warum keine Verbindung zustande kommt
    /// Alle Anrufe, der älteste zuerst
    private(set) var talks: [Talk] = []
    /// Der wichtigste: das laufende Gespräch, sonst ein gehaltenes, sonst ein klingelnder Anruf (den zeigt iOS)
    var talk: Talk? { talks.first { $0.phase == .active || $0.phase == .calling } ?? talks.first(where: \.talking) ?? talks.first }
    var shown = false                                                           // Gesprächsansicht in der App

    @ObservationIgnored private var core: Core?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var tunnel: Tunnel?
    /// Was zu einem Anruf gehört, aber nicht angezeigt wird
    private final class Slot {
        let id: UUID
        var call: Call?
        var answered = false                                                    // angenommen, bevor der Anruf hier ankam
        var target: String?                                                     // wird gewählt, sobald die Leitung steht und
        var started = false                                                     // CallKit den Anruf freigegeben hat
        var open = false                                                        // Eintrag der Kund:in nach dem Annehmen noch öffnen
        init(_ id: UUID) { self.id = id }
    }
    @ObservationIgnored private var slots: [Slot] = []
    private static let most = 2                                                 // Gespräche zugleich an diesem Gerät
    @ObservationIgnored private var delegate: CoreDelegateStub?
    @ObservationIgnored private var used = ""
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var registry: PKPushRegistry?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private lazy var provider: CXProvider = {
        let c = CXProviderConfiguration()
        c.supportsVideo = false
        c.maximumCallGroups = Phone.most
        c.maximumCallsPerCallGroup = Phone.most
        c.supportedHandleTypes = [.phoneNumber, .generic]
        c.includesCallsInRecents = true
        let p = CXProvider(configuration: c)
        p.setDelegate(self, queue: .main)
        return p
    }()
    @ObservationIgnored private let controller = CXCallController(queue: .main)

    static var on: Bool { UserDefaults.standard.bool(forKey: "phone") && Repo.shared.signedIn }
    private static let access = "telefon"

    private var stored: JSON? {
        get { Keychain.read(service: AppIds.bundle, account: Self.access).flatMap { try? JSON(parsing: Data($0.utf8)) } }
        set {
            if let v = newValue { Keychain.write(String(decoding: v.data(), as: UTF8.self), service: AppIds.bundle, account: Self.access) } else { Keychain.delete(service: AppIds.bundle, account: Self.access) }
        }
    }
    var number: String { stored?.str("extension") ?? "" }

    // MARK: Ein- und ausschalten

    /// Beim Start der App: iOS liefert den Weckruf nur aus, wenn die Anmeldung dafür sofort wieder steht.
    func launch() {
        if observers.isEmpty {
            let nc = NotificationCenter.default
            observers = [
                nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Phone.shared.visible(true) } },
                nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Phone.shared.visible(false) } },
            ]
        }
        guard Self.on else { return }
        listen()
    }

    func enable() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw ApiError(422, "Bitte in den iOS-Einstellungen das Mikrofon für cs.ERP MA erlauben.") }
        let a = try await fetch()
        guard a.bool("enabled") else { throw ApiError(422, a.str("reason").isEmpty ? "Telefonieren ist nicht freigegeben." : a.str("reason")) }
        UserDefaults.standard.set(true, forKey: "phone")
        listen()
        refresh()
    }

    func disable() async {
        forget()
        _ = try? await Repo.shared.direct("DELETE", "/api/v1/app/telefon")
    }

    /// Abgemeldet: ohne Anfrage an den Server, der den Zugang mit dem Gerät löscht.
    func forget() {
        UserDefaults.standard.removeObject(forKey: "phone")
        stored = nil
        registry?.desiredPushTypes = []
        registry = nil
        talks.forEach { hangUp($0.id) }
        release()
    }

    private func fetch() async throws -> JSON {
        let a = try await Repo.shared.direct("POST", "/api/v1/app/telefon", body: ["art": "mobil", "tunnel": true])["data"]
        if a.bool("enabled") {
            guard !a.str("tunnel").isEmpty else { throw ApiError(422, "Zum Telefonieren bitte zuerst cs.ERP aktualisieren.") }
            stored = a
        }
        return a
    }

    private func listen() {
        guard registry == nil else { return }
        let r = PKPushRegistry(queue: .main)
        r.delegate = self
        r.desiredPushTypes = [.voIP]
        registry = r
    }

    private func visible(_ now: Bool) {
        visible = now
        guard Self.on else { return }
        if now {
            refresh()
            record()
            Task {
                guard let a = try? await fetch() else { return }
                if a.bool("enabled") { refresh() } else { release() }
            }
        } else { rest() }
    }

    // MARK: Anrufe

    private func slot(_ id: UUID?) -> Slot? { slots.first { $0.id == (id ?? talk?.id) } }
    private func slot(_ c: Call) -> Slot? { slots.first { $0.call?.getCobject == c.getCobject } }
    private func info(_ id: UUID) -> Talk? { talks.first { $0.id == id } }
    private func change(_ id: UUID, _ f: (inout Talk) -> Void) { if let i = talks.firstIndex(where: { $0.id == id }) { f(&talks[i]) } }
    private var active: [Talk] { talks.filter(\.talking) }

    @discardableResult private func add(_ t: Talk) -> Slot {
        let s = Slot(t.id)
        slots.append(s); talks.append(t)
        return s
    }

    /// Während eines Gesprächs: Rückfrage, das laufende wird gehalten.
    func dial(_ raw: String, name: String = "") {
        guard talks.count < Self.most, talks.allSatisfy(\.talking) else { return }
        let running = active.filter { $0.phase == .active }
        let s = add(Talk(id: UUID(), phase: .calling, incoming: false, number: raw, name: name))
        shown = true
        Task {
            let (to, found, url) = await resolve(raw)
            guard info(s.id) != nil else { return }
            change(s.id) { if $0.name.isEmpty { $0.name = found }; $0.url = url }
            s.target = to
            let start = CXStartCallAction(call: s.id, handle: CXHandle(type: .phoneNumber, value: raw))
            let title = info(s.id)?.name ?? ""
            start.contactIdentifier = title.isEmpty ? nil : title
            let t = CXTransaction()
            running.forEach { t.addAction(CXSetHeldCallAction(call: $0.id, onHold: true)) }
            t.addAction(start)
            do { try await controller.request(t) } catch { finish(s.id, "iOS lässt gerade keinen Anruf zu.") }
        }
        give(up: s.id)
    }

    /// Amtsholung wie am Telefon, dazu Name und Eintrag. Ohne Antwort die Nummer, wie sie dasteht
    private func resolve(_ raw: String) async -> (String, String, String) {
        let d = await look(raw), to = d?.str("dial") ?? ""
        return (to.isEmpty ? raw.replacingOccurrences(of: "+", with: "00").filter { "0123456789*#".contains($0) } : to, d?.str("name") ?? "", d?.str("url") ?? "")
    }

    func hangUp(_ id: UUID? = nil) {
        guard let t = slot(id) else { return }
        controller.request(CXTransaction(action: CXEndCallAction(call: t.id))) { error in
            guard error != nil else { return }
            Task { @MainActor in Phone.shared.end(t.id) }                      // CallKit kennt den Anruf nicht (mehr)
        }
    }

    func mute(_ on: Bool) { request { CXSetMutedCallAction(call: $0, muted: on) } }
    func tone(_ key: String) { request { CXPlayDTMFCallAction(call: $0, digits: key, type: .singleTone) } }
    func speaker(_ on: Bool) {
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
        talks.forEach { t in change(t.id) { $0.speaker = on } }
    }

    /// Fortsetzen hält ein anderes laufendes Gespräch: Wechseln zwischen zweien
    func hold(_ on: Bool, _ id: UUID? = nil) {
        guard let s = slot(id) else { return }
        let t = CXTransaction()
        if !on { active.filter { $0.id != s.id && $0.phase == .active && !$0.conference }.forEach { t.addAction(CXSetHeldCallAction(call: $0.id, onHold: true)) } }
        t.addAction(CXSetHeldCallAction(call: s.id, onHold: on))
        controller.request(t) { _ in }
    }

    /// Darf aufgenommen werden (Einstellung in cs.ERP)?
    static func mayTape() async -> Bool { (try? await Repo.shared.direct("GET", "/api/v1/telefon/apparat")["data"].bool("recording")) == true }

    /// Aufgezeichnet wird in der Telefonvermittlung von cs.ERP. Einschalten nur, nachdem die Person am Gerät die Einwilligung aller bestätigt hat.
    func tape(_ id: UUID, _ on: Bool) {
        guard let s = slot(id), let call = s.call?.callLog?.callId, info(id)?.recordingBusy == false else { return }
        change(id) { $0.recordingBusy = true }
        Task {
            do {
                _ = try await Repo.shared.direct("POST", "/api/v1/telefon/aufnahme", body: ["call": .string(call), "on": .bool(on), "consent": .bool(on)])
                change(id) { $0.recording = on ? Date() : nil }
            } catch { say(error.localizedDescription) }
            change(id) { $0.recordingBusy = false }
        }
    }

    /// Ohne Rückfrage an diese Nummer weitergeben
    func transfer(_ raw: String) {
        guard let s = slot(nil) else { return }
        change(s.id) { $0.transfer = .running }
        Task {
            let (to, _, _) = await resolve(raw)
            do {
                guard let c = s.call, let host = stored?.str("host") else { throw ApiError(0, "") }
                try c.transferTo(referTo: Factory.Instance.createAddress(addr: Self.sip(to, host)))
            } catch { change(s.id) { $0.transfer = .failed } }
        }
    }

    /// Rückfrage beendet: Die beiden Gegenüber sprechen miteinander.
    func joinOthers() {
        let both = active.compactMap { slot($0.id) }
        guard both.count == 2, let a = both[0].call, let b = both[1].call else { return }
        leaveRoom()
        change(both[0].id) { $0.transfer = .running }
        do { try a.transferToAnother(dest: b) } catch { change(both[0].id) { $0.transfer = .failed } }
    }

    func conference(_ on: Bool) {
        let t = active
        guard t.count == 2 else { return }
        controller.request(CXTransaction(action: CXSetGroupCallAction(call: t[1].id, callUUIDToGroupWith: on ? t[0].id : nil))) { error in
            if error != nil { Task { @MainActor in say("iOS lässt gerade keine Konferenz zu.") } }
        }
    }

    private func join() {
        guard let k = core, active.count == 2 else { return }
        let quiet = active.contains(where: \.muted)
        for t in active { if let c = slot(t.id)?.call { try? k.addToConference(call: c) } }
        muted(quiet)
        rooms()
    }

    private func leaveRoom() {
        for t in active { if let c = slot(t.id)?.call, c.conference != nil { try? core?.removeFromConference(call: c) } }
        rooms()
    }

    /// Wer gerade in der Konferenz ist; nach dem Auflegen eines Teilnehmers bleibt ein gewöhnliches Gespräch
    private func rooms() { for s in slots { change(s.id) { $0.conference = s.call?.conference != nil } } }

    /// In der Konferenz gilt „Stumm“ für alle.
    private func muted(_ on: Bool, _ id: UUID? = nil) {
        guard let s = slot(id) else { return }
        let room = s.call?.conference
        room?.microphoneMuted = on
        for t in room != nil ? active : talks.filter({ $0.id == s.id }) { slot(t.id)?.call?.microphoneMuted = on; change(t.id) { $0.muted = on } }
    }

    private func request(_ make: (UUID) -> CXCallAction) {
        guard let t = talk else { return }
        controller.request(CXTransaction(action: make(t.id))) { _ in }
    }

    private func look(_ number: String) async -> JSON? {
        guard let q = number.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return try? await withTimeout(4) { try await Repo.shared.direct("GET", "/api/v1/app/telefon/nummer?number=" + q)["data"] }
    }

    /// Weckruf von cs.ERP. iOS beendet die App, wenn sie darauf keinen Anruf meldet, deshalb immer melden, auch wenn es ihn nicht mehr gibt.
    fileprivate func woken(number: String, name: String, done: @escaping () -> Void) {
        if let t = talks.first(where: { $0.phase == .ringing }) ?? talks.first {   // schon da, weil die App offen ist
            report(t) { done() }
            return
        }
        let t = Talk(id: UUID(), phase: .ringing, incoming: true, number: number, name: name)
        let wanted = Self.on
        if wanted { add(t) }
        report(t) {
            done()
            if !wanted { self.provider.reportCall(with: t.id, endedAt: nil, reason: .failed) }
        }
        guard wanted else { return }
        refresh()
        give(up: t.id)
    }

    private func update(_ t: Talk) -> CXCallUpdate {
        let u = CXCallUpdate()
        u.remoteHandle = CXHandle(type: t.number.isEmpty ? .generic : .phoneNumber, value: t.number.isEmpty ? "Unterdrückt" : t.number)
        u.localizedCallerName = t.name.isEmpty ? nil : t.name
        u.hasVideo = false
        u.supportsHolding = true
        u.supportsDTMF = true
        u.supportsGrouping = true
        u.supportsUngrouping = true
        return u
    }

    private func report(_ t: Talk, done: @escaping () -> Void) {
        provider.reportNewIncomingCall(with: t.id, update: update(t)) { error in
            // „Nicht stören“ und Sperrlisten: iOS zeigt den Anruf nicht, die anderen Geräte klingeln weiter
            if let e = error as? CXErrorCodeIncomingCallError, e.code != .callUUIDAlreadyExists { Task { @MainActor in Phone.shared.end(t.id) } }
            done()
        }
    }

    /// Kommt der Anruf nicht zustande, nicht ewig klingeln oder warten.
    private func give(up id: UUID) {
        Task {
            try? await Task.sleep(nanoseconds: 32_000_000_000)
            if let s = slots.first(where: { $0.id == id }), s.call == nil { finish(id, info(id)?.incoming == true ? "" : "Keine Verbindung zur Telefonanlage.") }
        }
    }

    fileprivate func end(_ id: UUID) {
        guard let s = slots.first(where: { $0.id == id }) else { return }
        let c = s.call, ringing = info(id)?.phase == .ringing
        remove(id)
        if let c { if ringing { try? c.decline(reason: .Declined) } else { try? c.terminate() } }
        rest()
    }

    private func remove(_ id: UUID) {
        slots.removeAll { $0.id == id }
        talks.removeAll { $0.id == id }
        rooms()
        if talks.isEmpty { shown = false }
    }

    /// Von der Gegenseite beendet oder nicht zustande gekommen
    private func finish(_ id: UUID, _ reason: String) {
        guard let t = info(id) else { return }
        provider.reportCall(with: id, endedAt: nil, reason: t.since != nil ? .remoteEnded : t.incoming ? .unanswered : .failed)
        let text = t.transfer == .running ? "\(t.title): weiterverbunden." : t.since != nil ? "" : reason
        if !text.isEmpty { say(text) }
        remove(id)
        rest()
    }

    /// Angenommen: Eintrag der Kund:in öffnen, das Gespräch läuft als Leiste darüber weiter. Auf dem Sperrbildschirm erst, wenn die App offen ist.
    private func record() {
        guard UIApplication.shared.applicationState == .active, Repo.shared.session?.reads("kunden") == true,
              let s = slots.first(where: { s in s.open && info(s.id).map { $0.talking && $0.url.range(of: "^/kunden/[0-9]+$", options: .regularExpression) != nil } == true }), let t = info(s.id) else { return }
        s.open = false
        shown = false
        Nav.shared.open(t.url)
    }

    private static func sip(_ to: String, _ host: String) -> String { "sip:\(to.replacingOccurrences(of: "#", with: "%23"))@\(host)" }

    // MARK: liblinphone

    private func refresh() {
        guard Self.on, let a = stored, !a.str("tunnel").isEmpty else { return }   // ohne tunnel: von einer älteren Fassung, fetch() holt ihn neu
        let key = String(decoding: a.data(), as: UTF8.self)
        if core != nil {
            if used == key || busy { return }
            stop()
        }
        do { try start(a); used = key } catch { stop(); line = .failed }
    }

    private func start(_ a: JSON) throws {
        let api = Repo.shared.api
        guard let url = URL(string: api.server + a.str("tunnel")), let token = api.token, let way = Tunnel(url: url, token: token) else { throw ApiError(422, "Kein freier Anschluss.") }
        tunnel = way
        let f = Factory.Instance
        LoggingService.Instance.logLevelMask = 0
        f.dataDir = FileManager.default.temporaryDirectory.appendingPathComponent("telefon-ohne-ablage").path  // gibt es absichtlich nicht: Die Anrufliste führt cs.ERP
        let k = try f.createCoreWithConfig(config: try f.createConfigFromString(data: Self.config), systemContext: nil)
        k.setUserAgent(name: "cs.ERP MA", version: AppInfo.version)
        let t = try f.createTransports()
        t.udpPort = 0; t.tcpPort = -2; t.tlsPort = 0                             // nur ausgehende Verbindungen, und zwar zum Tunnel
        try k.setTransports(newValue: t)
        try k.setMediaencryption(newValue: .SRTP)
        k.mediaEncryptionMandatory = true
        k.callkitEnabled = true
        k.pushNotificationEnabled = false
        k.echoCancellationEnabled = true
        k.autoIterateEnabled = true
        let d = CoreDelegateStub(
            onCallStateChanged: { core, call, state, _ in MainActor.assumeIsolated { Phone.shared.changed(core, call, state) } },
            onTransferStateChanged: { _, call, state in MainActor.assumeIsolated { if state == .Error { Phone.shared.transferFailed(call) } } },
            onAccountRegistrationStateChanged: { core, _, state, _ in MainActor.assumeIsolated { Phone.shared.registered(core, state) } })
        k.addDelegate(delegate: d)
        k.addAuthInfo(info: try f.createAuthInfo(username: a.str("user"), userid: nil, passwd: a.str("password"), ha1: nil, realm: nil, domain: nil))
        let p = try k.createAccountParams()
        try p.setIdentityaddress(newValue: try f.createAddress(addr: "sip:\(a.str("user"))@\(a.str("host"))"))
        try p.setServeraddress(newValue: try f.createAddress(addr: "sip:127.0.0.1:\(way.port);transport=tcp"))
        p.outboundProxyEnabled = true
        p.expires = 300
        p.registerEnabled = true
        let acc = try k.createAccount(params: p)
        try k.addAccount(account: acc)
        k.defaultAccount = acc
        core = k; account = acc; delegate = d
        line = .connecting
        try k.start()
    }

    private var busy: Bool { slots.contains { $0.call != nil } }

    /// Im Hintergrund abmelden, damit cs.ERP dieses Gerät weckt, statt ins Leere zu rufen.
    private func rest() {
        guard !visible, slots.isEmpty else { return }
        release()
    }

    private func release() {
        guard let k = core, !busy else { return }
        guard let acc = account, acc.state == .Ok, let p = acc.params?.clone() else { return stop() }
        let task = UIApplication.shared.beginBackgroundTask()
        p.registerEnabled = false
        acc.params = p
        Task {
            for _ in 0..<30 where core === k { try? await Task.sleep(nanoseconds: 100_000_000) }
            if core === k { stop() }
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func stop() {
        if let k = core {
            if let d = delegate { k.removeDelegate(delegate: d) }
            k.stopAsync()
        }
        tunnel?.close()
        core = nil; account = nil; delegate = nil; tunnel = nil; used = ""
        line = .off
    }

    private func registered(_ k: Core, _ state: RegistrationState) {
        guard k === core else { return }
        switch state {
        case .Ok: line = .ready; invite()
        case .Failed: trouble = tunnel?.reason ?? ""; line = .failed
        case .Cleared:
            stop()
            if visible { refresh() }                                             // inzwischen wieder geöffnet
        case .Refreshing: break
        default: line = .connecting
        }
    }

    private func invite() {
        guard let k = core, line == .ready, let host = stored?.str("host"), let s = slots.first(where: { $0.call == nil && $0.started && $0.target != nil }), let to = s.target else { return }
        s.target = nil
        guard let address = try? Factory.Instance.createAddress(addr: Self.sip(to, host)), let p = try? k.createCallParams(call: nil) else { return finish(s.id, "Nummer nicht wählbar.") }
        p.mediaEncryption = .SRTP
        p.videoEnabled = false
        s.call = k.inviteAddressWithParams(addr: address, params: p)
        if s.call == nil { finish(s.id, "Nummer nicht wählbar.") }
    }

    private func changed(_ k: Core, _ c: Call, _ state: Call.State) {
        guard k === core else { return }
        if state == .IncomingReceived || state == .PushIncomingReceived { return arrived(c) }
        guard let s = slot(c), let t = info(s.id) else { return }
        switch state {
        case .OutgoingRinging, .OutgoingEarlyMedia: provider.reportOutgoingCall(with: s.id, startedConnectingAt: nil)
        case .Connected, .StreamsRunning, .PausedByRemote:
            if t.since == nil {
                change(s.id) { $0.since = Date() }
                if !t.incoming { provider.reportOutgoingCall(with: s.id, connectedAt: nil) }
                provider.reportCall(with: s.id, updated: update(info(s.id) ?? t))
            }
            change(s.id) { $0.phase = .active }
            rooms()
            record()
        case .Paused, .Pausing: change(s.id) { $0.phase = .held }; rooms()
        case .End, .Error, .Released: finish(s.id, t.incoming ? "" : Self.reason(c.reason))
        default: break
        }
    }

    private func arrived(_ c: Call) {
        // geweckt und schon gemeldet, oder die App ist offen und der Anruf schneller als der Weckruf
        let known = slots.first { s in s.call == nil && info(s.id)?.incoming == true }
        if known == nil, talks.count >= Self.most || !talks.allSatisfy(\.talking) { try? c.decline(reason: .Busy); return }
        let n = c.remoteAddress?.username ?? "", shown = c.remoteAddress?.displayName ?? ""
        let s = known ?? add(Talk(id: UUID(), phase: .ringing, incoming: true, number: n, name: shown == n ? "" : shown))
        s.call = c
        if known == nil, let t = info(s.id) { report(t) {} }
        if s.answered { accept(s) }
        guard let number = info(s.id)?.number, number.count > 2 else { return }
        Task {
            guard let d = await look(number), info(s.id) != nil else { return }
            change(s.id) { if !d.str("name").isEmpty { $0.name = d.str("name") }; $0.url = d.str("url") }
            if let t = info(s.id) { provider.reportCall(with: s.id, updated: update(t)) }
            record()
        }
    }

    private func accept(_ s: Slot) {
        s.answered = false
        s.open = true
        core?.configureAudioSession()
        try? s.call?.accept()
        shown = true
    }

    private func transferFailed(_ c: Call) { if let s = slot(c) { change(s.id) { $0.transfer = .failed } } }

    private static func reason(_ r: Reason) -> String {
        switch r {
        case .Declined: "Abgelehnt."
        case .Busy: "Besetzt."
        case .NotFound, .AddressIncomplete: "Nummer nicht vergeben."
        case .TemporarilyUnavailable, .NotAnswered, .NoResponse, .Gone: "Nicht erreichbar."
        case .Forbidden, .Unauthorized: "Nicht erlaubt."
        case .NotAcceptable, .UnsupportedContent: "Die Telefonanlage bietet keinen verschlüsselten Ton an."
        case .IOError: "Keine Verbindung zur Telefonanlage."
        default: ""
        }
    }

    private static let config = """
        [storage]
        uri=null
        [lime]
        enabled=0
        [misc]
        store_friends=0
        [sip]
        media_encryption_mandatory=1
        chat_messages_aggregation=0
        [rtp]
        nortp_timeout=60
        [video]
        enabled=0

        """
}

// MARK: Weckruf

extension Phone: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        let token = credentials.token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            for _ in 0..<5 {                                                     // ohne Netz etwas später noch einmal
                guard Phone.on else { return }
                if (try? await Repo.shared.direct("POST", "/api/v1/app/telefon/wecken", body: ["token": .string(token), "environment": .string(Push.environment), "bundle": .string(AppIds.bundle)])) != nil { return }
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        let number = payload.dictionaryPayload["number"] as? String ?? ""
        let name = payload.dictionaryPayload["name"] as? String ?? ""
        MainActor.assumeIsolated { Phone.shared.woken(number: number, name: name, done: completion) }
    }
}

// MARK: Bedienung über iOS (Sperrbildschirm, Kopfhörer, Auto)

extension Phone: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) { MainActor.assumeIsolated { slots.map(\.id).forEach { end($0) } } }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            guard let s = slots.first(where: { $0.id == action.callUUID }) else { return action.fail() }
            refresh()
            core?.configureAudioSession()
            s.started = true
            invite()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            guard let s = slots.first(where: { $0.id == action.callUUID }) else { return action.fail() }
            if s.call == nil { s.answered = true; core?.configureAudioSession() } else { accept(s) }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated { end(action.callUUID) }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated { muted(action.isMuted, action.callUUID) }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        MainActor.assumeIsolated {
            guard let c = slots.first(where: { $0.id == action.callUUID })?.call else { return }
            if action.isOnHold { try? c.pause() } else { core?.configureAudioSession(); try? c.resume() }
        }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetGroupCallAction) {
        MainActor.assumeIsolated { if action.callUUIDToGroupWith != nil { join() } else { leaveRoom() } }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        MainActor.assumeIsolated { for c in action.digits.utf8 { try? slot(action.callUUID)?.call?.sendDtmf(dtmf: CChar(bitPattern: c)) } }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, didActivate session: AVAudioSession) { MainActor.assumeIsolated { core?.activateAudioSession(activated: true) } }
    nonisolated func provider(_ provider: CXProvider, didDeactivate session: AVAudioSession) { MainActor.assumeIsolated { core?.activateAudioSession(activated: false) } }
}
