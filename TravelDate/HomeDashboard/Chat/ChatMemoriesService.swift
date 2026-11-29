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
        request.httpBody = body

        // Response `data` is an array (one entry per uploaded file).
        send(request) { (result: Result<[ChatMemory], Error>) in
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

    private func send<T: Decodable>(_ request: URLRequest,
                                    completion: @escaping Completion<T>) {
        var request = request
        if let token = ChatAuth.bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        print("🖼️ MEMORIES \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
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
        }.resume()
    }
}

// MARK: - Helpers

private extension Data {
    mutating func appendUTF8(_ string: String) {
        if let data = string.data(using: .utf8) { append(data) }
    }
}
