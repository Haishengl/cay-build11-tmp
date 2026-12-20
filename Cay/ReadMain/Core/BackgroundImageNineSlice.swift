import UIKit

// 九宫格背景图布局与绘制（卡片背景使用）

nonisolated struct HighlightBackgroundImageInsets: Codable, Equatable, Hashable {
    var top: CGFloat
    var left: CGFloat
    var bottom: CGFloat
    var right: CGFloat

    static let zero = HighlightBackgroundImageInsets(top: 0, left: 0, bottom: 0, right: 0)

    var horizontal: CGFloat {
        left + right
    }

    var vertical: CGFloat {
        top + bottom
    }

    var edgeInsets: UIEdgeInsets {
        UIEdgeInsets(top: top, left: left, bottom: bottom, right: right)
    }

    func clamped(minimum: CGFloat = 0, maximum: CGFloat) -> HighlightBackgroundImageInsets {
        HighlightBackgroundImageInsets(
            top: min(max(top, minimum), maximum),
            left: min(max(left, minimum), maximum),
            bottom: min(max(bottom, minimum), maximum),
            right: min(max(right, minimum), maximum)
        )
    }
}

nonisolated struct HighlightBackgroundImageLayout: Codable, Equatable, Hashable {
    var sliceInsets: HighlightBackgroundImageInsets
    var contentInsets: HighlightBackgroundImageInsets
    var horizontalScale: CGFloat
    var verticalScale: CGFloat
    var horizontalOffset: CGFloat
    var verticalOffset: CGFloat
    var opacity: CGFloat

    static let `default` = HighlightBackgroundImageLayout(
        sliceInsets: HighlightBackgroundImageInsets(top: 4, left: 8, bottom: 4, right: 8),
        contentInsets: HighlightBackgroundImageInsets(top: 2, left: 4, bottom: 2, right: 4),
        horizontalScale: 1,
        verticalScale: 1,
        horizontalOffset: 0,
        verticalOffset: 0,
        opacity: 1
    )

    private enum CodingKeys: String, CodingKey {
        case sliceInsets
        case contentInsets
        case horizontalScale
        case verticalScale
        case horizontalOffset
        case verticalOffset
        case opacity
    }

    init(
        sliceInsets: HighlightBackgroundImageInsets,
        contentInsets: HighlightBackgroundImageInsets,
        horizontalScale: CGFloat,
        verticalScale: CGFloat,
        horizontalOffset: CGFloat = 0,
        verticalOffset: CGFloat,
        opacity: CGFloat
    ) {
        self.sliceInsets = sliceInsets
        self.contentInsets = contentInsets
        self.horizontalScale = horizontalScale
        self.verticalScale = verticalScale
        self.horizontalOffset = horizontalOffset
        self.verticalOffset = verticalOffset
        self.opacity = opacity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sliceInsets = try container.decodeIfPresent(
            HighlightBackgroundImageInsets.self,
            forKey: .sliceInsets
        ) ?? .zero
        contentInsets = try container.decodeIfPresent(
            HighlightBackgroundImageInsets.self,
            forKey: .contentInsets
        ) ?? .zero
        horizontalScale = try container.decodeIfPresent(CGFloat.self, forKey: .horizontalScale) ?? 1
        verticalScale = try container.decodeIfPresent(CGFloat.self, forKey: .verticalScale) ?? 1
        horizontalOffset = try container.decodeIfPresent(CGFloat.self, forKey: .horizontalOffset) ?? 0
        verticalOffset = try container.decodeIfPresent(CGFloat.self, forKey: .verticalOffset) ?? 0
        opacity = try container.decodeIfPresent(CGFloat.self, forKey: .opacity) ?? 1
    }

    static func centeredStretchRegion(for image: UIImage?) -> HighlightBackgroundImageLayout {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return .default
        }

        let size = image.size
        let left = floor(size.width / 2)
        let top = floor(size.height / 2)
        return HighlightBackgroundImageLayout(
            sliceInsets: HighlightBackgroundImageInsets(
                top: top,
                left: left,
                bottom: max(size.height - top - 1, 0),
                right: max(size.width - left - 1, 0)
            ),
            contentInsets: HighlightBackgroundImageLayout.default.contentInsets,
            horizontalScale: 1,
            verticalScale: 1,
            horizontalOffset: 0,
            verticalOffset: 0,
            opacity: 1
        )
    }

    var clampedOpacity: CGFloat {
        min(max(opacity, 0), 1)
    }

    var clampedHorizontalScale: CGFloat {
        min(max(horizontalScale, 0.1), 4)
    }

    var clampedVerticalScale: CGFloat {
        min(max(verticalScale, 0.1), 4)
    }

    func backgroundPreviewRect(around contentRect: CGRect) -> CGRect {
        var rect = CGRect(
            x: contentRect.minX - contentInsets.left,
            y: contentRect.minY - contentInsets.top,
            width: contentRect.width + contentInsets.horizontal,
            height: contentRect.height + contentInsets.vertical
        )

        let scaledWidth = max(rect.width * clampedHorizontalScale, 1)
        let scaledHeight = max(rect.height * clampedVerticalScale, 1)
        rect.origin.x -= (scaledWidth - rect.width) / 2
        rect.origin.y -= (scaledHeight - rect.height) / 2
        rect.origin.x += horizontalOffset
        rect.origin.y += verticalOffset
        rect.size.width = scaledWidth
        rect.size.height = scaledHeight
        return rect
    }

    func normalizedSliceInsets(forImageSize imageSize: CGSize) -> HighlightBackgroundImageInsets {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        var insets = sliceInsets.clampedForNineSlice(imageSize: imageSize)

        if insets.horizontal > imageSize.width {
            let scale = imageSize.width / insets.horizontal
            insets.left *= scale
            insets.right *= scale
        }
        if insets.vertical > imageSize.height {
            let scale = imageSize.height / insets.vertical
            insets.top *= scale
            insets.bottom *= scale
        }

        return insets
    }

    func destinationSliceInsets(
        forImageSize imageSize: CGSize,
        destinationSize: CGSize
    ) -> HighlightBackgroundImageInsets {
        let sourceInsets = normalizedSliceInsets(forImageSize: imageSize)
        let scale = destinationSliceScale(
            forImageSize: imageSize,
            destinationSize: destinationSize
        )
        return HighlightBackgroundImageInsets(
            top: sourceInsets.top * scale,
            left: sourceInsets.left * scale,
            bottom: sourceInsets.bottom * scale,
            right: sourceInsets.right * scale
        )
    }

    func destinationSliceScale(
        forImageSize imageSize: CGSize,
        destinationSize: CGSize
    ) -> CGFloat {
        guard destinationSize.width > 0, destinationSize.height > 0 else {
            return 0
        }

        let sourceInsets = normalizedSliceInsets(forImageSize: imageSize)
        var scale: CGFloat = 1
        if sourceInsets.horizontal > destinationSize.width, sourceInsets.horizontal > 0 {
            scale = min(scale, destinationSize.width / sourceInsets.horizontal)
        }
        if sourceInsets.vertical > destinationSize.height, sourceInsets.vertical > 0 {
            scale = min(scale, destinationSize.height / sourceInsets.vertical)
        }
        return min(max(scale, 0), 1)
    }

    func movingBackgroundPreview(by translation: CGSize) -> HighlightBackgroundImageLayout {
        var layout = self
        layout.horizontalOffset += translation.width
        layout.verticalOffset += translation.height
        return layout
    }

    func fittingBackgroundPreview(
        to targetRect: CGRect,
        around contentRect: CGRect
    ) -> HighlightBackgroundImageLayout {
        let contentWidth = max(contentRect.width, 1)
        let contentHeight = max(contentRect.height, 1)
        let targetWidth = max(targetRect.width, contentWidth * 0.1)
        let targetHeight = max(targetRect.height, contentHeight * 0.1)

        var layout = self
        if targetWidth >= contentWidth {
            let horizontalInset = (targetWidth - contentWidth) / 2
            layout.contentInsets.left = horizontalInset
            layout.contentInsets.right = horizontalInset
            layout.horizontalScale = 1
        } else {
            layout.contentInsets.left = 0
            layout.contentInsets.right = 0
            layout.horizontalScale = min(max(targetWidth / contentWidth, 0.1), 4)
        }

        if targetHeight >= contentHeight {
            let verticalInset = (targetHeight - contentHeight) / 2
            layout.contentInsets.top = verticalInset
            layout.contentInsets.bottom = verticalInset
            layout.verticalScale = 1
        } else {
            layout.contentInsets.top = 0
            layout.contentInsets.bottom = 0
            layout.verticalScale = min(max(targetHeight / contentHeight, 0.1), 4)
        }

        layout.horizontalOffset = targetRect.midX - contentRect.midX
        layout.verticalOffset = targetRect.midY - contentRect.midY
        return layout
    }

    func resizingBackgroundPreview(
        handle: HighlightBackgroundImagePreviewResizeHandle,
        by translation: CGSize,
        around contentRect: CGRect
    ) -> HighlightBackgroundImageLayout {
        var rect = backgroundPreviewRect(around: contentRect)
        let minimumWidth = max(contentRect.width * 0.1, 1)
        let minimumHeight = max(contentRect.height * 0.1, 1)

        switch handle {
        case .top:
            rect = rect.resized(top: translation.height, minimumHeight: minimumHeight)
        case .left:
            rect = rect.resized(left: translation.width, minimumWidth: minimumWidth)
        case .bottom:
            rect.size.height = max(rect.height + translation.height, minimumHeight)
        case .right:
            rect.size.width = max(rect.width + translation.width, minimumWidth)
        case .topLeft:
            rect = rect.resized(left: translation.width, minimumWidth: minimumWidth)
            rect = rect.resized(top: translation.height, minimumHeight: minimumHeight)
        case .topRight:
            rect.size.width = max(rect.width + translation.width, minimumWidth)
            rect = rect.resized(top: translation.height, minimumHeight: minimumHeight)
        case .bottomLeft:
            rect = rect.resized(left: translation.width, minimumWidth: minimumWidth)
            rect.size.height = max(rect.height + translation.height, minimumHeight)
        case .bottomRight:
            rect.size.width = max(rect.width + translation.width, minimumWidth)
            rect.size.height = max(rect.height + translation.height, minimumHeight)
        }
        return fittingBackgroundPreview(to: rect, around: contentRect)
    }

    func updatingSliceProtection(
        edge: HighlightBackgroundImageSliceProtectionEdge,
        translation: CGSize,
        imageSize: CGSize,
        imageRect: CGRect
    ) -> HighlightBackgroundImageLayout {
        guard imageSize.width > 0,
              imageSize.height > 0,
              imageRect.width > 0,
              imageRect.height > 0 else {
            return self
        }

        var layout = self
        let xDelta = translation.width * imageSize.width / imageRect.width
        let yDelta = translation.height * imageSize.height / imageRect.height
        var insets = normalizedSliceInsets(forImageSize: imageSize)

        switch edge {
        case .left:
            insets.left += xDelta
        case .right:
            insets.right -= xDelta
        case .top:
            insets.top += yDelta
        case .bottom:
            insets.bottom -= yDelta
        }

        layout.sliceInsets = insets.clampedForNineSlice(imageSize: imageSize)
        return layout
    }

    func updatingRenderedSliceProtection(
        edge: HighlightBackgroundImageSliceProtectionEdge,
        translation: CGSize,
        imageSize: CGSize,
        destinationSize: CGSize
    ) -> HighlightBackgroundImageLayout {
        guard imageSize.width > 0,
              imageSize.height > 0,
              destinationSize.width > 0,
              destinationSize.height > 0 else {
            return self
        }

        let scale = destinationSliceScale(
            forImageSize: imageSize,
            destinationSize: destinationSize
        )
        guard scale > 0 else { return self }
        let sourceTranslation = CGSize(
            width: translation.width / scale,
            height: translation.height / scale
        )

        return updatingSliceProtection(
            edge: edge,
            translation: sourceTranslation,
            imageSize: imageSize,
            imageRect: CGRect(origin: .zero, size: imageSize)
        )
    }

    func sliceProtectionControlCenters(
        imageSize: CGSize,
        backgroundRect: CGRect,
        canvasSize: CGSize
    ) -> HighlightBackgroundImageSliceProtectionControlCenters {
        let destinationInsets = destinationSliceInsets(
            forImageSize: imageSize,
            destinationSize: backgroundRect.size
        )
        let leftX = backgroundRect.minX + destinationInsets.left
        let rightX = backgroundRect.maxX - destinationInsets.right
        let topY = backgroundRect.minY + destinationInsets.top
        let bottomY = backgroundRect.maxY - destinationInsets.bottom
        let clearance: CGFloat = 34
        let margin: CGFloat = 26

        return HighlightBackgroundImageSliceProtectionControlCenters(
            top: CGPoint(
                x: clamped(backgroundRect.minX - clearance, minimum: margin, maximum: canvasSize.width - margin),
                y: clamped(topY, minimum: margin, maximum: canvasSize.height - margin)
            ),
            left: CGPoint(
                x: clamped(leftX, minimum: margin, maximum: canvasSize.width - margin),
                y: clamped(backgroundRect.minY - clearance, minimum: margin, maximum: canvasSize.height - margin)
            ),
            bottom: CGPoint(
                x: clamped(backgroundRect.maxX + clearance, minimum: margin, maximum: canvasSize.width - margin),
                y: clamped(bottomY, minimum: margin, maximum: canvasSize.height - margin)
            ),
            right: CGPoint(
                x: clamped(rightX, minimum: margin, maximum: canvasSize.width - margin),
                y: clamped(backgroundRect.maxY + clearance, minimum: margin, maximum: canvasSize.height - margin)
            )
        )
    }
}

private nonisolated extension CGRect {
    func resized(left delta: CGFloat, minimumWidth: CGFloat) -> CGRect {
        let oldMaxX = maxX
        let newWidth = max(width - delta, minimumWidth)
        return CGRect(x: oldMaxX - newWidth, y: minY, width: newWidth, height: height)
    }

    func resized(top delta: CGFloat, minimumHeight: CGFloat) -> CGRect {
        let oldMaxY = maxY
        let newHeight = max(height - delta, minimumHeight)
        return CGRect(x: minX, y: oldMaxY - newHeight, width: width, height: newHeight)
    }
}

nonisolated private func clamped(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
    let lowerBound = min(minimum, maximum)
    let upperBound = max(minimum, maximum)
    return min(max(value, lowerBound), upperBound)
}

nonisolated enum HighlightBackgroundImagePreviewResizeHandle: CaseIterable {
    case top
    case left
    case bottom
    case right
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

nonisolated enum HighlightBackgroundImageSliceProtectionEdge: CaseIterable, Hashable {
    case top
    case left
    case bottom
    case right
}

nonisolated struct HighlightBackgroundImageSliceProtectionControlCenters: Equatable {
    var top: CGPoint
    var left: CGPoint
    var bottom: CGPoint
    var right: CGPoint

    func center(for edge: HighlightBackgroundImageSliceProtectionEdge) -> CGPoint {
        switch edge {
        case .top:
            return top
        case .left:
            return left
        case .bottom:
            return bottom
        case .right:
            return right
        }
    }
}

private nonisolated extension HighlightBackgroundImageInsets {
    func clampedForNineSlice(imageSize: CGSize) -> HighlightBackgroundImageInsets {
        var insets = clamped(maximum: max(imageSize.width, imageSize.height))
        let minimumCenterWidth = min(max(imageSize.width, 0), 1)
        let minimumCenterHeight = min(max(imageSize.height, 0), 1)

        if insets.horizontal > imageSize.width - minimumCenterWidth {
            let available = max(imageSize.width - minimumCenterWidth, 0)
            let scale = insets.horizontal > 0 ? available / insets.horizontal : 0
            insets.left *= scale
            insets.right *= scale
        }

        if insets.vertical > imageSize.height - minimumCenterHeight {
            let available = max(imageSize.height - minimumCenterHeight, 0)
            let scale = insets.vertical > 0 ? available / insets.vertical : 0
            insets.top *= scale
            insets.bottom *= scale
        }

        return insets
    }
}

// MARK: - 九宫格 slice 缓存

nonisolated struct HighlightImageSliceCacheKey: Hashable, Sendable {
    let cacheIdentifier: String
    let pixelMinX: Int
    let pixelMinY: Int
    let pixelWidth: Int
    let pixelHeight: Int
}

nonisolated final class HighlightImageSliceCache: @unchecked Sendable {
    static let shared = HighlightImageSliceCache(maxEntries: 64)

    private let cache: LRUCache<HighlightImageSliceCacheKey, UIImage>

    init(maxEntries: Int) { cache = LRUCache(maxSize: maxEntries) }
    func get(_ key: HighlightImageSliceCacheKey) -> UIImage? { cache.get(key) }
    func put(_ key: HighlightImageSliceCacheKey, value: UIImage) { cache.put(key, value: value) }
    func clear() { cache.clear() }
}

nonisolated struct HighlightBackgroundImagePaint {
    enum Size: Equatable {
        case stretch
        case nineSlice
        case cover
        case contain
        case auto
    }

    enum RepeatMode: Equatable {
        case repeatXY
        case noRepeat
        case repeatX
        case repeatY
    }

    let image: UIImage
    let size: Size
    let repeatMode: RepeatMode
    let position: CGPoint
    let layout: HighlightBackgroundImageLayout
    let cacheIdentifier: String?

    init(
        image: UIImage,
        size: Size,
        repeatMode: RepeatMode,
        position: CGPoint,
        layout: HighlightBackgroundImageLayout = .default,
        cacheIdentifier: String? = nil
    ) {
        self.image = image
        self.size = size
        self.repeatMode = repeatMode
        self.position = position
        self.layout = layout
        self.cacheIdentifier = cacheIdentifier
    }

    func drawingRect(for contentRect: CGRect) -> CGRect {
        layout.backgroundPreviewRect(around: contentRect)
    }

    func draw(in rect: CGRect, context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        let tileSize = resolvedTileSize(in: rect)
        guard tileSize.width > 0, tileSize.height > 0 else { return }

        let origin = CGPoint(
            x: rect.minX + (rect.width - tileSize.width) * clamped(position.x),
            y: rect.minY + (rect.height - tileSize.height) * clamped(position.y)
        )
        let baseTileRect = CGRect(origin: origin, size: tileSize)

        switch repeatMode {
        case .noRepeat:
            drawImage(in: baseTileRect)
        case .repeatXY:
            drawRepeated(baseTileRect, repeatX: true, repeatY: true, clippedTo: rect)
        case .repeatX:
            drawRepeated(baseTileRect, repeatX: true, repeatY: false, clippedTo: rect)
        case .repeatY:
            drawRepeated(baseTileRect, repeatX: false, repeatY: true, clippedTo: rect)
        }
    }

    private func resolvedTileSize(in rect: CGRect) -> CGSize {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }

        switch size {
        case .stretch:
            return rect.size
        case .nineSlice:
            return rect.size
        case .cover:
            let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
            return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        case .contain:
            let scale = min(rect.width / imageSize.width, rect.height / imageSize.height)
            return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        case .auto:
            return imageSize
        }
    }

    private func drawImage(in rect: CGRect) {
        guard size == .nineSlice else {
            image.draw(in: rect, blendMode: .normal, alpha: layout.clampedOpacity)
            return
        }

        guard image.cgImage != nil else {
            image.draw(in: rect, blendMode: .normal, alpha: layout.clampedOpacity)
            return
        }

        drawNineSlice(in: rect)
    }

    private func drawNineSlice(in rect: CGRect) {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return }

        let sourceInsets = layout.normalizedSliceInsets(forImageSize: imageSize)
        let destinationInsets = layout.destinationSliceInsets(
            forImageSize: imageSize,
            destinationSize: rect.size
        )

        let sourceColumns = segments(
            leading: sourceInsets.left,
            trailing: sourceInsets.right,
            length: imageSize.width
        )
        let sourceRows = segments(
            leading: sourceInsets.top,
            trailing: sourceInsets.bottom,
            length: imageSize.height
        )
        let destinationColumns = segments(
            leading: destinationInsets.left,
            trailing: destinationInsets.right,
            length: rect.width
        )
        let destinationRows = segments(
            leading: destinationInsets.top,
            trailing: destinationInsets.bottom,
            length: rect.height
        )

        for row in 0..<3 {
            for column in 0..<3 {
                let sourceRect = CGRect(
                    x: sourceColumns[column].location,
                    y: sourceRows[row].location,
                    width: sourceColumns[column].length,
                    height: sourceRows[row].length
                )
                let destinationRect = CGRect(
                    x: rect.minX + destinationColumns[column].location,
                    y: rect.minY + destinationRows[row].location,
                    width: destinationColumns[column].length,
                    height: destinationRows[row].length
                )
                drawImageSlice(
                    from: sourceRect,
                    in: destinationRect,
                    mode: sliceDrawMode(row: row, column: column)
                )
            }
        }
    }

    private enum SliceDrawMode {
        case stretch
        case tileX
        case tileY
    }

    private func sliceDrawMode(row: Int, column: Int) -> SliceDrawMode {
        if row == 1 && column != 1 {
            return .tileY
        }
        if column == 1 && row != 1 {
            return .tileX
        }
        return .stretch
    }

    private func segments(leading: CGFloat, trailing: CGFloat, length: CGFloat) -> [(location: CGFloat, length: CGFloat)] {
        let leadingLength = min(max(leading, 0), max(length, 0))
        let trailingLength = min(max(trailing, 0), max(length - leadingLength, 0))
        let centerLength = max(length - leadingLength - trailingLength, 0)
        return [
            (0, leadingLength),
            (leadingLength, centerLength),
            (leadingLength + centerLength, trailingLength)
        ]
    }

    private func drawImageSlice(
        from sourceRect: CGRect,
        in destinationRect: CGRect,
        mode: SliceDrawMode = .stretch
    ) {
        guard sourceRect.width > 0,
              sourceRect.height > 0,
              destinationRect.width > 0,
              destinationRect.height > 0,
              let cgImage = image.cgImage else {
            return
        }

        let scaleX = CGFloat(cgImage.width) / image.size.width
        let scaleY = CGFloat(cgImage.height) / image.size.height
        let pixelRect = CGRect(
            x: sourceRect.minX * scaleX,
            y: sourceRect.minY * scaleY,
            width: sourceRect.width * scaleX,
            height: sourceRect.height * scaleY
        ).integral

        let sliceImage: UIImage
        if let identifier = cacheIdentifier, !identifier.isEmpty {
            let key = HighlightImageSliceCacheKey(
                cacheIdentifier: identifier,
                pixelMinX: Int(pixelRect.minX),
                pixelMinY: Int(pixelRect.minY),
                pixelWidth: Int(pixelRect.width),
                pixelHeight: Int(pixelRect.height)
            )
            if let cached = HighlightImageSliceCache.shared.get(key) {
                sliceImage = cached
            } else {
                guard let croppedImage = cgImage.cropping(to: pixelRect) else { return }
                let newSlice = UIImage(
                    cgImage: croppedImage,
                    scale: image.scale,
                    orientation: image.imageOrientation
                )
                HighlightImageSliceCache.shared.put(key, value: newSlice)
                sliceImage = newSlice
            }
        } else {
            guard let croppedImage = cgImage.cropping(to: pixelRect) else { return }
            sliceImage = UIImage(
                cgImage: croppedImage,
                scale: image.scale,
                orientation: image.imageOrientation
            )
        }
        drawCroppedImage(sliceImage, in: destinationRect, sourceSize: sourceRect.size, mode: mode)
    }

    private func drawCroppedImage(
        _ sliceImage: UIImage,
        in destinationRect: CGRect,
        sourceSize: CGSize,
        mode: SliceDrawMode
    ) {
        switch mode {
        case .stretch:
            sliceImage.draw(in: destinationRect, blendMode: .normal, alpha: layout.clampedOpacity)
        case .tileX:
            let tileWidth = min(max(sourceSize.width, 1), destinationRect.width)
            drawTiledImage(
                sliceImage,
                in: destinationRect,
                tileSize: CGSize(width: tileWidth, height: destinationRect.height)
            )
        case .tileY:
            let tileHeight = min(max(sourceSize.height, 1), destinationRect.height)
            drawTiledImage(
                sliceImage,
                in: destinationRect,
                tileSize: CGSize(width: destinationRect.width, height: tileHeight)
            )
        }
    }

    private func drawTiledImage(
        _ sliceImage: UIImage,
        in destinationRect: CGRect,
        tileSize: CGSize
    ) {
        guard let context = UIGraphicsGetCurrentContext(),
              tileSize.width > 0,
              tileSize.height > 0 else {
            return
        }

        context.saveGState()
        context.clip(to: destinationRect)

        var y = destinationRect.minY
        while y < destinationRect.maxY {
            var x = destinationRect.minX
            while x < destinationRect.maxX {
                sliceImage.draw(
                    in: CGRect(x: x, y: y, width: tileSize.width, height: tileSize.height),
                    blendMode: .normal,
                    alpha: layout.clampedOpacity
                )
                x += tileSize.width
            }
            y += tileSize.height
        }

        context.restoreGState()
    }

    private func drawRepeated(
        _ baseTileRect: CGRect,
        repeatX: Bool,
        repeatY: Bool,
        clippedTo rect: CGRect
    ) {
        guard baseTileRect.width > 0, baseTileRect.height > 0 else { return }

        var startX = baseTileRect.minX
        if repeatX {
            while startX > rect.minX {
                startX -= baseTileRect.width
            }
        }

        var startY = baseTileRect.minY
        if repeatY {
            while startY > rect.minY {
                startY -= baseTileRect.height
            }
        }

        let endX = repeatX ? rect.maxX : baseTileRect.maxX
        let endY = repeatY ? rect.maxY : baseTileRect.maxY
        var y = startY
        while y < endY {
            var x = startX
            while x < endX {
                drawImage(in: CGRect(x: x, y: y, width: baseTileRect.width, height: baseTileRect.height))
                if !repeatX { break }
                x += baseTileRect.width
            }
            if !repeatY { break }
            y += baseTileRect.height
        }
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}
