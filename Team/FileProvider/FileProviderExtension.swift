import FileProvider
import UniformTypeIdentifiers
import CsKit

/**
 Ort „cs.ERP MA“ in der Dateien-App: Posteingang und Kund:innen mit ihren Ordnern aus der IT-Dokumentation (GET /api/v1/app/ablage).
 Öffnen lädt die Datei, Sichern legt neue Dateien und Ordner auf dem Server ab; Ändern, Umbenennen und Löschen gibt es hier nicht
 (das bleibt in cs.ERP mit Protokoll). Zugang wie die Erweiterung „Teilen“ (SharedAccess).
 */
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
    }

    func invalidate() {}

    static func ref(_ id: NSFileProviderItemIdentifier) -> String {
        id == .rootContainer ? "wurzel" : id.rawValue
    }

    static func identifier(_ ref: String) -> NSFileProviderItemIdentifier {
        ref == "wurzel" || ref.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(ref)
    }

    static func api() throws -> Api {
        guard let api = SharedAccess.api else { throw NSFileProviderError(.notAuthenticated) }
        return api
    }

    static func page(_ ref: String) async throws -> (AblageItem?, [AblageItem]) {
        do { return AblageItem.page(try await api().get(AblageItem.listPath(ref))) }
        catch let e as ApiError where e.status == 401 || e.status == 403 { throw NSFileProviderError(.notAuthenticated) }
        catch let e as ApiError where e.status == 404 { throw NSFileProviderError(.noSuchItem) }
        catch is Offline { throw NSFileProviderError(.serverUnreachable) }
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let p = Progress(totalUnitCount: 1)
        Task {
            do {
                if identifier == .trashContainer || identifier == .workingSet { throw NSFileProviderError(.noSuchItem) }
                let (me, _) = try await Self.page(Self.ref(identifier))
                guard let me else { throw NSFileProviderError(.noSuchItem) }
                completionHandler(AblageFile(me), nil)
            } catch { completionHandler(nil, error) }
            p.completedUnitCount = 1
        }
        return p
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?, request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let p = Progress(totalUnitCount: 1)
        Task {
            do {
                let (me, _) = try await Self.page(itemIdentifier.rawValue)
                guard let me, let path = me.downloadPath else { throw NSFileProviderError(.noSuchItem) }
                let data = try await Self.api().bytes(path)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(me.name)
                try data.write(to: url)
                completionHandler(url, AblageFile(me), nil)
            } catch { completionHandler(nil, nil, error) }
            p.completedUnitCount = 1
        }
        return p
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?, options: NSFileProviderCreateItemOptions = [],
                    request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let p = Progress(totalUnitCount: 1)
        let parent = Self.ref(itemTemplate.parentItemIdentifier)
        Task {
            do {
                let api = try Self.api()
                let r: JSON
                if itemTemplate.contentType == .folder || itemTemplate.contentType?.conforms(to: .folder) == true {
                    r = try await api.call("POST", "/api/v1/app/ablage/ordner", body: ["ref": .string(parent), "name": .string(itemTemplate.filename)])
                } else {
                    guard let url else { throw NSFileProviderError(.noSuchItem) }
                    // Unter dem gewünschten Namen hochladen (die Vorlage nennt ihn, die Datei liegt im Zwischenspeicher des Systems)
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let named = dir.appendingPathComponent(itemTemplate.filename)
                    try FileManager.default.copyItem(at: url, to: named)
                    defer { try? FileManager.default.removeItem(at: dir) }
                    r = try await api.call("POST", "/api/v1/app/ablage", body: ["ref": .string(parent)], files: [Upload(named)], field: "file")
                }
                let made = AblageItem(json: r.obj("data") ?? [:])
                completionHandler(AblageFile(made), [], false, nil)
                // Im Posteingang verschwindet die Datei aus der Liste (sie wird dort weiterverarbeitet)
                if parent == "posteingang" { NSFileProviderManager(for: domain)?.signalEnumerator(for: Self.identifier(parent)) { _ in } }
            } catch let e as ApiError {
                completionHandler(nil, [], false, NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [NSLocalizedDescriptionKey: e.message]))
            } catch { completionHandler(nil, [], false, error) }
            p.completedUnitCount = 1
        }
        return p
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError,
                                                  userInfo: [NSLocalizedDescriptionKey: "Ändern und Umbenennen geht in cs.ERP."]))
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions = [],
                    request: NSFileProviderRequest, completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [NSLocalizedDescriptionKey: "Löschen geht in cs.ERP."]))
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        guard SharedAccess.read() != nil else { throw NSFileProviderError(.notAuthenticated) }
        return AblageEnumerator(container: containerItemIdentifier)
    }
}

/// Inhalt eines Orts; Änderungen holt die Dateien-App, indem sie neu aufzählt (Anker = Zeitpunkt).
final class AblageEnumerator: NSObject, NSFileProviderEnumerator {
    let container: NSFileProviderItemIdentifier
    init(container: NSFileProviderItemIdentifier) { self.container = container }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        if container == .workingSet || container == .trashContainer { return observer.finishEnumerating(upTo: nil) }
        Task {
            do {
                let (_, items) = try await FileProviderExtension.page(FileProviderExtension.ref(container))
                observer.didEnumerate(items.map(AblageFile.init))
                observer.finishEnumerating(upTo: nil)
            } catch { observer.finishEnumeratingWithError(error) }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: Self.anchor(), moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) { completionHandler(Self.anchor()) }

    static func anchor() -> NSFileProviderSyncAnchor { NSFileProviderSyncAnchor(Data(String(Int(Date().timeIntervalSince1970 / 60)).utf8)) }
}

/// Ein Eintrag der Ablage als Datei bzw. Ordner der Dateien-App.
final class AblageFile: NSObject, NSFileProviderItem {
    let entry: AblageItem
    init(_ e: AblageItem) { entry = e }

    var itemIdentifier: NSFileProviderItemIdentifier { FileProviderExtension.identifier(entry.ref) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { FileProviderExtension.identifier(entry.parent) }
    var filename: String { entry.name }
    var contentType: UTType { entry.folder ? .folder : (UTType(mimeType: entry.mime) ?? UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data) }
    var documentSize: NSNumber? { entry.size.map { NSNumber(value: $0) } }
    var contentModificationDate: Date? { entry.modified }
    var itemVersion: NSFileProviderItemVersion { NSFileProviderItemVersion(contentVersion: Data(entry.version.utf8), metadataVersion: Data(entry.version.utf8)) }
    var capabilities: NSFileProviderItemCapabilities {
        if entry.folder { return entry.write ? [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] : [.allowsReading, .allowsContentEnumerating] }
        return [.allowsReading]
    }
}
