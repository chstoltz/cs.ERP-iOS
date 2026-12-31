import Foundation
import CNet

/**
 Prüfschritte der Tools von diesem Gerät aus: Der Server nennt die Schritte und wertet die Ergebnisse aus.
 Schritte und Ergebnisse: cs.ERP, src/Service/Tools/Probe.php; Gegenstücke: tools/Probe.kt in cs.ERP (Android), src/messen in cs.Client.
 */
public final class Probe: @unchecked Sendable {
    public typealias Progress = @Sendable (Int, String) -> Void
    private let progress: Progress
    private let agent: String
    /// Router des eigenen Netzes; kennt nur die App (NWPath)
    private let gateway: String?

    public init(agent: String = "cs.ERP", gateway: String? = nil, progress: @escaping Progress = { _, _ in }) {
        self.agent = agent; self.gateway = gateway; self.progress = progress
    }

    public func run(_ steps: [JSON]) async -> JSON {
        let done = Counter()
        let out = await Self.spread(steps, 24) { s in
            let r = await self.one(s)
            if steps.count > 1 { let n = done.up(); self.progress(n * 100 / steps.count, "\(n) von \(steps.count)") }
            return r
        }
        return .array(out)
    }

    private func one(_ s: JSON) async -> JSON {
        let host = s.str("host").trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        func with(_ f: @escaping (String) async -> JSON) async -> JSON {
            guard let ip = await Self.off({ Self.resolve(host) }) else { return Self.error("Zu „\(host)“ gibt es keine Adresse.") }
            return await f(ip)
        }
        func number(_ k: String, _ std: Int, _ r: ClosedRange<Int>) -> Int { min(max(s.int(k, std), r.lowerBound), r.upperBound) }
        switch s.str("k") {
        case "dns": return await Self.off { Self.dns(s.str("server"), s.str("hex")) }
        case "ping": return await with { ip in await Self.off { Self.ping(ip, number("count", 5, 1...20)) } }
        case "trace": return await with { ip in await Self.off { Self.trace(ip, number("max", 30, 1...40)) } }
        case "ports": return await with { ip in await self.ports(ip, Self.ints(s["ports"]), number("timeout", 1500, 200...5000)) }
        case "tls": return await with { ip in await Tls.look(host: host, ip: ip, port: s.int("port"), starttls: s.str("starttls")) }
        case "scan": return await scan(s.str("subnet"), Self.ints(s["ports"]))
        default: return Self.error("Diese Prüfung kennt die App nicht. Bitte aktualisieren.")
        }
    }

    static func error(_ t: String) -> JSON { ["error": .string(t)] }
    private static func ints(_ j: JSON) -> [Int] { if case .array(let a) = j { return a.compactMap { if case .number(let n) = $0 { return Int(n) }; return nil } }; return [] }
    static func resolve(_ host: String) -> String? {
        var b = [CChar](repeating: 0, count: 46)
        return cnet_resolve(host, &b) == 0 ? String(cString: b) : nil
    }

    // MARK: Nebenläufig

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func up() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }

    /// Wartende Netzzugriffe nicht auf den wenigen Fäden von Swift ausführen
    private static let queue = DispatchQueue(label: "cs.erp.probe", qos: .userInitiated, attributes: .concurrent)
    static func off<T>(_ f: @escaping () -> T) async -> T { await withCheckedContinuation { c in queue.async { c.resume(returning: f()) } } }

    /// Höchstens [most] zugleich, Ergebnisse in der Reihenfolge der Eingaben
    static func spread<A, B>(_ list: [A], _ most: Int, _ f: @escaping (A) async -> B) async -> [B] {
        var out = [B?](repeating: nil, count: list.count)
        await withTaskGroup(of: (Int, B).self) { g in
            var next = 0
            func add() { let i = next; next += 1; g.addTask { (i, await f(list[i])) } }
            while next < min(most, list.count) { add() }
            for await (i, r) in g { out[i] = r; if next < list.count { add() } }
        }
        return out.map { $0! }
    }

    // MARK: DNS

    private static func dns(_ server: String, _ hex: String) -> JSON {
        guard let q = unhex(hex), q.count > 12 else { return error("ungültige Frage") }
        guard let to = server.isEmpty ? system() : resolve(server) else { return error("Kein DNS-Server eingestellt.") }
        let start = DispatchTime.now().uptimeNanoseconds
        let a = ask(to, q)
        var out: JSON = ["server": .string(to), "ms": .number(round(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))]
        if let a { out["hex"] = .string(a.map { String(format: "%02x", $0) }.joined()) } else { out["error"] = "Keine Antwort" }
        return out
    }

    private static func system() -> String? {
        var b = [CChar](repeating: 0, count: 46)
        return cnet_dns(&b) == 0 ? String(cString: b) : nil
    }

    private static func ask(_ server: String, _ q: [UInt8]) -> [UInt8]? {
        for _ in 0..<2 {
            guard let a = udp(server, 53, q, 1800, fits: { $0.count > 12 && $0[0] == q[0] && $0[1] == q[1] }).first else { continue }
            return a[2] & 2 != 0 ? overTcp(server, q) ?? a : a                    // abgeschnitten: vollständig holen
        }
        return nil
    }

    private static func overTcp(_ server: String, _ q: [UInt8]) -> [UInt8]? {
        guard let c = Tcp(server, 53, 4000), c.write([UInt8(q.count >> 8), UInt8(q.count & 255)] + q) else { return nil }
        var b: [UInt8] = []
        while b.count < 2 || b.count < 2 + (Int(b[0]) << 8 | Int(b[1])) { guard let more = c.read(4000) else { return nil }; b += more }
        return Array(b[2..<(2 + (Int(b[0]) << 8 | Int(b[1])))])
    }

    /// Antworten eines Geräts; ohne [many] nur die erste passende
    private static func udp(_ to: String, _ port: Int, _ packet: [UInt8], _ wait: Int, many: Bool = false, fits: ([UInt8]) -> Bool = { _ in true }) -> [[UInt8]] {
        let fd = cnet_udp(to, Int32(port))
        guard fd >= 0 else { return [] }
        defer { cnet_close(fd) }
        guard cnet_write(fd, packet, packet.count, 500) == 0 else { return [] }
        let end = Date().addingTimeInterval(Double(wait) / 1000)
        var out: [[UInt8]] = [], b = [UInt8](repeating: 0, count: 65535)
        while true {
            let left = Int32(end.timeIntervalSinceNow * 1000)
            let n = left > 0 ? cnet_read(fd, &b, b.count, left) : -1
            guard n > 0 else { return out }
            let d = Array(b[0..<Int(n)])
            if fits(d) { out.append(d); if !many { return out } }
        }
    }

    final class Tcp {
        let fd: Int32
        init?(_ ip: String, _ port: Int, _ wait: Int) { fd = cnet_tcp(ip, Int32(port), Int32(wait)); if fd < 0 { return nil } }
        deinit { cnet_close(fd) }
        func write(_ d: [UInt8]) -> Bool { cnet_write(fd, d, d.count, 4000) == 0 }
        func read(_ wait: Int) -> [UInt8]? {
            var b = [UInt8](repeating: 0, count: 8192)
            let n = cnet_read(fd, &b, b.count, Int32(wait))
            return n > 0 ? Array(b[0..<Int(n)]) : nil
        }
    }

    // MARK: Ping und Traceroute

    struct Echo { let from: String; let ms: Double; let target: Bool }

    static func echo(_ tries: [(ip: String, ttl: Int)], gap: Int, wait: Int) -> (list: [Echo?], failed: Bool) {
        var e = tries.map { t -> cnet_echo in
            var x = cnet_echo(); x.ttl = Int32(t.ttl)
            withUnsafeMutableBytes(of: &x.ip) { p in for (i, c) in t.ip.utf8.prefix(45).enumerated() { p[i] = c } }
            return x
        }
        let bad = cnet_echo(&e, Int32(e.count), Int32(gap), Int32(wait))
        return (e.map { x in
            guard x.kind != 0 else { return nil }
            var from = x.from
            return Echo(from: withUnsafeBytes(of: &from) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }, ms: round(x.ms), target: x.kind == 1)
        }, bad != 0)
    }

    private static func ping(_ ip: String, _ count: Int) -> JSON {
        let r = echo(Array(repeating: (ip, 64), count: count), gap: 300, wait: 2000)
        return ["ip": .string(ip), "times": .array(r.list.map { $0?.target == true ? .number($0!.ms) : .null })]
    }

    private static func trace(_ ip: String, _ max: Int) -> JSON {
        var hops = [Echo?](repeating: nil, count: max), end = max
        for _ in 0..<2 {                                                         // wer beim ersten Mal nicht antwortet, bekommt noch einen Versuch
            let open = (0..<end).filter { hops[$0] == nil }
            for (i, e) in zip(open, echo(open.map { (ip, $0 + 1) }, gap: 20, wait: 2000).list) { hops[i] = e }
            if let first = hops.firstIndex(where: { $0?.target == true }) { end = first + 1 }
        }
        let last = (hops[0..<end].lastIndex { $0 != nil } ?? -1) + 1
        return ["ip": .string(ip), "hops": .array(hops[0..<last].map { $0.map { ["ip": .string($0.from), "ms": .number($0.ms)] } ?? .null })]
    }

    // MARK: Ports

    enum Port: Int32 { case silent = 0, open = 1, closed = 2 }

    /// Viele Verbindungsversuche zugleich
    static func connect(_ pairs: [(String, Int)], _ wait: Int, _ step: @escaping (Int) -> Void = { _ in }) -> [Port] {
        var p = pairs.map { pair -> cnet_port in
            var x = cnet_port(); x.port = Int32(pair.1)
            withUnsafeMutableBytes(of: &x.ip) { p in for (i, c) in pair.0.utf8.prefix(45).enumerated() { p[i] = c } }
            return x
        }
        final class Box { let f: (Int) -> Void; init(_ f: @escaping (Int) -> Void) { self.f = f } }
        let box = Box(step)
        withExtendedLifetime(box) { cnet_ports(&p, Int32(p.count), Int32(wait), Unmanaged.passUnretained(box).toOpaque()) { c, n in Unmanaged<Box>.fromOpaque(c!).takeUnretainedValue().f(Int(n)) } }
        return p.map { Port(rawValue: $0.state) ?? .silent }
    }

    private func ports(_ ip: String, _ ports: [Int], _ wait: Int) async -> JSON {
        let list = Set(ports).sorted()
        let r = await Self.off { Self.connect(list.map { (ip, $0) }, wait) { if $0 % 100 == 0 { self.progress($0 * 90 / list.count, "\($0) von \(list.count) Ports") } } }
        func of(_ k: Port) -> [Int] { zip(list, r).filter { $0.1 == k }.map(\.0) }
        let greet = await Self.spread(Array(of(.open).prefix(50)), 16) { p in (p, await self.inspect(ip, p, 1200)) }
        var banners: JSON = [:]
        for (p, s) in greet { if let t = s.banner ?? s.product ?? s.title { banners[String(p)] = .string(t) } }
        func j(_ l: [Int]) -> JSON { .array(l.map { .number(Double($0)) }) }
        return ["ip": .string(ip), "open": j(of(.open)), "closed": j(of(.closed)), "silent": j(of(.silent)), "banners": banners]
    }

    // MARK: Dienste

    struct Service { var banner: String?; var product: String?; var title: String? }

    private func inspect(_ ip: String, _ port: Int, _ wait: Int) async -> Service {
        if Self.https.contains(port) {
            guard let t = await Tls.get(ip: ip, port: port, request: request(ip, "/"), wait: wait * 3) else { return Service() }
            let (server, title) = Self.httpInfo(t)
            return Service(product: server, title: title)
        }
        return await Self.off {
            if Self.http.contains(port) {
                let (server, title) = Self.httpInfo(self.get(ip, port, "/", wait))
                return Service(product: server, title: title)
            }
            guard Self.text.contains(port), let c = Tcp(ip, port, wait) else { return Service() }
            return Self.greeting(Self.some(c, 512, wait * 2), port)
        }
    }

    private func request(_ host: String, _ path: String) -> [UInt8] {
        Array("GET \(path) HTTP/1.0\r\nHost: \(host)\r\nUser-Agent: \(agent)\r\nAccept: */*\r\nConnection: close\r\n\r\n".utf8)
    }

    private func get(_ ip: String, _ port: Int, _ path: String, _ wait: Int) -> String {
        guard let c = Tcp(ip, port, wait), c.write(request(ip, path)) else { return "" }
        return String(decoding: Self.some(c, 64 * 1024, wait * 2), as: UTF8.self)
    }

    private static func some(_ c: Tcp, _ max: Int, _ wait: Int) -> [UInt8] {
        var out: [UInt8] = []
        while out.count < max, let b = c.read(wait) { out += b; if max <= 512 && b.contains(10) { break } }
        return out
    }

    // MARK: Netzwerkscan

    private func scan(_ subnet: String, _ ports: [Int]) async -> JSON {
        let start = Date()
        var ip: UInt32 = 0, length: Int32 = 0
        let own = cnet_own(&ip, &length) == 0 ? (ip, Int(length)) : nil
        var notes = ["Hardware-Adressen gibt iOS Apps nicht preis. Geräte sind deshalb meist nur über Name und IP-Adresse zu erkennen."]
        let net: UInt32, prefix: Int
        if !subnet.isEmpty {
            guard let n = Self.parseNet(subnet), n.1 >= 22 else { return Self.error("Das Netz ist ungültig oder zu groß.") }
            (net, prefix) = n
        } else if let own {
            if own.1 < 22 { notes.append("Das eigene Netz (/\(own.1)) ist sehr groß. Geprüft wurden die 256 Adressen um dieses Gerät.") }
            prefix = own.1 < 22 ? 24 : own.1
            net = Self.first(own.0, prefix)
        } else { return Self.error("Dieses Gerät ist in keinem Netz. Geben Sie das Netz selbst an.") }
        let router = own.flatMap { o in gateway.flatMap(Self.number).map { Self.first($0, o.1) == Self.first(o.0, o.1) } } == true ? gateway : nil
        if let router, !(await allowed(router)) { notes.append("iOS verweigert der App den Zugriff auf das lokale Netzwerk. Bitte in den iOS-Einstellungen unter „Datenschutz & Sicherheit“ → „Lokales Netzwerk“ erlauben und den Scan wiederholen.") }
        let all = Self.hosts(net, prefix).map(Self.address)
        progress(3, "\(all.count) Adressen prüfen")

        // 1. Wer antwortet auf Ping?
        let echoes = await Self.off { Self.echo(all.map { ($0, 64) }, gap: 5, wait: 1500).list }
        var there: [String: Double] = [:]
        for (a, e) in zip(all, echoes) { if let e, e.target { there[a] = e.ms } }
        var found = Set(there.keys), open: [String: Set<Int>] = [:]

        // 2. Typische Ports überall, danach die übrigen nur bei gefundenen Geräten
        func round(_ hosts: [String], _ ports: [Int], _ from: Int, _ to: Int, _ text: String) async {
            let pairs = hosts.flatMap { a in ports.map { (a, $0) } }
            let known = found.count
            let r = await Self.off { Self.connect(pairs, 900) { if $0 % 200 == 0 { self.progress(from + (to - from) * $0 / pairs.count, "\(text) (\(known) gefunden)") } } }
            for (p, state) in zip(pairs, r) { if state != .silent { found.insert(p.0) }; if state == .open { open[p.0, default: []].insert(p.1) } }
        }
        await round(all, Self.find, 15, 50, "Geräte suchen")
        await round(Array(found), ports.filter { !Self.find.contains($0) }, 50, 70, "Ports prüfen")

        // 3. Namen und Dienste
        let list = found.sorted { (Self.number($0) ?? 0) < (Self.number($1) ?? 0) }, done = Counter(), server = Self.system(), services = open, times = there
        let devices = await Self.spread(list, 12) { a in
            var d = await self.device(a, (services[a] ?? []).sorted(), server)
            if let ms = times[a] { d["info"]["Antwortzeit"] = .string("\(ms) ms") }
            let n = done.up()
            self.progress(70 + 28 * n / list.count, "Namen und Dienste (\(n) von \(list.count))")
            return d
        }
        return json(("subnet", .string("\(Self.address(net))/\(prefix)")), ("gateway", router.map { .string($0) }), ("hosts", .array(devices)),
                    ("duration_ms", .number((Date().timeIntervalSince(start) * 1000).rounded())), ("notes", .array(notes.map { .string($0) })))
    }

    /// iOS fragt beim ersten Zugriff, ob die App ins lokale Netz darf. Bis zur Antwort scheitert jedes Paket.
    private func allowed(_ router: String) async -> Bool {
        for n in 0..<30 {
            if await !Self.off({ Self.echo([(router, 64)], gap: 0, wait: 400).failed }) { return true }
            progress(1, n < 2 ? "Router suchen" : "Bitte den Zugriff auf das lokale Netzwerk erlauben")
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        return false
    }

    private func device(_ a: String, _ open: [Int], _ dns: String?) async -> JSON {
        let bytes = Self.bytes(Self.number(a) ?? 0)
        async let ptr = Self.off { dns.flatMap { Self.ask($0, Self.ptrQuery(bytes)) }.flatMap(Self.parsePtr) }
        async let mdns = Self.off { Self.udp(a, 5353, Self.ptrQuery(bytes), 1500).first.flatMap(Self.parsePtr) }
        async let nb = Self.off { Self.udp(a, 137, Self.netbiosQuery(), 1500).first.flatMap(Self.parseNetbios) }
        async let plug = Self.off { self.upnp(a) }
        let services = await Self.spread(open, 8) { p in (p, await self.inspect(a, p, 1500)) }
        let n = await nb
        var info: JSON = [:]
        if let t = n?.name { info["NetBIOS-Name"] = .string(t) }
        if let t = n?.group { info["Arbeitsgruppe/Domäne"] = .string(t) }
        for (k, v) in await plug { info[k] = .string(v) }
        let titles = services.compactMap { p, s in s.title.map { "\(p): \($0)" } }
        if !titles.isEmpty { info["Webseite"] = .string(titles.joined(separator: " · ")) }
        var seen = Set<String>()
        let names = [n?.name, await ptr, await mdns].compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return json(("ip", .string(a)), ("mac", n?.mac.map { .string($0) }), ("hostnames", .array(names.map { .string($0) })),
                    ("ports", .array(services.map { p, s in json(("port", .number(Double(p))), ("service", Self.services[p].map { .string($0) }), ("banner", (s.banner ?? s.title).map { .string($0) }), ("product", s.product.map { .string($0) })) })), ("info", info))
    }

    private func upnp(_ a: String) -> [String: String] {
        let answers = Self.udp(a, 1900, Array("M-SEARCH * HTTP/1.1\r\nHOST: \(a):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n".utf8), 1500, many: true).map { String(decoding: $0, as: UTF8.self) }
        func header(_ n: String) -> String? { answers.lazy.compactMap { Self.match("(?im)^\(n):\\s*(.+?)\\s*$", $0)?.first ?? nil }.first }
        var out: [String: String] = [:]
        if let s = header("SERVER") { out["UPnP-Server"] = s }
        // nur Beschreibungen des Geräts selbst laden (gleiche Adresse)
        guard let at = header("LOCATION").flatMap({ Self.match("^http://\(NSRegularExpression.escapedPattern(for: a))(?::(\\d+))?(/.*)?$", $0) }) else { return out }
        let xml = get(a, at[0].flatMap { Int($0) } ?? 80, at[1] ?? "/", 3000)
        func tag(_ n: String) -> String? { Self.match("<\(n)>([^<]+)</", xml)?[0].flatMap { Self.clean($0, 200) } }
        let number = tag("modelNumber"), model = tag("modelName").map { m in number.map { m.contains($0) ? m : "\(m) \($0)" } ?? m } ?? number
        for (k, v) in [("UPnP-Name", tag("friendlyName")), ("UPnP-Hersteller", tag("manufacturer")), ("UPnP-Modell", model), ("Seriennummer", tag("serialNumber"))] { if let v { out[k] = v } }
        return out
    }

    // MARK: Rechnen und Lesen

    /// Ports, an denen sich fast jedes Gerät verrät: erste Runde über das ganze Netz
    private static let find = [22, 53, 80, 135, 139, 443, 445, 3389, 8080, 9100, 62078]
    private static let https: Set = [443, 2083, 4433, 4443, 5001, 6443, 7443, 8006, 8443, 9443, 10443]
    private static let http: Set = [80, 81, 3000, 3001, 5000, 7080, 8000, 8008, 8080, 8081, 8083, 8088, 8096, 8123, 8888, 9000, 9090, 9091, 10000, 32400, 49152]
    private static let text: Set = [21, 22, 23, 25, 110, 143, 587, 2222, 3306, 5900]
    private static let services: [Int: String] = [21: "ftp", 22: "ssh", 23: "telnet", 25: "smtp", 465: "smtp", 587: "smtp", 53: "dns", 80: "http", 81: "http", 8000: "http", 8008: "http", 8080: "http", 8081: "http", 8088: "http",
        3000: "http", 7080: "http", 88: "kerberos", 110: "pop3", 111: "rpcbind", 135: "msrpc", 139: "netbios", 143: "imap", 389: "ldap", 443: "https", 4433: "https", 4443: "https", 7443: "https", 8443: "https",
        9443: "https", 10443: "https", 445: "smb", 515: "lpd", 548: "afp", 554: "rtsp", 631: "ipp", 636: "ldaps", 873: "rsync", 902: "vmware", 993: "imaps", 995: "pop3s", 1433: "mssql", 1521: "oracle", 1723: "pptp",
        1883: "mqtt", 2049: "nfs", 2222: "ssh-alt", 3260: "iscsi", 3306: "mysql", 3389: "rdp", 5000: "upnp/http", 5001: "https-alt", 5060: "sip", 5061: "sips", 5357: "wsd", 5432: "postgresql", 5900: "vnc", 5985: "winrm",
        5986: "winrm-https", 6379: "redis", 8006: "proxmox", 8123: "home-assistant", 8291: "winbox", 8728: "mikrotik-api", 9000: "http-alt", 9090: "http-alt", 9100: "jetdirect", 9200: "elasticsearch", 10000: "webmin",
        27017: "mongodb", 32400: "plex", 49152: "upnp", 62078: "iphone-sync"]

    static func round(_ ms: Double) -> Double { (ms * 10).rounded() / 10 }
    static func unhex(_ t: String) -> [UInt8]? {
        let c = Array(t)
        guard c.count % 2 == 0 else { return nil }
        let b = stride(from: 0, to: c.count, by: 2).compactMap { UInt8(String(c[$0...($0 + 1)]), radix: 16) }
        return b.count * 2 == c.count ? b : nil
    }

    /// Gruppen des ersten Treffers
    static func match(_ pattern: String, _ s: String) -> [String?]? {
        guard let r = try? NSRegularExpression(pattern: pattern), let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<max(1, m.numberOfRanges)).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    static func clean(_ s: String, _ max: Int) -> String? {
        var t = s
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        t = String(t.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)).filter { !$0.isEmpty }.joined(separator: " ").prefix(max))
        return t.isEmpty ? nil : t
    }

    static func httpInfo(_ r: String) -> (String?, String?) {
        let head = r.components(separatedBy: "\r\n\r\n")[0]
        return (match("(?im)^server:[ \\t]*(.+?)\\s*$", head)?[0].flatMap { clean($0, 80) }, match("(?is)<title[^>]*>(.*?)</title", r)?[0].flatMap { clean($0, 100) })
    }

    private static func greeting(_ b: [UInt8], _ port: Int) -> Service {
        func printable(_ x: ArraySlice<UInt8>, _ max: Int) -> String { String(String(decoding: x.map { (32...126).contains($0) ? $0 : 32 }, as: UTF8.self).trimmingCharacters(in: .whitespaces).prefix(max)) }
        if port == 3306 && b.count > 5 { let v = printable(b[5...].prefix { $0 != 0 }, 80); return Service(product: v.isEmpty ? nil : v) }
        return Service(banner: b.split(separator: 10).map { printable($0, 160) }.first { l in l.filter { $0.isLetter || $0.isNumber }.count >= 3 })
    }

    static func bytes(_ n: UInt32) -> [UInt8] { [UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] }
    static func address(_ n: UInt32) -> String { bytes(n).map(String.init).joined(separator: ".") }
    static func number(_ ip: String) -> UInt32? {
        let p = ip.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return p.count == 4 && !p.contains(nil) ? p.reduce(0) { $0 << 8 | UInt32($1!) } : nil
    }
    static func first(_ n: UInt32, _ prefix: Int) -> UInt32 { prefix <= 0 ? 0 : n & (UInt32.max << UInt32(32 - prefix)) }
    static func hosts(_ net: UInt32, _ prefix: Int) -> [UInt32] {
        let size = UInt32(1) << UInt32(32 - prefix)
        return prefix >= 31 ? (0..<size).map { net + $0 } : (1..<(size - 1)).map { net + $0 }
    }
    static func parseNet(_ t: String) -> (UInt32, Int)? {
        let p = t.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard p.count == 2, let ip = number(String(p[0])), let n = Int(p[1]), (0...32).contains(n) else { return nil }
        return (first(ip, n), n)
    }

    private static func id() -> [UInt8] { [UInt8.random(in: 0...255), UInt8.random(in: 0...255)] }
    static func ptrQuery(_ ip: [UInt8]) -> [UInt8] {
        // in Schritten statt als ein Ausdruck: Swift 6.1 unter Linux prüft den langen Ausdruck nicht in vertretbarer Zeit
        var labels: [String] = ip.reversed().map { String($0) }
        labels += ["in-addr", "arpa"]
        var out: [UInt8] = id()
        out += [0, 0, 0, 1, 0, 0, 0, 0, 0, 0] as [UInt8]
        for label in labels {
            out.append(UInt8(label.utf8.count))
            out += Array(label.utf8)
        }
        out += [0, 0, 12, 0, 1] as [UInt8]
        return out
    }

    /// Name ab [at] und die Stelle dahinter; nil = beschädigte Antwort
    private static func name(_ b: [UInt8], _ at: Int) -> (String, Int)? {
        var p = at, end: Int?, labels: [String] = []
        for _ in 0..<64 {
            guard p < b.count else { return nil }
            let n = Int(b[p])
            if n == 0 { return (labels.joined(separator: "."), end ?? p + 1) }
            if n & 0xc0 == 0xc0 {
                guard p + 1 < b.count else { return nil }
                if end == nil { end = p + 2 }
                p = (n & 0x3f) << 8 | Int(b[p + 1])
            } else {
                guard p + 1 + n <= b.count else { return nil }
                labels.append(String(decoding: b[(p + 1)..<(p + 1 + n)], as: UTF8.self)); p += n + 1
            }
        }
        return nil
    }

    /// Erster PTR-Eintrag der Antwort
    static func parsePtr(_ b: [UInt8]) -> String? {
        func u16(_ p: Int) -> Int? { p + 1 < b.count ? Int(b[p]) << 8 | Int(b[p + 1]) : nil }
        guard let questions = u16(4), let answers = u16(6) else { return nil }
        var p = 12
        for _ in 0..<questions { guard let n = name(b, p) else { return nil }; p = n.1 + 4 }
        for _ in 0..<answers {
            guard let q = name(b, p)?.1, let type = u16(q), let size = u16(q + 8) else { return nil }
            if type == 12 { return name(b, q + 10).flatMap { $0.0.isEmpty ? nil : $0.0 } }
            p = q + 10 + size
        }
        return nil
    }

    static func netbiosQuery() -> [UInt8] {
        var name: [UInt8] = [42]
        name += [UInt8](repeating: 0, count: 15)
        var out: [UInt8] = id()
        out += [0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20] as [UInt8]
        for byte in name {
            out.append(65 + (byte >> 4))
            out.append(65 + (byte & 15))
        }
        out += [0, 0, 0x21, 0, 1] as [UInt8]
        return out
    }

    struct NetBios: Equatable { let name: String?; let group: String?; let mac: String? }

    static func parseNetbios(_ b: [UInt8]) -> NetBios? {
        guard b.count > 13 else { return nil }
        var p = 12 + (b[12] == 0x20 ? 34 : 2) + 10, host: String?, group: String?
        guard p < b.count else { return nil }
        let count = Int(b[p])
        p += 1
        guard p + count * 18 + 6 <= b.count else { return nil }
        for _ in 0..<count {
            let n = String(decoding: b[p..<(p + 15)], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
            if b[p + 15] == 0 && !n.isEmpty { if b[p + 16] & 0x80 != 0 { group = group ?? n } else { host = host ?? n } }
            p += 18
        }
        let mac = b[p..<(p + 6)]
        guard host != nil || group != nil else { return nil }
        return NetBios(name: host, group: group, mac: mac.allSatisfy { $0 == 0 } ? nil : mac.map { String(format: "%02X", $0) }.joined(separator: ":"))
    }
}
