import Foundation
import CsKit

/**
 Zwischenspeicher der Serverantworten, Warteschlange und bereits gezeigte Erinnerungen – als Dateien im geschützten Bereich
 der App (Data Protection „bis zum ersten Entsperren“), nicht in der iCloud-Sicherung.
 */
final class Db {
    private let dir: URL
    private let fm = FileManager.default
    private let lock = NSLock()

    init() {
        dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("erpel", isDirectory: true)
        prepare()
    }

    private func prepare() {
        var url = dir
        try? fm.createDirectory(at: dir.appendingPathComponent("cache"), withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func file(_ path: String) -> URL {
        // Pfad als Dateiname: einfache, eindeutige Kodierung ohne Hash-Bibliothek
        let name = Data(path.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return dir.appendingPathComponent("cache/\(name.prefix(200)).json")
    }

    // MARK: Zwischenspeicher

    func cached(_ path: String) -> (JSON, Date)? {
        let f = file(path)
        guard let data = try? Data(contentsOf: f), let json = try? JSON(parsing: data) else { return nil }
        let at = (try? fm.attributesOfItem(atPath: f.path)[.modificationDate] as? Date) ?? Date.distantPast
        return (json, at)
    }

    func cache(_ path: String, _ body: JSON, at: Date = Date()) {
        let f = file(path)
        try? body.data().write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? fm.setAttributes([.modificationDate: at], ofItemAtPath: f.path)
    }

    func uncache(_ path: String) { try? fm.removeItem(at: file(path)) }

    func purge(olderThan: Date) {
        let files = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent("cache"), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files where ((try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) < olderThan {
            try? fm.removeItem(at: f)
        }
        lock.withLock { shownTags = shownTags.filter { $0.value >= olderThan }; saveShown() }
    }

    // MARK: Warteschlange

    private var outboxFile: URL { dir.appendingPathComponent("outbox.json") }

    func outbox() -> [Outgoing] {
        lock.withLock {
            guard let d = try? Data(contentsOf: outboxFile) else { return [] }
            return (try? JSONDecoder().decode([Outgoing].self, from: d)) ?? []
        }
    }

    private func save(_ list: [Outgoing]) {
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: outboxFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    func enqueue(key: String, method: String, path: String, body: JSON, files: [String], title: String, ref: String) -> Int {
        var list = outbox()
        return lock.withLock {
            let id = (list.map(\.id).max() ?? 0) + 1
            list.append(Outgoing(id: id, key: key, method: method, path: path, body: body, files: files, title: title, ref: ref))
            save(list)
            return id
        }
    }

    func update(_ id: Int, _ change: (inout Outgoing) -> Void) {
        var list = outbox()
        lock.withLock {
            if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]); save(list) }
        }
    }

    func remove(_ id: Int) {
        let list = outbox().filter { $0.id != id }
        lock.withLock { save(list) }
    }

    // MARK: Gezeigte Erinnerungen

    private var shownFile: URL { dir.appendingPathComponent("shown.json") }
    private lazy var shownTags: [String: Date] = {
        guard let d = try? Data(contentsOf: shownFile) else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: d)) ?? [:]
    }()

    private func saveShown() {
        if let d = try? JSONEncoder().encode(shownTags) { try? d.write(to: shownFile, options: .atomic) }
    }

    func wasShown(_ tag: String) -> Bool { lock.withLock { shownTags[tag] != nil } }

    /// false, wenn die Kennung schon vermerkt war
    @discardableResult
    func markShown(_ tag: String) -> Bool {
        lock.withLock {
            if shownTags[tag] != nil { return false }
            shownTags[tag] = Date()
            saveShown()
            return true
        }
    }

    /// Alles löschen (Abmelden, Zurücksetzen)
    func clear() {
        lock.withLock {
            try? fm.removeItem(at: dir)
            shownTags = [:]
        }
        prepare()
    }
}
