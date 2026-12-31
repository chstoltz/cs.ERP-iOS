import Foundation
#if canImport(Network)
import Network
import Security

/// Verschlüsselte Verbindungen der Tools: Zertifikat und Verfahren ansehen, Kennung von HTTPS-Diensten lesen.
/// Nimmt jedes Zertifikat an und merkt sich, ob es einer Prüfung standhielte: Hier wird nur gelesen, nie etwas Vertrauliches gesendet.
enum Tls {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _chain: [Data] = [], _trusted = false, done = false
        var chain: [Data] { lock.withLock { _chain } }
        var trusted: Bool { lock.withLock { _trusted } }
        func set(_ c: [Data], _ t: Bool) { lock.withLock { _chain = c; _trusted = t } }
        /// true nur beim ersten Mal: Eine Fortsetzung darf nur einmal weiterlaufen
        func once() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
    }

    private static let queue = DispatchQueue(label: "cs.erp.tls", attributes: .concurrent)

    private static func connection(_ ip: String, _ port: Int, name: String, starttls: String, _ seen: Seen) -> NWConnection? {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { return nil }
        let tls = NWProtocolTLS.Options(), sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv10)
        if name.contains(where: \.isLetter) && !name.contains(":") { sec_protocol_options_set_tls_server_name(sec, name) }
        sec_protocol_options_set_verify_block(sec, { _, trust, done in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            let chain = (SecTrustCopyCertificateChain(t) as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
            SecTrustSetPolicies(t, SecPolicyCreateSSL(true, name as CFString))
            SecTrustEvaluateAsyncWithError(t, queue) { _, ok, _ in seen.set(chain, ok); done(true) }
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        let params = NWParameters(tls: tls, tcp: tcp)
        if !starttls.isEmpty { params.defaultProtocolStack.applicationProtocols.append(NWProtocolFramer.Options(definition: StartTls.definition(starttls))) }   // unter TLS
        return NWConnection(host: NWEndpoint.Host(ip), port: p, using: params)
    }

    /// nil = steht, sonst der Grund
    private static func open(_ c: NWConnection, _ seen: Seen, seconds: Double) async -> NWError?? {
        await withCheckedContinuation { (k: CheckedContinuation<NWError??, Never>) in
            c.stateUpdateHandler = { s in
                switch s {
                case .ready: if seen.once() { k.resume(returning: .some(nil)) }
                case .failed(let e), .waiting(let e): if seen.once() { k.resume(returning: .some(e)) }
                case .cancelled: if seen.once() { k.resume(returning: nil) }
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + seconds) { if seen.once() { k.resume(returning: nil) } }
        }
    }

    static func look(host: String, ip: String, port: Int, starttls: String) async -> JSON {
        // Erst ohne Verschlüsselung: So lässt sich sagen, woran es liegt
        let reach = await Probe.off { () -> String? in
            errno = 0
            if Probe.Tcp(ip, port, 5000) != nil { return nil }
            return errno == ETIMEDOUT ? "keine Antwort" : "abgelehnt oder nicht erreichbar"
        }
        if let reach { return ["ip": .string(ip), "error": .string("Keine Verbindung zu Port \(port): \(reach)")] }
        let seen = Seen()
        guard let c = connection(ip, port, name: host, starttls: starttls, seen) else { return ["ip": .string(ip), "error": "ungültiger Port"] }
        defer { c.cancel() }
        let r = await open(c, seen, seconds: 12)
        var out: JSON = ["ip": .string(ip)]
        if case .some(.none) = r, let m = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            let s = m.securityProtocolMetadata
            out["protocol"] = .string(version(sec_protocol_metadata_get_negotiated_tls_protocol_version(s)))
            out["cipher"] = .string(cipher(sec_protocol_metadata_get_negotiated_tls_ciphersuite(s)))
        } else if seen.chain.isEmpty {
            out["error"] = .string(starttls.isEmpty ? "Auf Port \(port) kam keine Verschlüsselung zustande." : "Der Server bietet keine Verschlüsselung über STARTTLS an.")
            return out
        }
        out["chain"] = .array(seen.chain.map { .string($0.base64EncodedString()) })
        out["trusted"] = .bool(seen.trusted)
        return out
    }

    /// Antwort eines HTTPS-Dienstes, höchstens 64 KB
    static func get(ip: String, port: Int, request: [UInt8], wait: Int) async -> String? {
        let seen = Seen(), end = Date().addingTimeInterval(Double(wait) / 1000)
        guard let c = connection(ip, port, name: ip, starttls: "", seen) else { return nil }
        defer { c.cancel() }
        guard case .some(.none) = await open(c, seen, seconds: Double(wait) / 1000) else { return nil }
        queue.asyncAfter(deadline: .now() + max(0.1, end.timeIntervalSinceNow)) { c.cancel() }
        c.send(content: Data(request), completion: .contentProcessed { _ in })
        var out = Data()
        while out.count < 64 * 1024 {
            let (d, last) = await withCheckedContinuation { (k: CheckedContinuation<(Data?, Bool), Never>) in
                c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, last, e in k.resume(returning: (d, last || e != nil)) }
            }
            if let d { out.append(d) }
            if last { break }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func version(_ v: tls_protocol_version_t) -> String {
        switch v { case .TLSv13: "TLSv1.3"; case .TLSv12: "TLSv1.2"; case .TLSv11: "TLSv1.1"; case .TLSv10: "TLSv1"; default: "TLS" }
    }

    private static func cipher(_ c: tls_ciphersuite_t) -> String {
        let names: [UInt16: String] = [0x1301: "TLS_AES_128_GCM_SHA256", 0x1302: "TLS_AES_256_GCM_SHA384", 0x1303: "TLS_CHACHA20_POLY1305_SHA256",
            0xc02b: "ECDHE-ECDSA-AES128-GCM-SHA256", 0xc02c: "ECDHE-ECDSA-AES256-GCM-SHA384", 0xc02f: "ECDHE-RSA-AES128-GCM-SHA256", 0xc030: "ECDHE-RSA-AES256-GCM-SHA384",
            0xcca8: "ECDHE-RSA-CHACHA20-POLY1305", 0xcca9: "ECDHE-ECDSA-CHACHA20-POLY1305", 0xc009: "ECDHE-ECDSA-AES128-SHA", 0xc00a: "ECDHE-ECDSA-AES256-SHA", 0xc013: "ECDHE-RSA-AES128-SHA", 0xc014: "ECDHE-RSA-AES256-SHA",
            0xc023: "ECDHE-ECDSA-AES128-SHA256", 0xc024: "ECDHE-ECDSA-AES256-SHA384", 0xc027: "ECDHE-RSA-AES128-SHA256", 0xc028: "ECDHE-RSA-AES256-SHA384",
            0x009c: "AES128-GCM-SHA256", 0x009d: "AES256-GCM-SHA384", 0x002f: "AES128-SHA", 0x0035: "AES256-SHA", 0x003c: "AES128-SHA256", 0x003d: "AES256-SHA256", 0x000a: "DES-CBC3-SHA"]
        return names[c.rawValue] ?? String(format: "0x%04X", c.rawValue)
    }
}

/// STARTTLS: führt das Gespräch im Klartext bis zur Zusage des Servers und reicht danach alles unverändert durch.
private class StartTls: NWProtocolFramerImplementation {
    class var label: String { "starttls" }
    class var kind: String { "smtp" }
    private var buffer = "", stage = 0, passing = false

    static func definition(_ kind: String) -> NWProtocolFramer.Definition {
        switch kind {
        case "imap": NWProtocolFramer.Definition(implementation: Imap.self)
        case "pop3": NWProtocolFramer.Definition(implementation: Pop3.self)
        case "ftp": NWProtocolFramer.Definition(implementation: Ftp.self)
        default: NWProtocolFramer.Definition(implementation: Smtp.self)
        }
    }

    required init(framer: NWProtocolFramer.Instance) { }
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .willMarkReady }
    func wakeup(framer: NWProtocolFramer.Instance) { }
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) { }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while !passing {
            var got = 0
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 4096) { b, _ in
                guard let b, !b.isEmpty else { return 0 }
                buffer += String(decoding: b, as: UTF8.self); got = b.count
                return b.count
            }
            if got == 0 { return 0 }
            while !passing, let end = buffer.firstIndex(where: \.isNewline) {
                let line = String(buffer[..<end])
                buffer = String(buffer[buffer.index(after: end)...])
                if line.count >= 4, line.prefix(3).allSatisfy(\.isNumber), Array(line)[3] == "-" { continue }   // es folgen weitere Zeilen
                guard step(line, framer) else {
                    framer.markFailed(error: NWError.posix(.EPROTO))
                    return 0
                }
            }
        }
        return 0
    }

    private func step(_ line: String, _ framer: NWProtocolFramer.Instance) -> Bool {
        func say(_ t: String) { framer.writeOutput(data: Data((t + "\r\n").utf8)); stage += 1 }
        func pass() -> Bool {
            passing = true
            framer.passThroughInput(); framer.passThroughOutput()
            framer.markReady()
            return true
        }
        let k = type(of: self).kind
        switch (k, stage) {
        case ("smtp", 0): guard line.hasPrefix("220") else { return false }; say("EHLO cs-erp-ma"); return true
        case ("smtp", 1): guard line.hasPrefix("250") else { return false }; say("STARTTLS"); return true
        case ("smtp", _): return line.hasPrefix("220") ? pass() : false
        case ("imap", 0): say("a STARTTLS"); return true
        case ("imap", _): return line.hasPrefix("a OK") ? pass() : line.hasPrefix("*")
        case ("pop3", 0): say("STLS"); return true
        case ("pop3", _): return line.hasPrefix("+OK") ? pass() : false
        case (_, 0): say("AUTH TLS"); return true
        default: return line.hasPrefix("234") ? pass() : false
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
        try? framer.writeOutputNoCopy(length: messageLength)
    }
}
private final class Smtp: StartTls { }
private final class Imap: StartTls { override class var label: String { "starttls-imap" }; override class var kind: String { "imap" } }
private final class Pop3: StartTls { override class var label: String { "starttls-pop3" }; override class var kind: String { "pop3" } }
private final class Ftp: StartTls { override class var label: String { "starttls-ftp" }; override class var kind: String { "ftp" } }
#else

/// Linux (nur Tests): ohne Network.framework
enum Tls {
    static func look(host: String, ip: String, port: Int, starttls: String) async -> JSON { Probe.error("hier nicht möglich") }
    static func get(ip: String, port: Int, request: [UInt8], wait: Int) async -> String? { nil }
}
#endif
