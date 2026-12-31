import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Der Server hat geantwortet und abgelehnt.
public struct ApiError: Error, LocalizedError, Equatable {
    public let status: Int
    public let message: String
    public let field: String
    public init(_ status: Int, _ message: String, field: String = "") { self.status = status; self.message = message; self.field = field }
    public var errorDescription: String? { message }
}

/// Keine Verbindung, oder der Server ist gerade nicht erreichbar. `serverError` = der Server selbst hat einen Fehler gemeldet.
public struct Offline: Error, LocalizedError, Equatable {
    public let message: String
    public let serverError: Bool
    public init(_ message: String = "Keine Verbindung zum Server.", serverError: Bool = false) { self.message = message; self.serverError = serverError }
    public var errorDescription: String? { message }
}

/// Eine Datei für den Upload (multipart, Feld files[]).
public struct Upload: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }
}

/// REST-Zugriff auf cs.ERP (wie `Api` in cs.ERP (Android)): nur Pfade auf dem eigenen Server, keine Weiterleitungen.
public struct Api: Sendable {
    public let server: String
    public let token: String?
    public static var userAgent = "cs.ERP-iOS"

    public init(server: String, token: String?) { self.server = server; self.token = token }

    public func get(_ path: String) async throws -> JSON { try await call("GET", path) }

    /// `field`: Name des Dateifelds (files[] für Anhänge, file für die Ablage)
    public func call(_ method: String, _ path: String, body: JSON? = nil, files: [Upload] = [], key: String? = nil, field: String = "files[]") async throws -> JSON {
        var r = try request(path)
        r.httpMethod = method
        if !files.isEmpty {
            let boundary = "cs-erp-\(UUID().uuidString)"
            r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            r.httpBody = try Self.multipart(body ?? json(), files: files, boundary: boundary, field: field)
        } else if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body.data()
        } else if method != "GET" && method != "DELETE" {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data("{}".utf8)
        }
        if let key { r.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        let (data, status) = try await Self.perform(r)
        let parsed = try? JSON(parsing: data)
        let ok = (200..<300).contains(status)
        if ok, let parsed, case .object = parsed { return parsed }
        // Anmeldeseiten fremder WLANs und Fehlerseiten eines Proxys sind kein JSON: wie offline behandeln
        guard let j = parsed, case .object = j, ![502, 503, 504].contains(status) else { throw Offline("Der Server ist zurzeit nicht erreichbar.") }
        if status >= 500 { throw Offline(j.str("error").isEmpty ? "Der Server meldet einen Fehler (\(status))." : j.str("error"), serverError: true) }
        if (status == 429 && token != nil) || status == 409 { throw Offline(j.str("error")) }
        var message = j.str("error")
        if !j.str("field").isEmpty, message.hasPrefix(j.str("field") + ": ") { message.removeFirst(j.str("field").count + 2) }
        throw ApiError(status, message.isEmpty ? "Fehler \(status)" : message, field: j.str("field"))
    }

    /// Kleine Binärdaten (Kartenkacheln) bzw. Dateien (PDF, Anhang).
    public func bytes(_ path: String) async throws -> Data {
        let (data, status) = try await Self.perform(try request(path))
        guard (200..<300).contains(status) else {
            let j = try? JSON(parsing: data)
            throw ApiError(status, j?.str("error").isEmpty == false ? j!.str("error") : "Fehler \(status)")
        }
        return data
    }

    private func request(_ path: String) throws -> URLRequest {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), let url = URL(string: server + path) else {
            throw ApiError(0, "Nur Pfade auf dem eigenen Server")
        }
        var r = URLRequest(url: url, timeoutInterval: 60)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 180
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func perform(_ r: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { cont in
            session.dataTask(with: r) { data, response, error in
                if let error { cont.resume(throwing: Offline(error.localizedDescription.isEmpty ? "Keine Verbindung zum Server." : "Keine Verbindung zum Server.")); return }
                cont.resume(returning: (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
            }.resume()
        }
    }

    static func multipart(_ body: JSON, files: [Upload], boundary: String, field: String = "files[]") throws -> Data {
        var d = Data()
        func add(_ s: String) { d.append(Data(s.utf8)) }
        for k in body.keys.sorted() {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(body.str(k))\r\n")
        }
        for f in files {
            let name = f.url.lastPathComponent.replacingOccurrences(of: "\"", with: "_")
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: \(mime(name))\r\n\r\n")
            d.append(try Data(contentsOf: f.url))
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        return d
    }

    /// Eingabe „erp.firma.de“ → „https://erp.firma.de“; nil = keine gültige Adresse. Unverschlüsselt nur der Testserver im Testbuild.
    public static func normalizeServer(_ input: String, debug: Bool = false) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.isEmpty || s.contains(where: \.isWhitespace) { return nil }
        if debug, s.range(of: #"^http://(127\.0\.0\.1|localhost)(:\d+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil { return s.lowercased() }
        if s.lowercased().hasPrefix("http://") { s.removeFirst(7) }
        if s.lowercased().hasPrefix("https://") { s.removeFirst(8) }
        let host = String(s.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").lowercased()
        let valid = host.range(of: #"^[a-z0-9äöüß]([a-z0-9äöüß.-]*[a-z0-9äöüß])?(:\d{1,5})?$"#, options: .regularExpression) != nil
        return valid && (host.contains(".") || host.hasPrefix("localhost")) ? "https://\(host)" : nil
    }

    public static func mime(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "pdf": return "application/pdf"
        case "txt", "log", "csv": return "text/plain"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }
}
