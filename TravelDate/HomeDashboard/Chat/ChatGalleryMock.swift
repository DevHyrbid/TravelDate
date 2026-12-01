//
//  ChatGalleryMock.swift
//  TravelDate
//
//  Dummy "memories" spread over the last ~4 months, in the exact JSON shape the
//  memories API returns, so it decodes through the normal model.
//
//  Turn off: set `isEnabled = false` (it is also always off in Release builds).
//

import Foundation

enum ChatGalleryMock {

    /// ⬇️ The one line: flip to `false` to go back to real data.
    static let isEnabled = false

    /// True only in Debug builds, so dummy data can never ship to the App Store.
    static var isActive: Bool {
        #if DEBUG
        return isEnabled
        #else
        return false
        #endif
    }

    // MARK: - Config

    /// Real files already on your server, reused so thumbnails actually load.
    private static let imagePaths = [
        "/uploads/1795923011923-194660251.jpg",
        "/uploads/1795922453574-311112750.jpg",
    ]

    /// Public sample video. Only works if `ChatMediaURL.resolved` passes absolute URLs through.
    private static let sampleVideoURL =
        "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4"

    private static let me = (id: "dcb514a5-d9d7-41c9-9488-736097819cad",
                             name: "demo",
                             image: "/uploads/1795592059925-331023591.jpg")
    private static let friend = (id: "mock-user-aarav",
                                 name: "Aarav",
                                 image: "/uploads/1795592059925-331023591.jpg")

    /// (days ago, hour, minute, isVideo, byFriend): several per day, gaps of weeks, ~4 months back.
    private static let plan: [(Int, Int, Int, Bool, Bool)] = [
        (0, 9, 15, false, false), (0, 8, 40, false, true), (0, 7, 5, true, false),
        (1, 21, 30, false, false), (1, 18, 10, false, true),
        (3, 13, 0, false, false),
        (6, 20, 45, true, true), (6, 19, 20, false, false), (6, 11, 5, false, false),
        (10, 16, 0, false, true),
        (15, 22, 10, false, false), (15, 14, 35, false, false), (15, 9, 50, true, false),
        (22, 12, 0, false, true),
        (30, 19, 30, false, false), (31, 10, 15, false, false),
        (45, 17, 40, false, true), (45, 17, 5, false, false),
        (60, 8, 30, true, false), (61, 20, 0, false, true),
        (75, 15, 25, false, false),
        (90, 18, 50, false, false), (90, 12, 10, false, true),
        (105, 9, 0, false, false),
        (120, 21, 15, true, true), (121, 16, 45, false, false),
    ]

    // MARK: - Decoded page (used by ChatGalleryPresenter.fetch)

    /// The dummy response decoded into the same model the real API uses.
    static func page(roomId: String, page: Int) -> ChatMemoriesPage? {
        do {
            return try JSONDecoder().decode(ChatMemoriesPage.self,
                                            from: responseData(roomId: roomId, page: page))
        } catch {
            print("❌ MOCK MEMORIES: couldn't decode ChatMemoriesPage —", error)
            return nil      // falls back to the real network call
        }
    }

    // MARK: - Response

    /// Same JSON as `GET …/memories?page=&limit=`. Everything comes on page 1; later pages are empty.
    static func responseData(roomId: String, page: Int = 1, limit: Int = 50) -> Data {
        let memories = page == 1 ? makeMemories(roomId: roomId) : []
        let all = makeMemories(roomId: roomId)
        let videos = all.filter { ($0["mediaType"] as? String) == "video" }.count

        let body: [String: Any] = [
            "chatRoomId": roomId,
            "total": all.count,
            "imagesCount": all.count - videos,
            "videosCount": videos,
            "page": page,
            "limit": limit,
            "memories": memories,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted])) ?? Data()
    }

    private static func makeMemories(roomId: String) -> [[String: Any]] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return plan.enumerated().compactMap { index, entry in
            let (daysAgo, hour, minute, isVideo, byFriend) = entry
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today),
                  var date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
            else { return nil }
            if date > Date() { date = Date().addingTimeInterval(TimeInterval(-60 * (index + 1))) }  // no future times today

            let user = byFriend ? friend : me
            let stamp = iso.string(from: date)
            return [
                "id": String(format: "mock-%04d-0000-0000-0000-000000000000", index),
                "chatRoomId": roomId,
                "userId": user.id,
                "mediaUrl": isVideo ? sampleVideoURL : imagePaths[index % imagePaths.count],
                "mediaType": isVideo ? "video" : "image",
                "caption": NSNull(),
                "thumbnailUrl": NSNull(),
                "createdAt": stamp,
                "updatedAt": stamp,
                "user": ["id": user.id, "name": user.name, "profile_image": user.image],
            ]
        }
    }
}
