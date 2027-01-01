#if os(macOS)
import Photos

/// Fotomediathek direkt über PhotoKit: suchen und Dateien herausholen, auch wenn sie nur in iCloud liegen.
/// Über AppleScript dauerte das Minuten, lief in Zeitlimits und legte Dubletten an. Ändert und löscht nichts.
enum PhotoLibrary {
    enum Kind: String { case photo, video, all }
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    struct Query {
        var kind = Kind.all
        var count = 10
        var album: String?
        var from: Date?
        var to: Date?
        var favorites = false
    }

    static func authorize() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard status == .authorized || status == .limited else {
            throw Problem("OSKAR darf die Fotomediathek noch nicht lesen. Der Nutzer muss es einmal erlauben: Systemeinstellungen → Datenschutz & Sicherheit → Fotos → OSKAR → Voller Zugriff. "
                + "Nicht über AppleScript, Finder oder die Fotos-App versuchen – sag ihm das und warte.")
        }
    }

    // MARK: Suchen

    /// Die neuesten passenden Aufnahmen, zurück in der Reihenfolge ihrer Entstehung (älteste zuerst).
    static func find(_ q: Query) async throws -> [PHAsset] {
        try await authorize()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var conditions: [NSPredicate] = []
        switch q.kind {
        case .photo: conditions.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        case .video: conditions.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        case .all: conditions.append(NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue))
        }
        if let from = q.from { conditions.append(NSPredicate(format: "creationDate >= %@", from as NSDate)) }
        if let to = q.to { conditions.append(NSPredicate(format: "creationDate <= %@", to as NSDate)) }
        if q.favorites { conditions.append(NSPredicate(format: "isFavorite == YES")) }
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: conditions)
        let result: PHFetchResult<PHAsset>
        if let name = q.album, !name.isEmpty {
            result = PHAsset.fetchAssets(in: try album(name), options: options)
        } else {
            result = PHAsset.fetchAssets(with: options)
        }
        var hits: [PHAsset] = []
        result.enumerateObjects { asset, _, stop in
            // GIFs stehen in der Mediathek als Foto, gemeint sind sie mit „meine letzten Fotos“ nicht
            if q.kind == .photo, asset.playbackStyle == .imageAnimated { return }
            hits.append(asset)
            if hits.count >= max(1, q.count) { stop.pointee = true }
        }
        return hits.reversed()
    }

    static func asset(id: String) async throws -> PHAsset? {
        try await authorize()
        return PHAsset.fetchAssets(withLocalIdentifiers: [id.contains("/") ? id : id + "/L0/001"], options: nil).firstObject
    }

    private static func collections() -> [PHAssetCollection] {
        var all: [PHAssetCollection] = []
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil).enumerateObjects { c, _, _ in all.append(c) }
        }
        return all.filter { !($0.localizedTitle ?? "").isEmpty }
    }

    private static func album(_ name: String) throws -> PHAssetCollection {
        let n = MacFiles.norm(name), all = collections()
        if let hit = all.first(where: { MacFiles.norm($0.localizedTitle ?? "") == n }) ?? all.first(where: { MacFiles.norm($0.localizedTitle ?? "").contains(n) }) { return hit }
        throw Problem("Kein Album „\(name)“. Vorhanden: " + all.compactMap(\.localizedTitle).prefix(60).joined(separator: ", "))
    }

    static func albums() async throws -> [String] {
        try await authorize()
        return collections().map { c in
            let n = PHAsset.fetchAssets(in: c, options: nil).count
            return "\(c.localizedTitle ?? "") (\(n))"
        }
    }

    // MARK: Herausholen

    static func name(_ a: PHAsset) -> String {
        let r = PHAssetResource.assetResources(for: a)
        return (r.first { $0.type == .photo || $0.type == .video } ?? r.first)?.originalFilename ?? "Aufnahme"
    }

    /// Datei so, wie man sie in Fotos sieht (mit Bearbeitungen), in den Ordner legen. Lädt bei Bedarf aus iCloud.
    static func save(_ a: PHAsset, to folder: URL) async throws -> URL {
        let all = PHAssetResource.assetResources(for: a)
        let wanted: [PHAssetResourceType] = a.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        guard let r = wanted.lazy.compactMap({ t in all.first { $0.type == t } }).first else { throw Problem("„\(name(a))“ hat keine lesbare Datei.") }
        let original = name(a) as NSString
        let ext = (r.originalFilename as NSString).pathExtension
        let url = try MacFiles.free(original.deletingPathExtension + "." + (ext.isEmpty ? original.pathExtension : ext), in: folder)
        do { try await download(r, to: url) } catch {
            try? FileManager.default.removeItem(at: url)
            if error is CancellationError || error is Problem { throw error }
            throw Problem("„\(original)“ ließ sich nicht laden: \(error.localizedDescription)")
        }
        return url
    }

    private static func download(_ r: PHAssetResource, to url: URL) async throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let job = Download(try FileHandle(forWritingTo: url))
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { _ in job.touch() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                job.begin(c)
                job.request = PHAssetResourceManager.default().requestData(for: r, options: options,
                                                                          dataReceivedHandler: { job.write($0) }, completionHandler: { job.end($0) })
                job.watch()
            }
        } onCancel: { job.end(CancellationError()) }
    }

    /// Eine laufende Übertragung. Ohne Netz meldet iCloud sich nie – dann endet sie, wenn 90 s lang nichts mehr ankommt.
    private final class Download: @unchecked Sendable {
        private let lock = NSLock(), file: FileHandle
        private var waiting: CheckedContinuation<Void, Error>?, last = Date(), failure: Error?, finished = false
        private var id: PHAssetResourceDataRequestID?
        init(_ f: FileHandle) { file = f }

        var request: PHAssetResourceDataRequestID? {
            get { lock.withLock { id } }
            set {
                let over = lock.withLock { id = newValue; return finished }
                if over, let newValue { PHAssetResourceManager.default().cancelDataRequest(newValue) }
            }
        }
        func begin(_ c: CheckedContinuation<Void, Error>) {
            let early = lock.withLock { () -> Error? in
                if finished { return failure ?? CancellationError() }
                waiting = c; return nil
            }
            if let early { c.resume(throwing: early) }
        }
        func touch() { lock.withLock { last = Date() } }
        func write(_ d: Data) {
            let problem = lock.withLock { () -> Error? in
                guard !finished else { return nil }
                last = Date()
                do { try file.write(contentsOf: d); return nil } catch { return error }
            }
            if let problem { end(problem) }
        }
        func end(_ error: Error?) {
            let (c, r) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, PHAssetResourceDataRequestID?) in
                guard !finished else { return (nil, nil) }
                finished = true; failure = error
                try? file.close()
                defer { waiting = nil }
                return (waiting, error == nil ? nil : id)
            }
            if let r { PHAssetResourceManager.default().cancelDataRequest(r) }
            if let error { c?.resume(throwing: error) } else { c?.resume() }
        }
        func watch() {
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, !self.lock.withLock({ self.finished }) else { return }
                if self.lock.withLock({ -self.last.timeIntervalSinceNow }) > 90 {
                    self.end(Problem("Die Aufnahme liegt nur in iCloud und lässt sich gerade nicht laden. Ist der Mac im Internet?"))
                } else { self.watch() }
            }
        }
    }

    /// Fertiges Video in die Mediathek legen.
    static func add(video url: URL) async throws {
        try await authorize()
        try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil) }
    }
}
#endif
