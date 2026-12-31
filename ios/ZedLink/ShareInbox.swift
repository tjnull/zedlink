import Foundation
import PDFKit

/// The extension can only stage a local draft. It has no access to device tokens.
struct SharedDraft: Codable, Identifiable, Equatable {
    let id: UUID
    let created: Date
    let text: String
    let jpeg: Data?
    let destination: String?

    init(text: String = "", jpeg: Data? = nil, destination: String? = nil, now: Date = Date()) {
        id = UUID()
        created = now
        self.text = text
        self.jpeg = jpeg
        self.destination = destination
    }

    var valid: Bool {
        let forbidden = text.unicodeScalars.contains {
            ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127
        }
        if let destination, destination.utf8.count > 160 || destination.rangeOfCharacter(from: .controlCharacters) != nil { return false }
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
            case .invalid: "Choose one photo, web link, text PDF, UTF-8 file or short message. Encrypted and scanned PDFs need a text export."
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

enum SharedDocument {
    static func read(_ url: URL, requireScope: Bool = false) -> SharedDraft? {
        guard url.isFileURL else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        guard access || !requireScope else { return nil }
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // A file provider can replace the contents at the same URL. Read the
        // current file's length from its handle, independent of URL metadata caches.
        var source = url
        source.removeAllCachedResourceValues()
        guard let info = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: source) else { return nil }
        defer { try? handle.close() }
        let data: Data
        do {
            let length = try handle.seekToEnd()
            guard length > 0, length <= 12 * 1024 * 1024 else { return nil }
            try handle.seek(toOffset: 0)
            guard let bytes = try handle.read(upToCount: Int(length) + 1),
                  bytes.count == Int(length) else { return nil }
            data = bytes
        } catch { return nil }
        if data.starts(with: Data("%PDF-".utf8)) {
            guard let pdf = PDFDocument(data: data), !pdf.isEncrypted, pdf.allowsCopying else { return nil }
            var text = ""
            for index in 0..<min(pdf.pageCount, 20) {
                text += (pdf.page(at: index)?.string ?? "") + "\n"
                if text.utf8.count > 2800 { break }
            }
            return excerpt(text, name: url.lastPathComponent, partial: pdf.pageCount > 20)
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return excerpt(text, name: url.lastPathComponent, partial: false)
    }

    static func excerpt(_ text: String, name: String, partial: Bool) -> SharedDraft? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var content = ""
        var count = 0
        for scalar in text.unicodeScalars {
            count += String(scalar).utf8.count
            if count > 2800 { break }
            content.unicodeScalars.append(scalar)
        }
        let title = name.utf8.count <= 100 ? name : "Shared file"
        let label = partial || count > 2800 ? "Excerpt from " : "File "
        let item = SharedDraft(text: label + title + "\n" + content)
        return item.valid ? item : nil
    }
}
