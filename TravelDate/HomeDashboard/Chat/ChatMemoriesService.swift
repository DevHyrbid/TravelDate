//
//  ChatMemoriesService.swift
//  TravelDate
//
//  NEW FILE. Chat room "Memories" APIs:
//    GET  /api/v1/chat/:chatRoomId/memories          → list
//    POST /api/v1/chat/:chatRoomId/memories/upload   → multipart upload
//    DELETE /api/v1/chat/:chatRoomId/memories/:id    → delete one
//    POST /api/v1/chat/:chatRoomId/memories/bulk-delete → delete many
//
//  Self-contained on purpose — ChatAPIService is untouched.
//

import Foundation
import UIKit

// MARK: - Models

struct ChatMemory: Codable {
    let id: String
    let chatRoomId: String?
    let userId: String?
    let mediaUrl: String?
    let mediaType: String?      // "image" | "video"
    let caption: String?
    let thumbnailUrl: String?
    let createdAt: String?
    let user: ChatUser?         // same shape as chat sender (id, name, profile_image)
}

struct ChatMemoriesPage: Codable {
    let total: Int?
    let imagesCount: Int?
    let videosCount: Int?
    let page: Int?
    let limit: Int?
    let memories: [ChatMemory]?
}

struct MemoryDeleteResult: Codable {
    let id: String?
    let deleted: Bool?
}

struct MemoriesBulkDeleteResult: Codable {
    let deletedCount: Int?
    let deletedIds: [String]?
}

/// Server envelope: { statusCode, message, data } — only `message` and `data` are read.
private struct MemoriesEnvelope<T: Decodable>: Decodable {
    let status: Int?
    let message: String?
    let data: T?
}

/// One file to send in the multipart "files" field.
struct MemoryUploadFile {
    let data: Data
    let fileName: String
    let mimeType: String

    static func photo(_ data: Data) -> MemoryUploadFile {
        MemoryUploadFile(data: data, fileName: "photo.jpg", mimeType: "image/jpeg")
    }

    static func video(_ data: Data, fileURL: URL) -> MemoryUploadFile {
        let ext = fileURL.pathExtension.lowercased()
        let mime: String
        switch ext {
        case "mov": mime = "video/quicktime"
        case "m4v": mime = "video/x-m4v"
        default:    mime = "video/mp4"
        }
        return MemoryUploadFile(data: data,
                                fileName: "video.\(ext.isEmpty ? "mp4" : ext)",
                                mimeType: mime)
    }
}

// MARK: - Service

final class ChatMemoriesService {

    typealias Completion<T> = (Result<T, Error>) -> Void

    /// Own session with long timeouts. URLSession.shared gives up after 60s of
    /// no progress, which large video uploads (and server-side processing
    /// after the upload) easily exceed → NSURLErrorDomain -1001.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 300          // 5 min with no data moving
        config.timeoutIntervalForResource = 30 * 60     // whole request: up to 30 min
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    // MARK: 1. Fetch memories (paginated)

    func fetchMemories(roomId: String,
                       type: String = "all",
                       page: Int,
                       limit: Int,
                       completion: @escaping Completion<ChatMemoriesPage>) {

        var components = URLComponents(string: ChatAPI.baseUrl + "chat/\(roomId)/memories")
        components?.queryItems = [
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "limit", value: "\(limit)"),
        ]
        guard let url = components?.url else {
            completion(.failure(ChatError.message("Bad URL"))); return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        send(request, completion: completion)
    }

    // MARK: 2. Upload one file as a memory (multipart/form-data)

    func uploadMemory(roomId: String,
                      file: MemoryUploadFile,
                      caption: String? = nil,
                      completion: @escaping Completion<ChatMemory>) {

        guard let url = URL(string: ChatAPI.baseUrl + "chat/\(roomId)/memories/upload") else {
            completion(.failure(ChatError.message("Bad URL"))); return
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        if let caption, !caption.isEmpty {
            body.appendUTF8("--\(boundary)\r\n")
            body.appendUTF8("Content-Disposition: form-data; name=\"caption\"\r\n\r\n")
            body.appendUTF8("\(caption)\r\n")
        }

        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8("Content-Disposition: form-data; name=\"files\"; filename=\"\(file.fileName)\"\r\n")
        body.appendUTF8("Content-Type: \(file.mimeType)\r\n\r\n")
        body.append(file.data)
        body.appendUTF8("\r\n")
        body.appendUTF8("--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        print("🖼️ MEMORIES UPLOAD SIZE:", ByteCountFormatter.string(fromByteCount: Int64(body.count), countStyle: .file))

        // Response `data` is an array (one entry per uploaded file).
        send(request, uploadBody: body) { (result: Result<[ChatMemory], Error>) in
            switch result {
            case .success(let memories):
                if let first = memories.first {
                    completion(.success(first))
                } else {
                    completion(.failure(ChatError.message("Upload failed")))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: 3. Delete one memory

    func deleteMemory(roomId: String,
                      memoryId: String,
                      completion: @escaping Completion<MemoryDeleteResult>) {
        guard let url = URL(string: ChatAPI.baseUrl + "chat/\(roomId)/memories/\(memoryId)") else {
            completion(.failure(ChatError.message("Bad URL"))); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        send(request, completion: completion)
    }

    // MARK: 4. Bulk delete (multi-select)

    func deleteMemories(roomId: String,
                        memoryIds: [String],
                        completion: @escaping Completion<MemoriesBulkDeleteResult>) {
        guard let url = URL(string: ChatAPI.baseUrl + "chat/\(roomId)/memories/bulk-delete") else {
            completion(.failure(ChatError.message("Bad URL"))); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["memoryIds": memoryIds])
        send(request, completion: completion)
    }

    // MARK: - Core request

    /// `uploadBody` set → sent with an upload task (better for big files);
    /// otherwise a normal data task.
    private func send<T: Decodable>(_ request: URLRequest,
                                    uploadBody: Data? = nil,
                                    completion: @escaping Completion<T>) {
        var request = request
        if let token = ChatAuth.bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        print("🖼️ MEMORIES \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")

        let handler: (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            if let error {
                print("❌ MEMORIES ERROR:", error.localizedDescription)
                completion(.failure(error)); return
            }
            guard let data else {
                completion(.failure(ChatError.message("No data"))); return
            }

            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            print("🖼️ MEMORIES STATUS:", code, String(data: data, encoding: .utf8) ?? "")

            let envelope: MemoriesEnvelope<T>?
            do {
                envelope = try JSONDecoder().decode(MemoriesEnvelope<T>.self, from: data)
            } catch {
                print("❌ MEMORIES DECODE ERROR:", error)
                envelope = nil
            }

            guard (200...299).contains(code), let payload = envelope?.data else {
                completion(.failure(ChatError.message(envelope?.message ?? "Request failed (\(code))")))
                return
            }
            completion(.success(payload))
        }

        if let uploadBody {
            Self.session.uploadTask(with: request, from: uploadBody, completionHandler: handler).resume()
        } else {
            Self.session.dataTask(with: request, completionHandler: handler).resume()
        }
    }
}

// MARK: - Video download cache

/// Downloads a memory video once to Caches/MemoryVideos and plays/thumbnails it
/// from disk after that.
///
/// Why: the server doesn't answer the byte-range ("give me bytes 0–1") requests
/// iOS's AVPlayer streams with, so streaming just spins forever without an
/// error. A plain full download works with any server.
@MainActor
enum MemoryVideoCache {

    private static var waiting: [URL: [(URL?) -> Void]] = [:]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 15 * 60
        return URLSession(configuration: config)
    }()

    private static let folder: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MemoryVideos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// "/uploads/x.mp4" → "https://api.tripsapp.io/uploads/x.mp4"
    /// (server root, NOT under /api/v1). Absolute URLs are returned as-is.
    static func resolvedURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        guard let api = URL(string: ChatAPI.baseUrl), let scheme = api.scheme, let host = api.host else {
            return ChatMediaURL.resolved(raw)
        }
        let path = raw.hasPrefix("/") ? raw : "/" + raw
        return URL(string: "\(scheme)://\(host)\(path)")
    }

    /// Gives back a local file for `remote` (downloading it the first time).
    /// `completion` runs on the main thread; nil = download failed.
    static func file(for remote: URL, completion: @escaping (URL?) -> Void) {
        let ext = remote.pathExtension.isEmpty ? "mp4" : remote.pathExtension
        let local = folder
            .appendingPathComponent(remote.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(ext)

        if FileManager.default.fileExists(atPath: local.path) {
            completion(local); return
        }
        // Same video already downloading (e.g. grid thumbnail + tap) → just wait for it.
        if waiting[remote] != nil {
            waiting[remote]?.append(completion); return
        }
        waiting[remote] = [completion]
        print("⬇️ MEMORY VIDEO DOWNLOAD:", remote.absoluteString)

        session.downloadTask(with: remote) { tempURL, response, error in
            let http = response as? HTTPURLResponse
            print("⬇️ MEMORY VIDEO RESPONSE:", http?.statusCode ?? 0,
                  "type:", http?.mimeType ?? "nil",
                  "ranges:", http?.value(forHTTPHeaderField: "Accept-Ranges") ?? "nil",
                  "size:", http?.expectedContentLength ?? -1)

            var result: URL?
            if let tempURL, error == nil,
               let status = http?.statusCode, (200...299).contains(status) {
                // The temp file is deleted when this callback returns — move it now.
                try? FileManager.default.removeItem(at: local)
                do {
                    try FileManager.default.moveItem(at: tempURL, to: local)
                    result = local
                } catch {
                    print("❌ MEMORY VIDEO SAVE FAILED:", error.localizedDescription)
                }
            } else {
                print("❌ MEMORY VIDEO DOWNLOAD FAILED:", error?.localizedDescription ?? "bad status")
            }

            Task { @MainActor in
                let callbacks = waiting.removeValue(forKey: remote) ?? []
                callbacks.forEach { $0(result) }
            }
        }.resume()
    }
}

// MARK: - Video thumbnail cache

/// Video thumbnails, fastest source first:
///   1. memory (this session)
///   2. a JPEG saved on disk earlier  → instant on every later open
///   3. download the video once (MemoryVideoCache), grab a frame, save it
enum MemoryThumbnailCache {

    private static let memory = NSCache<NSString, UIImage>()

    private static let folder: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MemoryThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func file(for remote: URL) -> URL {
        folder.appendingPathComponent(remote.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("jpg")
    }

    /// Saved thumbnail (memory or disk), or nil. `completion` on main.
    static func cachedImage(for remote: URL, completion: @escaping (UIImage?) -> Void) {
        let key = remote.absoluteString as NSString
        if let image = memory.object(forKey: key) {
            completion(image); return
        }
        let path = file(for: remote).path
        DispatchQueue.global(qos: .userInitiated).async {
            let image = UIImage(contentsOfFile: path)
            if let image { memory.setObject(image, forKey: key) }
            DispatchQueue.main.async { completion(image) }
        }
    }

    static func save(_ image: UIImage, for remote: URL) {
        memory.setObject(image, forKey: remote.absoluteString as NSString)
        let path = file(for: remote)
        DispatchQueue.global(qos: .utility).async {
            try? image.jpegData(compressionQuality: 0.8)?.write(to: path, options: .atomic)
        }
    }

    /// Full lookup for a memory video's `mediaUrl`. `completion` on main.
    @MainActor
    static func videoThumbnail(remote raw: String, completion: @escaping (UIImage?) -> Void) {
        guard let remote = MemoryVideoCache.resolvedURL(raw) else { completion(nil); return }

        cachedImage(for: remote) { cached in
            if let cached { completion(cached); return }

            // First time ever for this video: download it, grab a frame, keep the frame.
            MemoryVideoCache.file(for: remote) { local in
                guard let local else { completion(nil); return }
                ChatVideoThumbnailLoader.loadLocal(local) { thumbnail in
                    if let thumbnail { save(thumbnail, for: remote) }
                    completion(thumbnail)
                }
            }
        }
    }
}

// MARK: - Helpers

private extension Data {
    mutating func appendUTF8(_ string: String) {
        if let data = string.data(using: .utf8) { append(data) }
    }
}
