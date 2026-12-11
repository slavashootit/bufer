import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Small pictures of stored screenshots. Decoding a 5K PNG takes 40–180 ms, so it never happens on
/// the main thread: thumbnails are made in the background, kept in memory and as small JPEGs in
/// `thumbs/` next to the history, and made right after a copy so the panel opens with them ready.
enum Thumbnails {
    final class Thumb {
        let image: NSImage
        init(image: NSImage) { self.image = image }
    }

    static let maxPixels = 360
    private static let memory: NSCache<NSString, Thumb> = {
        let cache = NSCache<NSString, Thumb>()
        cache.countLimit = 600
        return cache
    }()
    private static let sizes = NSCache<NSString, NSValue>()
    private static let queue = DispatchQueue(label: "bufer.thumbs", qos: .userInitiated, attributes: .concurrent)
    /// Set once at launch: Application Support/Bufer/thumbs.
    nonisolated(unsafe) static var folder: URL?

    /// Already in memory: no work at all.
    static func cached(_ path: String) -> Thumb? {
        memory.object(forKey: path as NSString)
    }

    /// From memory, the disk cache or the original, off the main thread.
    static func load(_ path: String) async -> Thumb? {
        if let hit = cached(path) { return hit }
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: make(path)) }
        }
    }

    /// Prepares the thumbnail of a fresh copy in the background.
    static func prepare(_ path: String) {
        queue.async { _ = make(path) }
    }

    /// The thumbnail if it can be had without decoding the original (memory or disk cache).
    /// For places that must answer at once, such as the menu bar menu.
    static func quick(_ path: String) -> NSImage? {
        if let hit = cached(path) { return hit.image }
        guard let file = diskURL(for: path), let image = NSImage(contentsOf: file) else { return nil }
        memory.setObject(Thumb(image: image), forKey: path as NSString)
        return image
    }

    /// Width × height of the original, from the file header only (no decoding).
    static func pixelSize(_ path: String) -> CGSize? {
        if let known = sizes.object(forKey: path as NSString) { return known.sizeValue }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let size = CGSize(width: w, height: h)
        sizes.setObject(NSValue(size: size), forKey: path as NSString)
        return size
    }

    /// Removes cached thumbnails whose picture is gone.
    static func sweep(imagesFolder: URL) {
        guard let folder else { return }
        queue.async {
            let thumbs = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let images = Set((try? FileManager.default.contentsOfDirectory(atPath: imagesFolder.path)) ?? [])
            for name in thumbs where !images.contains((name as NSString).deletingPathExtension) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    private static func diskURL(for path: String) -> URL? {
        folder?.appendingPathComponent((path as NSString).lastPathComponent + ".jpg")
    }

    private static func make(_ path: String) -> Thumb? {
        if let hit = cached(path) { return hit }
        if let file = diskURL(for: path), let image = NSImage(contentsOf: file) {
            let thumb = Thumb(image: image)
            memory.setObject(thumb, forKey: path as NSString)
            return thumb
        }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if let file = diskURL(for: path),
           (try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
           let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        let thumb = Thumb(image: NSImage(cgImage: cg, size: .zero))
        memory.setObject(thumb, forKey: path as NSString)
        return thumb
    }

    /// A large but not full-size picture for the preview: decoded in the background.
    static func preview(_ path: String, maxPixels: Int = 2400) async -> NSImage? {
        await withCheckedContinuation { done in
            queue.async {
                guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
                    return done.resume(returning: nil)
                }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                ]
                let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                done.resume(returning: cg.map { NSImage(cgImage: $0, size: .zero) })
            }
        }
    }
}

/// Loads one picture in the background for a view. (`@State` needs a macro plugin that the
/// Command Line Tools lack, so views keep their loaders as `@StateObject`.)
@MainActor
final class PictureLoader: ObservableObject {
    @Published var image: NSImage?
    private var loadedKey: String?

    func thumb(_ path: String?) async {
        guard let path, loadedKey != path else { return }
        loadedKey = path
        image = Thumbnails.cached(path)?.image
        if image == nil { image = await Thumbnails.load(path)?.image }
    }

    func preview(_ path: String?) async {
        guard let path, loadedKey != "p:" + path else { return }
        loadedKey = "p:" + path
        image = Thumbnails.cached(path)?.image
        if let big = await Thumbnails.preview(path) { image = big }
    }
}

/// A stored picture that appears as soon as its thumbnail is ready, without holding up the list.
struct ThumbImage: View {
    let path: String?
    var contentMode: ContentMode = .fit
    @StateObject private var loader = PictureLoader()

    var body: some View {
        Group {
            if let image = loader.image ?? path.flatMap({ Thumbnails.cached($0)?.image }) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color.primary.opacity(0.05))
            }
        }
        .task(id: path) { await loader.thumb(path) }
    }
}
