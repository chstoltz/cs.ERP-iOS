import Foundation
import Network

/**
 Telefonieren ohne eigene Ports: liblinphone spricht mit einem Anschluss auf 127.0.0.1, von dort gehen Anmeldung (SIP) und Ton (SRTP) in einer
 WebSocket-Verbindung über HTTPS an die Telefonvermittlung in cs.ERP (dort App\Service\Phone\Tunnel).

 Nachrichten, erstes Byte = Art: 0 SIP, 1 Ton (2 Byte Port, Paket), 2 Port (2 Byte: dieser und der folgende werden gleich für Ton gebraucht).
 Alles läuft auf einer eigenen Warteschlange.
 */
final class Tunnel: @unchecked Sendable {
    private struct Audio { let fd: Int32; let source: DispatchSourceRead; var from: sockaddr_in? }

    let port: UInt16
    private let url: URL
    private let token: String
    private let queue = DispatchQueue(label: "cs.erp.telefon", qos: .userInteractive)
    private let server: Int32
    private var accepting: DispatchSourceRead?
    private var audio: [UInt16: Audio] = [:]
    private var sip: Int32 = -1
    private var reading: DispatchSourceRead?
    private var ws: NWConnection?
    private var early: [Data] = []                                              // SIP, bevor die Verbindung steht
    private var open = false
    private var waiting = 0                                                     // Tonpakete, die noch nicht draußen sind
    private var pinged = Date()
    private var watch: DispatchSourceTimer?
    private var _reason = ""

    /// Warum die letzte Verbindung nicht zustande kam, sonst leer
    var reason: String { queue.sync { _reason } }

    init?(url: URL, token: String) {
        // Fünfstellig, weil der Server den Port in den Nachrichten zeichenweise austauscht
        var found: (Int32, UInt16)?
        for _ in 0..<50 where found == nil {
            guard let s = Self.socket(SOCK_STREAM, port: 0) else { continue }
            let p = Self.port(of: s)
            if p >= 10000, listen(s, 5) == 0 { found = (s, p) } else { Darwin.close(s) }
        }
        guard let (s, p) = found else { return nil }
        (server, port, self.url, self.token) = (s, p, url, token)
        let source = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { Darwin.close(s) }
        source.resume()
        accepting = source
    }

    deinit { accepting?.cancel() }

    func close() {
        queue.async { [self] in
            accepting?.cancel(); accepting = nil
            end()
            for a in audio.values { a.source.cancel() }
            audio = [:]
        }
    }

    // MARK: SIP

    private func accept() {
        let s = Darwin.accept(server, nil, nil)
        guard s >= 0 else { return }
        end()                                                                   // liblinphone hat sich neu verbunden
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, 4)
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        sip = s
        let source = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        source.setEventHandler { [weak self] in self?.readSip() }
        source.setCancelHandler { Darwin.close(s) }
        source.resume()
        reading = source
        connect()
    }

    private func readSip() {
        var buf = [UInt8](repeating: 0, count: 16384)
        let n = read(sip, &buf, buf.count)
        if n < 0, errno == EAGAIN || errno == EINTR { return }
        guard n > 0 else { return end() }
        let m = Data([0]) + buf[0..<n]
        if open { send(m) } else { early.append(m) }
    }

    /// Der Anschluss nimmt auf demselben Gerät sofort alles an; voll wird er nur, wenn liblinphone nicht mehr liest.
    private func writeSip(_ d: Data) {
        var rest = [UInt8](d), tries = 0
        while !rest.isEmpty {
            let n = write(sip, rest, rest.count)
            if n > 0 { rest.removeFirst(n) } else if errno == EAGAIN, tries < 50 { tries += 1; usleep(2000) } else { return end() }
        }
    }

    // MARK: WebSocket

    private func connect() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        let secure = url.scheme == "https"
        let p = NWParameters(tls: secure ? NWProtocolTLS.Options() : nil, tcp: tcp)
        let o = NWProtocolWebSocket.Options()
        o.autoReplyPing = true
        o.maximumMessageSize = 1 << 20
        o.setAdditionalHeaders([("Authorization", "Bearer " + token), ("X-Erpel-Port", String(port))])
        p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return end() }
        parts.scheme = secure ? "wss" : "ws"
        guard let target = parts.url else { return end() }
        let c = NWConnection(to: .url(target), using: p)
        ws = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.ws else { return }
            switch state {
            case .ready:
                self.open = true
                self._reason = ""
                self.pinged = Date()
                self.early.forEach { self.send($0) }
                self.early = []
                self.receive(c)
            case .waiting, .failed:
                if !self.open { self._reason = "Keine Verbindung zur Telefonvermittlung in cs.ERP." }
                self.end()
            default: break
            }
        }
        // Gewechselt zwischen WLAN und Mobilfunk: gleich neu verbinden statt auf der alten Leitung zu warten
        c.viabilityUpdateHandler = { [weak self, weak c] viable in
            guard let self, let c, c === self.ws, self.open, !viable else { return }
            self.queue.asyncAfter(deadline: .now() + 1) { [weak self, weak c] in if let self, let c, c === self.ws, c.currentPath?.status != .satisfied { self.end() } }
        }
        c.betterPathUpdateHandler = { _ in }
        c.start(queue: queue)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        watch = t
    }

    /// Eigenes Lebenszeichen; bleibt die Antwort aus, ist die Leitung tot.
    private func check() {
        guard let c = ws else { return }
        if !open || Date().timeIntervalSince(pinged) > 40 { return end() }
        let m = NWProtocolWebSocket.Metadata(opcode: .ping)
        m.setPongHandler(queue) { [weak self, weak c] error in if error == nil, let self, let c, c === self.ws { self.pinged = Date() } }
        c.send(content: Data([1]), contentContext: .init(identifier: "ping", metadata: [m]), completion: .idempotent)
    }

    private func send(_ d: Data, done: (@Sendable () -> Void)? = nil) {
        let m = NWProtocolWebSocket.Metadata(opcode: .binary)
        ws?.send(content: d, contentContext: .init(identifier: "m", metadata: [m]), completion: .contentProcessed { _ in done?() })
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, context, _, error in
            guard let self, let c, c === self.ws else { return }
            let kind = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
            if error != nil || kind == .close || (data == nil && context?.isFinal == true) { return self.end() }
            if kind == .binary, let d = data { self.message(d) }
            if c === self.ws { self.receive(c) }
        }
    }

    private func message(_ d: Data) {
        let b = d.startIndex
        guard d.count > 1 else { return }
        if d[b] == 0 { return writeSip(d.dropFirst()) }
        guard d.count > 2 else { return }
        let p = UInt16(d[b + 1]) << 8 | UInt16(d[b + 2])
        switch d[b] {
        case 1:
            guard let a = audio[p], var to = a.from else { return }
            let packet = [UInt8](d.dropFirst(3))
            _ = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(a.fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        case 2:
            hear(p)
            if p < 65535 { hear(p + 1) }
        default: break
        }
    }

    private func end() {
        open = false
        waiting = 0
        early = []
        watch?.cancel(); watch = nil
        let c = ws
        ws = nil
        c?.cancel()
        reading?.cancel(); reading = nil                                        // schließt den Anschluss, liblinphone verbindet sich neu
        sip = -1
    }

    // MARK: Ton

    /// Unter demselben Port wie auf dem Server lauschen: Diese Adresse nennt die Vermittlung liblinphone.
    private func hear(_ p: UInt16) {
        guard audio[p] == nil, let s = Self.socket(SOCK_DGRAM, port: p) else { return }
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        source.setEventHandler { [weak self] in self?.readAudio(p) }
        source.setCancelHandler { Darwin.close(s) }
        audio[p] = Audio(fd: s, source: source, from: nil)
        source.resume()
    }

    private func readAudio(_ p: UInt16) {
        guard let s = audio[p]?.fd else { return }
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            var from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &size) } }
            guard n > 0 else { return }
            audio[p]?.from = from
            // Staut es sich (schlechtes Netz), fällt Ton lieber aus, als sich zu verspäten: etwa eine drittel Sekunde
            guard open, waiting < 15, let c = ws else { continue }
            waiting += 1
            send(Data([1, UInt8(p >> 8), UInt8(p & 255)]) + buf[0..<n]) { [weak self, weak c] in
                if let self, let c, c === self.ws { self.waiting -= 1 }
            }
        }
    }

    private static func socket(_ type: Int32, port: UInt16) -> Int32? {
        let s = Darwin.socket(AF_INET, type, 0)
        guard s >= 0 else { return nil }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if ok != 0 { Darwin.close(s); return nil }
        return s
    }

    private static func port(of s: Int32) -> UInt16 {
        var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &size) } }
        return UInt16(bigEndian: a.sin_port)
    }
}
