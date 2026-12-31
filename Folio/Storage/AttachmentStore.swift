import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Stores files under their content hash, so identical files are kept once and never change.
struct AttachmentStore: Sendable {
    static let pathPrefix = "attachments/"

    let folder: URL

    /// Saves the data if needed and returns its stored file name.
    @discardableResult
    func save(_ data: Data, fileExtension: String) throws -> String {
        let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        let safeExtension = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let name = safeExtension.isEmpty ? digest : "\(digest).\(safeExtension)"
        let destination = folder.appending(path: name)
        if !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            try data.write(to: destination, options: .atomic)
        }
        return name
    }

    func url(for name: String) -> URL {
        folder.appending(path: name)
    }

    /// Resolves `attachments/<name>` links. Anything that points outside the folder is rejected.
    func url(forMarkdownPath path: String) -> URL? {
        guard let name = Self.name(fromMarkdownPath: path) else { return nil }
        return url(for: name)
    }

    static func markdownPath(for name: String) -> String { pathPrefix + name }

    static func name(fromMarkdownPath path: String) -> String? {
        guard path.hasPrefix(pathPrefix) else { return nil }
        let name = String(path.dropFirst(pathPrefix.count))
        return name.isEmpty || name.contains("/") || name.hasPrefix(".") ? nil : name
    }

    static func markdown(forStoredName name: String, originalName: String) -> String {
        let label = originalName
            .replacing("[", with: "(")
            .replacing("]", with: ")")
            .replacing("\n", with: " ")
        let isImage = UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) ?? false
        return "\(isImage ? "!" : "")[\(label)](\(markdownPath(for: name)))"
    }

    /// Decodes a reduced version of an image without loading it at full size.
    func thumbnail(for name: String, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url(for: name) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
