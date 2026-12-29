import Foundation

/// The extension can only stage a local draft. It has no access to device tokens.
struct SharedDraft: Codable, Identifiable, Equatable {
    let id: UUID
    let created: Date
    let text: String
    let jpeg: Data?

    init(text: String = "", jpeg: Data? = nil, now: Date = Date()) {
        id = UUID()
        created = now
        self.text = text
        self.jpeg = jpeg
    }

    var valid: Bool {
        let forbidden = text.unicodeScalars.contains {
            ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127
        }
        guard !forbidden, text.utf8.count <= 3000 else { return false }
        if let jpeg { return jpeg.starts(with: [0xff, 0xd8]) && jpeg.count <= 1_048_576 }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct ShareInbox {
    enum Failure: LocalizedError {
        case unavailable, full, invalid
        var errorDescription: String? {
            switch self {
            case .unavailable: "Shared storage unavailable. Check the app group in both signed targets."
            case .full: "Review or delete a shared item in ZedLink before adding more."
            case .invalid: "Share a single photo, a web link or plain text up to 3,000 UTF-8 bytes."
            }
        }
    }

    private let directory: URL

    init(root: URL? = nil) throws {
        guard let group = root ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.dev.zedlink.app") else { throw Failure.unavailable }
        directory = group.appendingPathComponent("SharedDrafts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var folder = directory
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("draft")
    }

    func items(now: Date = Date()) throws -> [SharedDraft] {
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        var entries: [SharedDraft] = []
        for url in urls where url.pathExtension == "draft" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_500_000 else { continue }
            let data = try Data(contentsOf: url)
            guard let item = try? JSONDecoder().decode(SharedDraft.self, from: data), item.id == id, item.valid,
                  now.timeIntervalSince(item.created) < 86400 else {
                try remove(id)
                continue
            }
            entries.append(item)
        }
        return entries.sorted { $0.created > $1.created }
    }

    func save(_ item: SharedDraft) throws {
        guard item.valid else { throw Failure.invalid }
        guard try items().count < 12 else { throw Failure.full }
        try JSONEncoder().encode(item).write(to: file(item.id), options: [.atomic, .completeFileProtection])
    }

    func remove(_ id: UUID) throws { try FileManager.default.removeItem(at: file(id)) }
}
