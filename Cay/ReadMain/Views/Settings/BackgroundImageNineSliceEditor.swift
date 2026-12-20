import SwiftUI
import UIKit

// 九宫格背景图编辑与预览组件（卡片背景使用）

struct HighlightBackgroundImageRenderView: UIViewRepresentable {
    let image: UIImage
    let layout: HighlightBackgroundImageLayout

    func makeUIView(context: Context) -> RenderView {
        let view = RenderView()
        view.backgroundColor = .clear
        view.isOpaque = false
        return view
    }

    func updateUIView(_ uiView: RenderView, context: Context) {
        uiView.image = image
        uiView.layout = layout
    }

    final class RenderView: UIView {
        var image: UIImage? {
            didSet { setNeedsDisplay() }
        }
        var layout: HighlightBackgroundImageLayout = .default {
            didSet { setNeedsDisplay() }
        }

        override func draw(_ rect: CGRect) {
            guard let image, let context = UIGraphicsGetCurrentContext() else { return }
            let paint = HighlightBackgroundImagePaint(
                image: image,
                size: .nineSlice,
                repeatMode: .noRepeat,
                position: CGPoint(x: 0.5, y: 0.5),
                layout: layout
            )
            paint.draw(in: bounds, context: context)
        }
    }
}

struct HighlightBackgroundImageVisualEditor: View {
    let image: UIImage
    @Binding var layout: HighlightBackgroundImageLayout
    let text: String
    let font: UIFont
    let foregroundColor: UIColor
    var onCommit: (() -> Void)?

    @State private var editMode: SliceStretchEditMode = .all
    @State private var stretchStartLayout: HighlightBackgroundImageLayout?
    @State private var stretchStartGeometry: StretchSelectionGeometry?
    @State private var stretchStartInteraction: StretchDragInteraction?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                editorLabel("9-Slice 拉伸")
                Spacer()
                Picker("拉伸模式", selection: $editMode) {
                    ForEach(SliceStretchEditMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }

            stretchSourceEditor
                .frame(height: 180)

            editorLabel("预览")
            previewEditor
                .frame(height: 132)
        }
    }

    private func editorLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .appThemeText(.secondary)
    }

    private var stretchSourceEditor: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let geometry = stretchSelectionGeometry(in: size)

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.08))
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)

                CanvasGrid()
                    .stroke(Color.secondary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)

                Image(uiImage: image)
                    .resizable()
                    .frame(width: geometry.imageRect.width, height: geometry.imageRect.height)
                    .position(x: geometry.imageRect.midX, y: geometry.imageRect.midY)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.24), lineWidth: 1)
                    .frame(width: geometry.imageRect.width, height: geometry.imageRect.height)
                    .position(x: geometry.imageRect.midX, y: geometry.imageRect.midY)
                    .allowsHitTesting(false)

                stretchSelectionOverlay(geometry)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(stretchCanvasGesture(geometry: geometry))
            .clipped()
        }
    }

    private var previewEditor: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let geometry = previewGeometry(in: size)

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.08))
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)

                CanvasGrid()
                    .stroke(Color.secondary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)

                renderedBackground(
                    sourceRect: geometry.sourceBackgroundRect,
                    displayRect: geometry.displayBackgroundRect,
                    previewScale: geometry.previewScale
                )

                Text(text)
                    .font(.system(size: font.pointSize))
                    .lineLimit(1)
                    .foregroundStyle(Color(uiColor: foregroundColor))
                    .frame(width: geometry.sourceTextRect.width, height: geometry.sourceTextRect.height)
                    .scaleEffect(geometry.previewScale)
                    .position(x: geometry.displayTextRect.midX, y: geometry.displayTextRect.midY)
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                    .frame(width: geometry.displayBackgroundRect.width, height: geometry.displayBackgroundRect.height)
                    .position(x: geometry.displayBackgroundRect.midX, y: geometry.displayBackgroundRect.midY)
                    .allowsHitTesting(false)
            }
            .clipped()
        }
    }

    @ViewBuilder
    private func renderedBackground(
        sourceRect: CGRect,
        displayRect: CGRect,
        previewScale: CGFloat
    ) -> some View {
        HighlightBackgroundImageRenderView(image: image, layout: layout)
            .frame(width: max(sourceRect.width, 1), height: max(sourceRect.height, 1))
            .scaleEffect(previewScale)
            .position(x: displayRect.midX, y: displayRect.midY)
            .allowsHitTesting(false)
    }

    private func stretchSelectionOverlay(_ geometry: StretchSelectionGeometry) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.green.opacity(0.16))
                .frame(width: geometry.selectionRect.width, height: geometry.selectionRect.height)
                .position(x: geometry.selectionRect.midX, y: geometry.selectionRect.midY)

            RoundedRectangle(cornerRadius: 1)
                .stroke(Color.green, lineWidth: 2)
                .frame(width: geometry.selectionRect.width, height: geometry.selectionRect.height)
                .position(x: geometry.selectionRect.midX, y: geometry.selectionRect.midY)

            if editMode.editsVerticalLines {
                stretchGuide(
                    from: CGPoint(x: geometry.leftX, y: geometry.verticalGuideRange.lowerBound),
                    to: CGPoint(x: geometry.leftX, y: geometry.verticalGuideRange.upperBound)
                )
                stretchGuide(
                    from: CGPoint(x: geometry.rightX, y: geometry.verticalGuideRange.lowerBound),
                    to: CGPoint(x: geometry.rightX, y: geometry.verticalGuideRange.upperBound)
                )
                stretchHandle(at: CGPoint(x: geometry.leftX, y: geometry.selectionRect.midY))
                stretchHandle(at: CGPoint(x: geometry.rightX, y: geometry.selectionRect.midY))
            }

            if editMode.editsHorizontalLines {
                stretchGuide(
                    from: CGPoint(x: geometry.horizontalGuideRange.lowerBound, y: geometry.topY),
                    to: CGPoint(x: geometry.horizontalGuideRange.upperBound, y: geometry.topY)
                )
                stretchGuide(
                    from: CGPoint(x: geometry.horizontalGuideRange.lowerBound, y: geometry.bottomY),
                    to: CGPoint(x: geometry.horizontalGuideRange.upperBound, y: geometry.bottomY)
                )
                stretchHandle(at: CGPoint(x: geometry.selectionRect.midX, y: geometry.topY))
                stretchHandle(at: CGPoint(x: geometry.selectionRect.midX, y: geometry.bottomY))
            }
        }
        .allowsHitTesting(false)
    }

    private func stretchGuide(from start: CGPoint, to end: CGPoint) -> some View {
        Path { path in
            path.move(to: start)
            path.addLine(to: end)
        }
        .stroke(Color.green, lineWidth: 2)
    }

    private func stretchHandle(at point: CGPoint) -> some View {
        Circle()
            .fill(Color.green)
            .frame(width: 18, height: 18)
            .position(point)
    }

    private func stretchCanvasGesture(geometry: StretchSelectionGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if stretchStartLayout == nil {
                    guard let interaction = stretchInteraction(
                        at: value.startLocation,
                        translation: value.translation,
                        geometry: geometry
                    ) else {
                        return
                    }
                    stretchStartInteraction = interaction
                    stretchStartGeometry = geometry
                    stretchStartLayout = layout
                }

                guard let startLayout = stretchStartLayout,
                      let startGeometry = stretchStartGeometry,
                      let interaction = stretchStartInteraction else { return }

                layout = updatedStretchLayout(
                    from: startLayout,
                    interaction: interaction,
                    translation: value.translation,
                    geometry: startGeometry
                )
            }
            .onEnded { _ in
                stretchStartLayout = nil
                stretchStartGeometry = nil
                stretchStartInteraction = nil
                onCommit?()
            }
    }

    private func stretchInteraction(
        at point: CGPoint,
        translation: CGSize,
        geometry: StretchSelectionGeometry
    ) -> StretchDragInteraction? {
        let tolerance: CGFloat = 30
        let rect = geometry.selectionRect
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else {
            return nil
        }

        let nearLeft = editMode.editsVerticalLines && abs(point.x - rect.minX) <= tolerance
        let nearRight = editMode.editsVerticalLines && abs(point.x - rect.maxX) <= tolerance
        let nearTop = editMode.editsHorizontalLines && abs(point.y - rect.minY) <= tolerance
        let nearBottom = editMode.editsHorizontalLines && abs(point.y - rect.maxY) <= tolerance
        if let collapsedInteraction = collapsedStretchInteraction(
            translation: translation,
            rect: rect,
            nearLeft: nearLeft,
            nearRight: nearRight,
            nearTop: nearTop,
            nearBottom: nearBottom
        ) {
            return collapsedInteraction
        }

        if nearTop && nearLeft { return .topLeft }
        if nearTop && nearRight { return .topRight }
        if nearBottom && nearLeft { return .bottomLeft }
        if nearBottom && nearRight { return .bottomRight }
        if nearTop { return .top }
        if nearBottom { return .bottom }
        if nearLeft { return .left }
        if nearRight { return .right }
        return .move
    }

    private func collapsedStretchInteraction(
        translation: CGSize,
        rect: CGRect,
        nearLeft: Bool,
        nearRight: Bool,
        nearTop: Bool,
        nearBottom: Bool
    ) -> StretchDragInteraction? {
        let collapsedThreshold: CGFloat = 8
        let motionThreshold: CGFloat = 1
        let collapsedWidth = editMode.editsVerticalLines && rect.width <= collapsedThreshold
        let collapsedHeight = editMode.editsHorizontalLines && rect.height <= collapsedThreshold
        guard collapsedWidth || collapsedHeight else { return nil }

        let dx = translation.width
        let dy = translation.height
        let absX = abs(dx)
        let absY = abs(dy)
        guard absX >= motionThreshold || absY >= motionThreshold else { return nil }

        switch editMode {
        case .vertical:
            guard collapsedWidth, absX >= motionThreshold else { return nil }
            return dx < 0 ? .left : .right
        case .horizontal:
            guard collapsedHeight, absY >= motionThreshold else { return nil }
            return dy < 0 ? .top : .bottom
        case .all:
            if collapsedWidth && collapsedHeight {
                if absX >= motionThreshold && absY >= motionThreshold {
                    if dy < 0 && dx < 0 { return .topLeft }
                    if dy < 0 && dx >= 0 { return .topRight }
                    if dy >= 0 && dx < 0 { return .bottomLeft }
                    return .bottomRight
                }
                if absX >= motionThreshold { return dx < 0 ? .left : .right }
                return dy < 0 ? .top : .bottom
            }

            if collapsedWidth, nearLeft || nearRight, absX >= max(absY, motionThreshold) {
                return dx < 0 ? .left : .right
            }
            if collapsedHeight, nearTop || nearBottom, absY >= max(absX, motionThreshold) {
                return dy < 0 ? .top : .bottom
            }
            return nil
        }
    }

    private func updatedStretchLayout(
        from startLayout: HighlightBackgroundImageLayout,
        interaction: StretchDragInteraction,
        translation: CGSize,
        geometry: StretchSelectionGeometry
    ) -> HighlightBackgroundImageLayout {
        let scaleX = geometry.imageSize.width / max(geometry.imageRect.width, 1)
        let scaleY = geometry.imageSize.height / max(geometry.imageRect.height, 1)
        let dx = translation.width * scaleX
        let dy = translation.height * scaleY
        var insets = startLayout.normalizedSliceInsets(forImageSize: geometry.imageSize)

        if editMode.editsVerticalLines {
            switch interaction {
            case .move:
                insets.left += dx
                insets.right -= dx
            case .left, .topLeft, .bottomLeft:
                insets.left += dx
            case .right, .topRight, .bottomRight:
                insets.right -= dx
            default:
                break
            }
        }

        if editMode.editsHorizontalLines {
            switch interaction {
            case .move:
                insets.top += dy
                insets.bottom -= dy
            case .top, .topLeft, .topRight:
                insets.top += dy
            case .bottom, .bottomLeft, .bottomRight:
                insets.bottom -= dy
            default:
                break
            }
        }

        var candidate = startLayout
        candidate.sliceInsets = insets
        candidate.sliceInsets = candidate.normalizedSliceInsets(forImageSize: geometry.imageSize)
        return candidate
    }

    private func sourceTextRect(in size: CGSize) -> CGRect {
        let horizontalMargin: CGFloat = 28
        let maxWidth = max(size.width - horizontalMargin * 2, 48)
        let measured = (text as NSString).size(withAttributes: [.font: font])
        let width = min(max(ceil(measured.width), 48), maxWidth)
        let height = max(ceil(font.lineHeight), 24)
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    private func backgroundRect(for textRect: CGRect) -> CGRect {
        let paint = HighlightBackgroundImagePaint(
            image: image,
            size: .nineSlice,
            repeatMode: .noRepeat,
            position: CGPoint(x: 0.5, y: 0.5),
            layout: layout
        )
        return paint.drawingRect(for: textRect)
    }

    private func stretchSelectionGeometry(in size: CGSize) -> StretchSelectionGeometry {
        let imageRect = sourceImageRect(in: size)
        let imageSize = CGSize(
            width: max(image.size.width, 1),
            height: max(image.size.height, 1)
        )
        let insets = layout.normalizedSliceInsets(forImageSize: imageSize)
        let scaleX = imageRect.width / imageSize.width
        let scaleY = imageRect.height / imageSize.height
        let leftX = imageRect.minX + insets.left * scaleX
        let rightX = imageRect.maxX - insets.right * scaleX
        let topY = imageRect.minY + insets.top * scaleY
        let bottomY = imageRect.maxY - insets.bottom * scaleY
        let selectionRect: CGRect
        switch editMode {
        case .all:
            selectionRect = CGRect(
                x: leftX,
                y: topY,
                width: max(rightX - leftX, 1),
                height: max(bottomY - topY, 1)
            )
        case .horizontal:
            selectionRect = CGRect(
                x: imageRect.minX,
                y: topY,
                width: imageRect.width,
                height: max(bottomY - topY, 1)
            )
        case .vertical:
            selectionRect = CGRect(
                x: leftX,
                y: imageRect.minY,
                width: max(rightX - leftX, 1),
                height: imageRect.height
            )
        }
        let verticalGuideRange: ClosedRange<CGFloat>
        let horizontalGuideRange: ClosedRange<CGFloat>
        if editMode == .all {
            verticalGuideRange = imageRect.minY...imageRect.maxY
            horizontalGuideRange = imageRect.minX...imageRect.maxX
        } else {
            verticalGuideRange = selectionRect.minY...selectionRect.maxY
            horizontalGuideRange = selectionRect.minX...selectionRect.maxX
        }

        return StretchSelectionGeometry(
            imageRect: imageRect,
            imageSize: imageSize,
            selectionRect: selectionRect,
            verticalGuideRange: verticalGuideRange,
            horizontalGuideRange: horizontalGuideRange,
            leftX: leftX,
            rightX: rightX,
            topY: topY,
            bottomY: bottomY
        )
    }

    private func sourceImageRect(in size: CGSize) -> CGRect {
        let padding: CGFloat = 12
        let availableWidth = max(size.width - padding * 2, 1)
        let availableHeight = max(size.height - padding * 2, 1)
        let imageWidth = max(image.size.width, 1)
        let imageHeight = max(image.size.height, 1)
        let fitScale = min(availableWidth / imageWidth, availableHeight / imageHeight)
        let minimumWidth = min(240, availableWidth)
        let minimumHeight = min(96, availableHeight)
        let displayWidth = min(max(imageWidth * fitScale, minimumWidth), availableWidth)
        let displayHeight = min(max(imageHeight * fitScale, minimumHeight), availableHeight)

        return CGRect(
            x: (size.width - displayWidth) / 2,
            y: (size.height - displayHeight) / 2,
            width: displayWidth,
            height: displayHeight
        )
    }

    private func previewGeometry(in size: CGSize) -> PreviewGeometry {
        let sourceTextRect = sourceTextRect(in: size)
        let sourceBackgroundRect = backgroundRect(for: sourceTextRect)
        let sourceBounds = sourceTextRect.union(sourceBackgroundRect)
        let previewScale = previewScale(
            sourceBackgroundSize: sourceBackgroundRect.size,
            sourceBoundsSize: sourceBounds.size,
            canvasSize: size
        )
        let offset = CGPoint(
            x: size.width / 2 - sourceBounds.midX * previewScale,
            y: size.height / 2 - sourceBounds.midY * previewScale
        )

        return PreviewGeometry(
            previewScale: previewScale,
            sourceTextRect: sourceTextRect,
            sourceBackgroundRect: sourceBackgroundRect,
            displayTextRect: scaled(sourceTextRect, by: previewScale, offset: offset),
            displayBackgroundRect: scaled(sourceBackgroundRect, by: previewScale, offset: offset)
        )
    }

    private func previewScale(
        sourceBackgroundSize: CGSize,
        sourceBoundsSize: CGSize,
        canvasSize: CGSize
    ) -> CGFloat {
        let availableWidth = max(canvasSize.width - 56, 1)
        let availableHeight = max(canvasSize.height - 64, 1)
        let fitScale = min(
            availableWidth / max(sourceBoundsSize.width, 1),
            availableHeight / max(sourceBoundsSize.height, 1)
        )
        let desiredBackgroundWidth = min(max(canvasSize.width * 0.72, 190), availableWidth)
        let desiredBackgroundHeight = min(max(canvasSize.height * 0.36, 108), availableHeight)
        let requestedScale = max(
            1,
            desiredBackgroundWidth / max(sourceBackgroundSize.width, 1),
            desiredBackgroundHeight / max(sourceBackgroundSize.height, 1)
        )
        return max(0.35, min(requestedScale, fitScale, 4))
    }

    private func scaled(_ rect: CGRect, by scale: CGFloat, offset: CGPoint) -> CGRect {
        CGRect(
            x: rect.minX * scale + offset.x,
            y: rect.minY * scale + offset.y,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    private func scaledTranslation(_ translation: CGSize, previewScale: CGFloat) -> CGSize {
        let scale = max(previewScale, 0.01)
        return CGSize(width: translation.width / scale, height: translation.height / scale)
    }

    private func bounded(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        let lowerBound = min(lower, upper)
        let upperBound = max(lower, upper)
        return min(max(value, lowerBound), upperBound)
    }

    private enum SliceStretchEditMode: String, CaseIterable, Identifiable {
        case all
        case horizontal
        case vertical

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all:
                return "全部"
            case .horizontal:
                return "水平"
            case .vertical:
                return "垂直"
            }
        }

        var editsHorizontalLines: Bool {
            self == .all || self == .horizontal
        }

        var editsVerticalLines: Bool {
            self == .all || self == .vertical
        }
    }

    private enum StretchDragInteraction {
        case move
        case top
        case left
        case bottom
        case right
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    private struct StretchSelectionGeometry {
        let imageRect: CGRect
        let imageSize: CGSize
        let selectionRect: CGRect
        let verticalGuideRange: ClosedRange<CGFloat>
        let horizontalGuideRange: ClosedRange<CGFloat>
        let leftX: CGFloat
        let rightX: CGFloat
        let topY: CGFloat
        let bottomY: CGFloat
    }

    private struct PreviewGeometry {
        let previewScale: CGFloat
        let sourceTextRect: CGRect
        let sourceBackgroundRect: CGRect
        let displayTextRect: CGRect
        let displayBackgroundRect: CGRect
    }

    // nonisolated：Shape.path(in:) 是 nonisolated 协议要求，而本文件默认 MainActor 隔离，
    // 不加会让 Shape 一致性跨隔离域（Swift 6 数据竞争警告）。
    private nonisolated struct CanvasGrid: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let spacing: CGFloat = 22
            var x = rect.minX + spacing
            while x < rect.maxX {
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += spacing
            }

            var y = rect.minY + spacing
            while y < rect.maxY {
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += spacing
            }
            return path
        }
    }
}

struct HighlightBackgroundImageReadOnlyPreview: View {
    let image: UIImage
    let layout: HighlightBackgroundImageLayout
    let text: String
    let font: UIFont
    let foregroundColor: UIColor

    var body: some View {
        GeometryReader { proxy in
            let geometry = previewGeometry(in: proxy.size)

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.08))
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)

                HighlightBackgroundImageRenderView(image: image, layout: layout)
                    .frame(
                        width: max(geometry.sourceBackgroundRect.width, 1),
                        height: max(geometry.sourceBackgroundRect.height, 1)
                    )
                    .scaleEffect(geometry.previewScale)
                    .position(
                        x: geometry.displayBackgroundRect.midX,
                        y: geometry.displayBackgroundRect.midY
                    )
                    .allowsHitTesting(false)

                Text(text)
                    .font(.system(size: font.pointSize))
                    .lineLimit(1)
                    .foregroundStyle(Color(uiColor: foregroundColor))
                    .frame(
                        width: geometry.sourceTextRect.width,
                        height: geometry.sourceTextRect.height
                    )
                    .scaleEffect(geometry.previewScale)
                    .position(
                        x: geometry.displayTextRect.midX,
                        y: geometry.displayTextRect.midY
                    )
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                    .frame(
                        width: geometry.displayBackgroundRect.width,
                        height: geometry.displayBackgroundRect.height
                    )
                    .position(
                        x: geometry.displayBackgroundRect.midX,
                        y: geometry.displayBackgroundRect.midY
                    )
                    .allowsHitTesting(false)
            }
            .clipped()
        }
    }

    private func sourceTextRect(in size: CGSize) -> CGRect {
        let horizontalMargin: CGFloat = 28
        let maxWidth = max(size.width - horizontalMargin * 2, 48)
        let measured = (text as NSString).size(withAttributes: [.font: font])
        let width = min(max(ceil(measured.width), 48), maxWidth)
        let height = max(ceil(font.lineHeight), 24)
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    private func backgroundRect(for textRect: CGRect) -> CGRect {
        let paint = HighlightBackgroundImagePaint(
            image: image,
            size: .nineSlice,
            repeatMode: .noRepeat,
            position: CGPoint(x: 0.5, y: 0.5),
            layout: layout
        )
        return paint.drawingRect(for: textRect)
    }

    private func previewGeometry(in size: CGSize) -> PreviewGeometry {
        let sourceTextRect = sourceTextRect(in: size)
        let sourceBackgroundRect = backgroundRect(for: sourceTextRect)
        let sourceBounds = sourceTextRect.union(sourceBackgroundRect)
        let previewScale = previewScale(
            sourceBackgroundSize: sourceBackgroundRect.size,
            sourceBoundsSize: sourceBounds.size,
            canvasSize: size
        )
        let offset = CGPoint(
            x: size.width / 2 - sourceBounds.midX * previewScale,
            y: size.height / 2 - sourceBounds.midY * previewScale
        )

        return PreviewGeometry(
            previewScale: previewScale,
            sourceTextRect: sourceTextRect,
            sourceBackgroundRect: sourceBackgroundRect,
            displayTextRect: scaled(sourceTextRect, by: previewScale, offset: offset),
            displayBackgroundRect: scaled(sourceBackgroundRect, by: previewScale, offset: offset)
        )
    }

    private func previewScale(
        sourceBackgroundSize: CGSize,
        sourceBoundsSize: CGSize,
        canvasSize: CGSize
    ) -> CGFloat {
        let availableWidth = max(canvasSize.width - 56, 1)
        let availableHeight = max(canvasSize.height - 40, 1)
        let fitScale = min(
            availableWidth / max(sourceBoundsSize.width, 1),
            availableHeight / max(sourceBoundsSize.height, 1)
        )
        let desiredBackgroundWidth = min(max(canvasSize.width * 0.72, 190), availableWidth)
        let desiredBackgroundHeight = min(max(canvasSize.height * 0.36, 76), availableHeight)
        let requestedScale = max(
            1,
            desiredBackgroundWidth / max(sourceBackgroundSize.width, 1),
            desiredBackgroundHeight / max(sourceBackgroundSize.height, 1)
        )
        return max(0.35, min(requestedScale, fitScale, 4))
    }

    private func scaled(_ rect: CGRect, by scale: CGFloat, offset: CGPoint) -> CGRect {
        CGRect(
            x: rect.minX * scale + offset.x,
            y: rect.minY * scale + offset.y,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    private struct PreviewGeometry {
        let previewScale: CGFloat
        let sourceTextRect: CGRect
        let sourceBackgroundRect: CGRect
        let displayTextRect: CGRect
        let displayBackgroundRect: CGRect
    }
}

struct BackgroundImageContentInsetsControl: View {
    @Binding var layout: HighlightBackgroundImageLayout

    private let range: ClosedRange<CGFloat> = 0...48

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            insetSlider("左内边距", keyPath: \.left)
            insetSlider("右内边距", keyPath: \.right)
            insetSlider("上内边距", keyPath: \.top)
            insetSlider("下内边距", keyPath: \.bottom)
        }
    }

    private func insetSlider(
        _ title: String,
        keyPath: WritableKeyPath<HighlightBackgroundImageInsets, CGFloat>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted(layout.contentInsets[keyPath: keyPath]))
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }
            .font(.subheadline)

            Slider(
                value: Binding(
                    get: { layout.contentInsets[keyPath: keyPath] },
                    set: { setInset($0, keyPath: keyPath) }
                ),
                in: range,
                step: 1
            )
        }
    }

    private func setInset(
        _ value: CGFloat,
        keyPath: WritableKeyPath<HighlightBackgroundImageInsets, CGFloat>
    ) {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        var updated = layout
        updated.contentInsets[keyPath: keyPath] = clamped
        layout = updated
    }

    private func formatted(_ value: CGFloat) -> String {
        String(format: "%.0f", Double(value))
    }
}
