//
//  ChatGalleryPresenter.swift
//  TravelDate
//
//  MVP — Presenter owns all gallery logic (loading, grouping, filtering, uploads).
//  ChatGalleryViewController only renders what the presenter tells it to.
//
//  Uses the dedicated Memories APIs (see ChatMemoriesService):
//    • List   → GET  /chat/:chatRoomId/memories
//    • Upload → POST /chat/:chatRoomId/memories/upload (multipart, one file per request)
//

import UIKit
import AVFoundation

// MARK: - Video compression

/// Re-encodes a picked video to 720p H.264 MP4 before upload. A 1-minute
/// 4K/1080p phone video is often 100–400 MB; at 720p it's usually 15–40 MB,
/// which uploads far faster and won't hit request timeouts.
enum MemoryVideoCompressor {

    /// Calls `completion` (on a background queue) with the compressed file, or nil
    /// if export failed — the caller then just uploads the original.
    static func compress(_ inputURL: URL, completion: @escaping (URL?) -> Void) {
        let asset = AVURLAsset(url: inputURL)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            completion(nil); return
        }
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        export.outputURL = outputURL
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true   // also makes the uploaded video start playing faster

        export.exportAsynchronously {
            if export.status == .completed {
                completion(outputURL)
            } else {
                print("⚠️ MEMORY VIDEO COMPRESS FAILED:", export.error?.localizedDescription ?? "unknown")
                completion(nil)
            }
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    /// Posted after a memory is uploaded. userInfo["roomId"] = String.
    /// ChatMessageVc can observe this and refresh so the new media shows in the thread.
    static let chatGalleryDidUpload = Notification.Name("chatGalleryDidUpload")
}

// MARK: - Models

enum GalleryMediaKind {
    case photo
    case video
}

enum GalleryUploadState {
    case uploaded
    case uploading
    case failed
}

enum GalleryFilter: Int, CaseIterable {
    case all, photos, videos

    var title: String {
        switch self {
        case .all:    return "All"
        case .photos: return "Photos"
        case .videos: return "Videos"
        }
    }

    func includes(_ kind: GalleryMediaKind) -> Bool {
        switch self {
        case .all:    return true
        case .photos: return kind == .photo
        case .videos: return kind == .video
        }
    }
}

struct GalleryItem {
    let id: String
    let kind: GalleryMediaKind
    var remoteURL: String?          // server path / URL once uploaded
    var localPreview: UIImage?      // photo, or video thumbnail, while uploading
    var localVideoURL: URL?         // picked video file, while uploading
    var videoDuration: Int?         // seconds (known for local picks)
    var thumbnailURL: String?       // server-made video thumbnail (fastest), if the API sends one
    let senderId: String
    let senderName: String
    let createdAt: Date
    var state: GalleryUploadState

    var isMine: Bool { senderId == (User.curentUser?.id ?? "") }

    /// Builds an item from a chat message. Returns nil for text messages.
    /// Reuses ChatItem's existing image/video detection so both screens agree.
    init?(message: ChatMessage) {
        let chat = ChatItem(message: message)
        switch chat.messageType {
        case 2:
            guard let url = chat.imageURL, !url.isEmpty else { return nil }
            kind = .photo
            remoteURL = url
        case 3:
            guard let url = chat.videoURL, !url.isEmpty else { return nil }
            kind = .video
            remoteURL = url
        default:
            return nil
        }
        id = chat.id
        senderId = chat.senderId
        senderName = chat.senderName
        createdAt = chat.createdAt
        state = .uploaded
    }

    /// Builds an item from a Memories API object. Returns nil if it has no media URL.
    init?(memory: ChatMemory) {
        guard let url = memory.mediaUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !url.isEmpty else { return nil }
        id = memory.id
        kind = ChatMediaKind.isVideo(urlString: url, typeHint: memory.mediaType) ? .video : .photo
        remoteURL = url
        senderId = memory.userId ?? memory.user?.id ?? ""
        senderName = memory.user?.name ?? ""
        createdAt = ChatDate.parse(memory.createdAt)
        state = .uploaded
        thumbnailURL = memory.thumbnailUrl
    }

    /// Optimistic local item shown instantly while uploading.
    init(localKind: GalleryMediaKind,
         preview: UIImage?,
         videoURL: URL?,
         duration: Int?) {
        id = "temp-\(UUID().uuidString)"
        kind = localKind
        localPreview = preview
        localVideoURL = videoURL
        videoDuration = duration
        senderId = User.curentUser?.id ?? ""
        senderName = User.curentUser?.name ?? "You"
        createdAt = Date()
        state = .uploading
    }
}

struct GallerySection {
    let id: String        // "2026-11"
    let title: String     // "November 2026"
    let items: [GalleryItem]
}

// MARK: - View Protocol

@MainActor
protocol ChatGalleryView: AnyObject {
    func render(sections: [GallerySection], animated: Bool)
    func reloadItem(id: String)
    func showLoading(_ isLoading: Bool)
    func showEmptyState(_ isEmpty: Bool)
    func updateSummary(_ text: String)
    func showError(_ message: String)
}

// MARK: - Presenter

@MainActor
final class ChatGalleryPresenter {

    // MARK: Config
    /// Keep in line with what your upload endpoint accepts.
    static let maxVideoBytes: Int64 = 100 * 1024 * 1024    // 100 MB
    static let maxSelection = 10
    private static let pageSize = 50

    // MARK: Dependencies
    weak var view: ChatGalleryView?
    let roomId: String
    /// Group creator/admin may delete anyone's memories; everyone else only their own.
    let canDeleteAll: Bool
    private let memoriesService = ChatMemoriesService()

    // MARK: State
    private var uploaded: [GalleryItem] = []           // from server, newest first
    private var pending: [GalleryItem] = []            // uploading / failed, newest first
    private var pendingPayloads: [String: UploadPayload] = [:]
    /// Totals from the server (imagesCount / videosCount), so the summary is
    /// correct even before every page has been loaded.
    private var serverCounts: (photos: Int, videos: Int)?

    private(set) var filter: GalleryFilter = .all
    private(set) var sections: [GallerySection] = []

    private var page = 1
    private var isLoading = false
    private var reachedEnd = false

    private enum UploadPayload {
        case photo(Data)
        case video(URL)
    }

    private let monthKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM"
        return f
    }()

    private let monthTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "LLLL yyyy"
        return f
    }()

    // MARK: Init

    init(roomId: String, view: ChatGalleryView?, canDeleteAll: Bool = false) {
        self.roomId = roomId
        self.view = view
        self.canDeleteAll = canDeleteAll
    }

    // MARK: - Public: Loading

    func load() {
        page = 1
        reachedEnd = false
        fetch(page: 1, reset: true)
    }

    func refresh() {
        load()
    }

    /// Call from the collection view when the user scrolls near the bottom.
    func loadMoreIfNeeded() {
        guard !isLoading, !reachedEnd else { return }
        fetch(page: page + 1, reset: false)
    }

    private func fetch(page requestedPage: Int, reset: Bool) {
        isLoading = true
        if uploaded.isEmpty && pending.isEmpty { view?.showLoading(true) }

        memoriesService.fetchMemories(roomId: roomId, page: requestedPage, limit: Self.pageSize) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLoading = false
                self.view?.showLoading(false)

                switch result {
                case .success(let pageData):
                    self.handleFetched(pageData, page: requestedPage, reset: reset)
                case .failure(let error):
                    if self.uploaded.isEmpty && self.pending.isEmpty {
                        self.view?.showError(error.localizedDescription)
                    }
                    self.rebuild(animated: false)
                }
            }
        }
    }

    private func handleFetched(_ pageData: ChatMemoriesPage, page: Int, reset: Bool) {
        let memories = pageData.memories ?? []
        let items = memories.compactMap(GalleryItem.init(memory:))

        // Merge without duplicates (a memory can also arrive via our own upload).
        let base = reset ? [] : uploaded
        let existingIds = Set(base.map(\.id))
        uploaded = (base + items.filter { !existingIds.contains($0.id) })
            .sorted { $0.createdAt > $1.createdAt }
        self.page = page

        // End of list: short page, or we already have everything the server has.
        if memories.count < Self.pageSize { reachedEnd = true }
        if let total = pageData.total, uploaded.count >= total { reachedEnd = true }

        if let photos = pageData.imagesCount, let videos = pageData.videosCount {
            serverCounts = (photos, videos)
        }

        rebuild(animated: !reset)
    }

    // MARK: - Public: Filter

    func setFilter(_ newFilter: GalleryFilter) {
        guard newFilter != filter else { return }
        filter = newFilter
        rebuild(animated: true)
    }

    // MARK: - Public: Lookup (for the viewer)

    /// Flat list in display order — what the full-screen viewer pages through.
    var flatItems: [GalleryItem] {
        sections.flatMap(\.items)
    }

    func item(id: String) -> GalleryItem? {
        pending.first { $0.id == id } ?? uploaded.first { $0.id == id }
    }

    // MARK: - Public: Uploads

    func upload(photo: UIImage) {
        guard let data = photo.jpegData(compressionQuality: 0.8) else {
            view?.showError("Couldn't read that photo.")
            return
        }
        let item = GalleryItem(localKind: .photo, preview: photo, videoURL: nil, duration: nil)
        startUpload(item: item, payload: .photo(data))
    }

    /// `fileURL` must be a file you own (copied out of the picker's temp location).
    func upload(videoAt fileURL: URL) {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        guard size <= Self.maxVideoBytes else {
            let limitMB = Self.maxVideoBytes / 1024 / 1024
            view?.showError("This video is too large. Please choose one under \(limitMB) MB.")
            try? FileManager.default.removeItem(at: fileURL)
            return
        }

        let thumbnail = ChatVideoThumbnailLoader.generateThumbnailSync(for: fileURL)
        let duration = ChatVideoThumbnailLoader.duration(for: fileURL)
        let item = GalleryItem(localKind: .video, preview: thumbnail, videoURL: fileURL, duration: duration)
        startUpload(item: item, payload: .video(fileURL))
    }

    func retry(id: String) {
        guard let index = pending.firstIndex(where: { $0.id == id }),
              pending[index].state == .failed,
              let payload = pendingPayloads[id] else { return }
        pending[index].state = .uploading
        view?.reloadItem(id: id)
        performUpload(id: id, payload: payload)
    }

    /// Removes a failed upload the user doesn't want to retry.
    func discardFailed(id: String) {
        guard let index = pending.firstIndex(where: { $0.id == id }),
              pending[index].state == .failed else { return }
        cleanUpPayload(for: id)
        pending.remove(at: index)
        rebuild(animated: true)
    }

    // MARK: - Public: Delete

    func canDelete(_ item: GalleryItem) -> Bool {
        item.state == .uploaded && (item.isMine || canDeleteAll)
    }

    /// Deletes one (single endpoint) or many (bulk endpoint) memories.
    /// `completion` gets nil on success, or an error message to show.
    func delete(ids: [String], completion: @escaping (String?) -> Void) {
        let ids = ids.filter { id in item(id: id).map(canDelete) ?? false }
        guard !ids.isEmpty else { completion("You can only delete your own memories."); return }

        let finish: (Result<[String], Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let deletedIds):
                    self.removeDeleted(ids: deletedIds)
                    completion(nil)
                case .failure(let error):
                    completion(error.localizedDescription)
                }
            }
        }

        if ids.count == 1 {
            memoriesService.deleteMemory(roomId: roomId, memoryId: ids[0]) { result in
                finish(result.map { _ in ids })
            }
        } else {
            memoriesService.deleteMemories(roomId: roomId, memoryIds: ids) { result in
                finish(result.map { $0.deletedIds ?? ids })
            }
        }
    }

    private func removeDeleted(ids: [String]) {
        let deleted = Set(ids)
        let removed = uploaded.filter { deleted.contains($0.id) }
        uploaded.removeAll { deleted.contains($0.id) }

        if let counts = serverCounts {
            let photos = removed.filter { $0.kind == .photo }.count
            let videos = removed.count - photos
            serverCounts = (max(0, counts.photos - photos), max(0, counts.videos - videos))
        }
        rebuild(animated: true)
    }

    // MARK: - Upload pipeline

    private func startUpload(item: GalleryItem, payload: UploadPayload) {
        pending.insert(item, at: 0)
        pendingPayloads[item.id] = payload
        // Make sure the new item is visible even if a filter would hide it.
        if !filter.includes(item.kind) { filter = .all }
        rebuild(animated: true)
        performUpload(id: item.id, payload: payload)
    }

    private func performUpload(id: String, payload: UploadPayload) {
        switch payload {
        case .photo(let data):
            sendUpload(id: id, file: .photo(data))

        case .video(let originalURL):
            // 1) Shrink to 720p (falls back to the original file if that fails).
            MemoryVideoCompressor.compress(originalURL) { [weak self] compressedURL in
                let source = compressedURL ?? originalURL
                // 2) Read the file off the main thread.
                let file = (try? Data(contentsOf: source)).map { MemoryUploadFile.video($0, fileURL: source) }
                if let compressedURL { try? FileManager.default.removeItem(at: compressedURL) }

                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let file else {
                        self.markFailed(id: id)
                        return
                    }
                    self.sendUpload(id: id, file: file)
                }
            }
        }
    }

    /// POST /chat/:roomId/memories/upload (multipart "files")
    private func sendUpload(id: String, file: MemoryUploadFile) {
        memoriesService.uploadMemory(roomId: roomId, file: file) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let memory):
                    self.finishUpload(tempId: id, memory: memory)
                case .failure:
                    self.markFailed(id: id)
                }
            }
        }
    }

    private func finishUpload(tempId: String, memory: ChatMemory) {
        guard let index = pending.firstIndex(where: { $0.id == tempId }) else { return }
        var local = pending.remove(at: index)

        // Prefer the server's version; keep the local preview so the cell doesn't flash.
        var final: GalleryItem
        if let serverItem = GalleryItem(memory: memory) {
            final = serverItem
            final.localPreview = local.localPreview
            final.videoDuration = local.videoDuration
            // The uploader already has the thumbnail — save it so this video
            // never needs downloading just to show its tile.
            if final.kind == .video,
               let preview = local.localPreview,
               let remote = MemoryVideoCache.resolvedURL(final.remoteURL) {
                MemoryThumbnailCache.save(preview, for: remote)
            }
        } else {
            local.remoteURL = memory.mediaUrl
            local.localVideoURL = nil
            local.state = .uploaded
            final = local
        }

        if let counts = serverCounts {
            serverCounts = final.kind == .photo
                ? (counts.photos + 1, counts.videos)
                : (counts.photos, counts.videos + 1)
        }
        uploaded.removeAll { $0.id == final.id }
        uploaded.insert(final, at: 0)

        cleanUpPayload(for: tempId)
        rebuild(animated: true)

        NotificationCenter.default.post(name: .chatGalleryDidUpload,
                                        object: nil,
                                        userInfo: ["roomId": roomId])
    }

    private func markFailed(id: String) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].state = .failed
        view?.reloadItem(id: id)
    }

    private func cleanUpPayload(for id: String) {
        if case .video(let url)? = pendingPayloads[id] {
            try? FileManager.default.removeItem(at: url)
        }
        pendingPayloads[id] = nil
    }

    // MARK: - Grouping

    private var visibleCount: Int {
        sections.reduce(0) { $0 + $1.items.count }
    }

    private func rebuild(animated: Bool) {
        let all = pending + uploaded
        let filtered = all.filter { filter.includes($0.kind) }

        // Group by month, keep newest month first. Pending items have "now" dates,
        // so they land in the current month at the top.
        var order: [String] = []
        var buckets: [String: [GalleryItem]] = [:]
        for item in filtered {
            let key = monthKeyFormatter.string(from: item.createdAt)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }

        sections = order.map { key in
            let items = buckets[key] ?? []
            let title = items.first.map { monthTitleFormatter.string(from: $0.createdAt) } ?? key
            return GallerySection(id: key, title: title, items: items)
        }

        // Server totals + anything still uploading; falls back to what's loaded.
        let photos: Int
        let videos: Int
        if let counts = serverCounts {
            photos = counts.photos + pending.filter { $0.kind == .photo }.count
            videos = counts.videos + pending.filter { $0.kind == .video }.count
        } else {
            photos = all.filter { $0.kind == .photo }.count
            videos = all.filter { $0.kind == .video }.count
        }
        view?.updateSummary(Self.summary(photos: photos, videos: videos))
        view?.render(sections: sections, animated: animated)
        view?.showEmptyState(sections.isEmpty && !isLoading)
    }

    private static func summary(photos: Int, videos: Int) -> String {
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        switch (photos, videos) {
        case (0, 0): return "No memories yet"
        case (_, 0): return plural(photos, "photo")
        case (0, _): return plural(videos, "video")
        default:     return "\(plural(photos, "photo")) · \(plural(videos, "video"))"
        }
    }
}
