import AppKit

/// Keeps decoded attachments in memory while they are being shown.
@MainActor
final class ImageCache {
    let store: AttachmentStore
    private let images = NSCache<NSString, NSImage>()
    private let thumbnails = NSCache<NSString, NSImage>()

    init(store: AttachmentStore) {
        self.store = store
        images.countLimit = 40
        thumbnails.countLimit = 400
    }

    func image(at url: URL) -> NSImage? {
        let key = url.lastPathComponent as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        images.setObject(image, forKey: key)
        return image
    }

    func size(of url: URL) -> CGSize? {
        image(at: url)?.size
    }

    func thumbnail(for name: String) -> NSImage? {
        if let cached = thumbnails.object(forKey: name as NSString) { return cached }
        guard let decoded = store.thumbnail(for: name, maxPixelSize: 360) else { return nil }
        let image = NSImage(cgImage: decoded, size: .zero)
        thumbnails.setObject(image, forKey: name as NSString)
        return image
    }
}
