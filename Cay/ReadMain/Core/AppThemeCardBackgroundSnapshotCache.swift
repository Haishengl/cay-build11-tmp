import UIKit

@MainActor
final class AppThemeCardBackgroundSnapshotCache {
    static let shared = AppThemeCardBackgroundSnapshotCache()

    private nonisolated struct Key: Hashable {
        let sourceIdentifier: ObjectIdentifier
        let layout: HighlightBackgroundImageLayout
        let imageMode: AppThemeCardBackgroundImageMode
        let pixelWidth: Int
        let pixelHeight: Int
        let displayScale: CGFloat

        var renderSize: CGSize {
            CGSize(
                width: CGFloat(pixelWidth) / displayScale,
                height: CGFloat(pixelHeight) / displayScale
            )
        }
    }

    private nonisolated final class CacheKey: NSObject {
        let value: Key

        init(_ value: Key) {
            self.value = value
        }

        override var hash: Int { value.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return value == other.value
        }
    }

    private final class Entry: NSObject {
        let snapshot: UIImage
        /// Keeps the identity-based key valid for the lifetime of the cached snapshot.
        let sourceImage: UIImage

        init(snapshot: UIImage, sourceImage: UIImage) {
            self.snapshot = snapshot
            self.sourceImage = sourceImage
        }
    }

    private let cache = NSCache<CacheKey, Entry>()

    init(countLimit: Int = 64, totalCostLimit: Int = 32 * 1024 * 1024) {
        cache.countLimit = max(countLimit, 1)
        cache.totalCostLimit = max(totalCostLimit, 1)
    }

    func snapshot(
        sourceImage: UIImage,
        layout: HighlightBackgroundImageLayout,
        imageMode: AppThemeCardBackgroundImageMode,
        cacheIdentifier: String?,
        size: CGSize,
        displayScale: CGFloat
    ) -> UIImage? {
        guard let key = makeKey(
            sourceImage: sourceImage,
            layout: layout,
            imageMode: imageMode,
            size: size,
            displayScale: displayScale
        ) else {
            return nil
        }

        let cacheKey = CacheKey(key)
        if let entry = cache.object(forKey: cacheKey) {
            return entry.snapshot
        }

        let snapshot = renderSnapshot(
            sourceImage: sourceImage,
            layout: layout,
            cacheIdentifier: cacheIdentifier,
            key: key
        )
        cache.setObject(
            Entry(snapshot: snapshot, sourceImage: sourceImage),
            forKey: cacheKey,
            cost: Self.memoryCost(pixelWidth: key.pixelWidth, pixelHeight: key.pixelHeight)
        )
        return snapshot
    }

    private func makeKey(
        sourceImage: UIImage,
        layout: HighlightBackgroundImageLayout,
        imageMode: AppThemeCardBackgroundImageMode,
        size: CGSize,
        displayScale: CGFloat
    ) -> Key? {
        guard size.width.isFinite,
              size.height.isFinite,
              displayScale.isFinite,
              size.width > 0,
              size.height > 0,
              displayScale > 0 else {
            return nil
        }

        let scaledWidth = (size.width * displayScale).rounded()
        let scaledHeight = (size.height * displayScale).rounded()
        guard scaledWidth.isFinite,
              scaledHeight.isFinite,
              scaledWidth <= CGFloat(Int.max),
              scaledHeight <= CGFloat(Int.max) else {
            return nil
        }

        let pixelWidth = Int(scaledWidth)
        let pixelHeight = Int(scaledHeight)
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        return Key(
            sourceIdentifier: ObjectIdentifier(sourceImage),
            layout: layout,
            imageMode: imageMode,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            displayScale: displayScale
        )
    }

    private func renderSnapshot(
        sourceImage: UIImage,
        layout: HighlightBackgroundImageLayout,
        cacheIdentifier: String?,
        key: Key
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = key.displayScale
        format.opaque = false

        return UIGraphicsImageRenderer(size: key.renderSize, format: format).image { rendererContext in
            let paint = HighlightBackgroundImagePaint(
                image: sourceImage,
                size: paintSize(for: key.imageMode),
                repeatMode: .noRepeat,
                position: CGPoint(x: 0.5, y: 0.5),
                layout: layout,
                cacheIdentifier: cacheIdentifier
            )
            paint.draw(
                in: CGRect(origin: .zero, size: key.renderSize),
                context: rendererContext.cgContext
            )
        }
    }

    private func paintSize(
        for imageMode: AppThemeCardBackgroundImageMode
    ) -> HighlightBackgroundImagePaint.Size {
        switch imageMode {
        case .nineSlice:
            return .nineSlice
        case .stretch:
            return .stretch
        case .cover:
            return .cover
        }
    }

    private static func memoryCost(pixelWidth: Int, pixelHeight: Int) -> Int {
        let (pixelCount, pixelOverflow) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        guard !pixelOverflow else { return Int.max }
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        return byteOverflow ? Int.max : byteCount
    }
}
