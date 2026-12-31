import XCTest
@testable import CsKit
import CNet

/// Tools: Rechnen und Lesen wie in LogicTest von cs.ERP (Android), dazu Messungen am eigenen Gerät (127.0.0.1).
final class ProbeTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(Probe.parseNet("192.168.50.77/24").map { Probe.address($0.0) }, "192.168.50.0")
        XCTAssertEqual(Probe.hosts(Probe.parseNet("192.168.50.77/24")!.0, 24).count, 254)
        XCTAssertNil(Probe.parseNet("300.1.1.1/24"))
        XCTAssertNil(Probe.parseNet("10.0.0/24"))
        XCTAssertEqual(Probe.unhex("00ff1a"), [0, 255, 26])
        XCTAssertNil(Probe.unhex("0x"))
        let (server, title) = Probe.httpInfo("HTTP/1.1 200 OK\r\nServer: nginx/1.24\r\n\r\n<TITLE>NAS &amp; mehr</TITLE>")
        XCTAssertEqual(server, "nginx/1.24"); XCTAssertEqual(title, "NAS & mehr")
        // PTR: Frage und Antwort mit Verweis auf den Namen der Frage
        var a = Probe.ptrQuery([192, 168, 5, 21])
        a[7] = 1
        let target: [UInt8] = [5] + Array("nas01".utf8) + [5] + Array("local".utf8) + [0]
        a += [0xc0, 12, 0, 12, 0, 1, 0, 0, 0, 120, 0, UInt8(target.count)] + target
        XCTAssertEqual(Probe.parsePtr(a), "nas01.local")
        for n in 0..<a.count { _ = Probe.parsePtr(Array(a[0..<n])) }              // abgeschnittene Antworten dürfen nicht abstürzen
        let q = Probe.netbiosQuery()
        XCTAssertEqual(q.count, 50)
        let nb = Array(q[0..<46]) + [0, 0x21, 0, 1, 0, 0, 0, 0, 0, 0, 2] + Array("PC-CHEF        ".utf8) + [0, 4, 0] + Array("WORKGROUP      ".utf8) + [0, 0x84, 0] + [0, 0x11, 0x22, 0x33, 0x44, 0x55]
        XCTAssertEqual(Probe.parseNetbios(nb), Probe.NetBios(name: "PC-CHEF", group: "WORKGROUP", mac: "00:11:22:33:44:55"))
        for n in 0..<nb.count { _ = Probe.parseNetbios(Array(nb[0..<n])) }
    }

    func testPasswords() {
        for _ in 0..<200 {
            let p = PasswordRule().make()
            XCTAssertEqual(p.count, 16)
            XCTAssertEqual(p.filter(\.isNumber).count, 3); XCTAssertEqual(p.filter { !$0.isNumber && !$0.isLetter }.count, 2)
            XCTAssertTrue(p.contains(where: \.isLowercase) && p.contains(where: \.isUppercase) && !p.contains { "0O1lI|".contains($0) }, p)
        }
        XCTAssertEqual(PasswordRule(length: 6, digits: 0, marks: 0, lower: false, upper: false).make().filter(\.isNumber).count, 6)
        XCTAssertGreaterThan(PasswordRule().bits, 90)
    }

    /// bind() des Systems – XCTestCase erbt am Mac eine gleichnamige Methode
    private func tie(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.bind(fd, a, n)
        #else
        return bind(fd, a, n)
        #endif
    }

    /// Kleiner Webserver nur auf 127.0.0.1
    private func serve(_ answer: String) throws -> (Int, () -> Void) {
        #if canImport(Darwin)
        let kind = SOCK_STREAM
        #else
        let kind = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, kind, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { tie(fd, $0, len) == 0 && listen(fd, 5) == 0 && getsockname(fd, $0, &len) == 0 } }
        guard ok else { throw ApiError(0, "kein Anschluss") }
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                var b = [UInt8](repeating: 0, count: 2048)
                if cnet_read(c, &b, b.count, 500) > 0 { let t = Array(answer.utf8); _ = cnet_write(c, t, t.count, 500) }
                cnet_close(c)
            }
        }
        return (Int(UInt16(bigEndian: a.sin_port)), { cnet_close(fd) })
    }

    func testLocal() async throws {
        let (port, stop) = try serve("HTTP/1.0 200 OK\r\nServer: Probe/1\r\n\r\n<title>Hallo</title>")
        defer { stop() }
        let r = await Probe().run([
            ["k": "ports", "host": "127.0.0.1", "ports": [.number(Double(port)), 1], "timeout": 800],
            ["k": "scan", "subnet": "127.0.0.1/32", "ports": [.number(Double(port))]],
            ["k": "ping", "host": "127.0.0.1", "count": 2], ["k": "trace", "host": "127.0.0.1", "max": 5], ["k": "ping", "host": "gibt-es-nicht.invalid"], ["k": "neu"],
        ])
        guard case .array(let a) = r else { return XCTFail() }
        XCTAssertEqual(a.count, 6)
        XCTAssertEqual(a[0]["open"], [.number(Double(port))]); XCTAssertEqual(a[0]["closed"], [1]); XCTAssertEqual(a[0]["silent"], [])
        XCTAssertTrue(a[1].list("hosts").first?.list("ports").contains { $0.int("port") == port } == true, a[1].text)
        // Ohne Erlaubnis für ICMP (manche Linux-Umgebungen) bleiben die Zeiten leer
        if a[2]["times"].strings.first != "" {
            XCTAssertEqual(a[2]["times"].strings.count, 2)
            XCTAssertEqual(a[3].list("hops").map { $0.str("ip") }, ["127.0.0.1"])
        }
        print("Messwerte", a[2].text, a[3].text)
        XCTAssertFalse(a[4].str("error").isEmpty); XCTAssertFalse(a[5].str("error").isEmpty)
    }
}

#if os(macOS)
/// TLS und STARTTLS gegen openssl auf diesem Mac: tools/tls-test.sh startet die Gegenstellen
final class TlsTests: XCTestCase {
    func testTls() async throws {
        guard let base = ProcessInfo.processInfo.environment["TLS_PORT"].flatMap(Int.init) else { throw XCTSkip("ohne TLS_PORT") }
        let steps: [JSON] = ["", "smtp", "imap", "pop3"].enumerated().map { i, k in ["k": "tls", "host": "localhost", "port": .number(Double(base + i)), "starttls": .string(k)] }
        guard case .array(let a) = await Probe().run(steps + [["k": "tls", "host": "localhost", "port": 1], ["k": "ports", "host": "127.0.0.1", "ports": [.number(Double(base))]]]) else { return XCTFail() }
        for r in a.prefix(4) {
            XCTAssertEqual(r.str("protocol"), ProcessInfo.processInfo.environment["TLS_TOP"] ?? "TLSv1.3", r.text); XCTAssertGreaterThan(r.str("cipher").count, 8, r.text)
            print("TLS", r.str("cipher"), r["versions"].text)
            XCTAssertEqual(r["chain"].strings.count, 1); XCTAssertEqual(r["trusted"], false)
        }
        XCTAssertTrue(a[4].str("error").contains("Port 1"), a[4].text)
        XCTAssertEqual(a[5]["open"].strings.count, 1)
        let t = await Tls.get(ip: "127.0.0.1", port: base, request: Array("GET / HTTP/1.0\r\n\r\n".utf8), wait: 3000)
        XCTAssertTrue(t?.contains("HTTP/1.0 200") == true, t ?? "nichts")
    }
}
#endif
