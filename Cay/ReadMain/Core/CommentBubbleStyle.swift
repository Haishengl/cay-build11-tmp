import CoreGraphics
import Foundation
import UIKit

/// 自定义段评气泡样式（仅支持 SVG 与图片两种资源）。
/// 渲染直接通过 WebView 内联 SVG / 内嵌图片完成，不依赖离屏截图缓存。
nonisolated struct CommentBubbleStyle: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// SVG 源码字符串（矢量 SVG，或由图片生成的 `<svg><image href="data:image/png;base64,..."/></svg>`）
    var svgData: String
    /// 数字文字颜色 hex；`"AUTO"` 表示跟随当前阅读正文颜色
    var textColorHex: String
    /// 相对正文字号高度的尺寸倍率
    var sizeMultiplier: Double
    /// 气泡内数字字号相对气泡高度的比例
    var fontScale: Double
    /// 数字横向偏移比例（相对气泡宽度，0 为居中）
    var textOffsetXRatio: Double
    /// 数字纵向偏移比例（相对气泡高度，0 为居中）
    var textOffsetYRatio: Double
    /// 数字格式模板（`{n}` 替换为原始计数文本），nil 或空时原样展示计数
    var numberFormatPattern: String?

    nonisolated static let minSizeMultiplier: Double = 0.6
    nonisolated static let maxSizeMultiplier: Double = 2.4
    nonisolated static let defaultSizeMultiplier: Double = 1.25

    nonisolated static let minFontScale: Double = 0.3
    nonisolated static let maxFontScale: Double = 0.85
    nonisolated static let defaultFontScale: Double = 0.48

    nonisolated static let minTextOffsetRatio: Double = -0.3
    nonisolated static let maxTextOffsetRatio: Double = 0.3

    nonisolated var isEmbeddedImage: Bool {
        CommentBubbleAssetFactory.isEmbeddedPNGSVG(svgData)
    }

    nonisolated var isBuiltin: Bool {
        Self.builtinIDs.contains(id)
    }

    nonisolated func formatCount(_ rawCountText: String) -> String {
        guard let pattern = numberFormatPattern, !pattern.isEmpty else {
            return rawCountText
        }
        return pattern.replacingOccurrences(of: "{n}", with: rawCountText)
    }

    nonisolated func resolvedTextColorHex(fallback: String) -> String {
        if textColorHex.uppercased() == "AUTO" {
            return fallback
        }
        return textColorHex
    }

    /// 计算气泡在 WebView 中的 CSS 逻辑尺寸（px）。
    nonisolated func canvasSize(forFontSize fontSize: CGFloat) -> CGSize {
        let clampedScale = CGFloat(min(max(sizeMultiplier, Self.minSizeMultiplier), Self.maxSizeMultiplier))
        let height = max(12, (fontSize * 0.92 * clampedScale).rounded())
        let ratio = CommentBubbleAssetFactory.aspectRatio(fromSVG: svgData) ?? (4.0 / 3.0)
        let clampedRatio = min(max(ratio, 0.5), 3.0)
        let width = max(height * 0.6, (height * clampedRatio).rounded())
        return CGSize(width: width, height: height)
    }

    /// 输出可直接插入 WebView DOM 的 SVG 源码（`AUTO` 使用 `currentColor` 自动跟随深浅色主题文字颜色）。
    nonisolated func renderedSVG(textColorHex fallbackHex: String? = nil) -> String {
        let colorValue: String
        if textColorHex.uppercased() == "AUTO" {
            if let fallbackHex, !fallbackHex.isEmpty {
                colorValue = fallbackHex.hasPrefix("#") ? fallbackHex : "#\(fallbackHex)"
            } else {
                colorValue = "currentColor"
            }
        } else {
            colorValue = textColorHex.hasPrefix("#") ? textColorHex : "#\(textColorHex)"
        }
        let colored = svgData.replacingOccurrences(of: "__TEXT__", with: colorValue)
        return CommentBubbleAssetFactory.normalizedResponsiveSVG(colored)
    }

    // MARK: - 内置矢量 SVG 预设

    nonisolated static let builtinSpeechBadgeSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 96">
      <path d="M58 6C28 6 8 26 8 52c0 10 4 20 11 27 4 4 4 9 1 14 8-1 16-4 23-8 3-2 5-2 8-1 6 2 12 3 18 3h14c24 0 41-15 41-35C124 24 106 6 58 6Z" fill="none" stroke="__TEXT__" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    """

    nonisolated static let builtinSquareLeftTailSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 96">
      <path d="M24 14H101C111 14 119 22 119 32V62C119 72 111 80 101 80H39L14 90L22 71C13 68 9 61 9 53V32C9 22 17 14 27 14H24Z" fill="none" stroke="__TEXT__" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    """

    nonisolated static let builtinRoundedRectSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 96">
      <rect x="8" y="10" width="112" height="76" rx="26" ry="26" fill="none" stroke="__TEXT__" stroke-width="8"/>
    </svg>
    """

    nonisolated static let presets: [CommentBubbleStyle] = [
        CommentBubbleStyle(
            id: "p_comment_badge",
            name: "圆润气泡",
            svgData: builtinSpeechBadgeSVG,
            textColorHex: "AUTO",
            sizeMultiplier: defaultSizeMultiplier,
            fontScale: 0.46,
            textOffsetXRatio: 0.02,
            textOffsetYRatio: -0.02,
            numberFormatPattern: nil
        ),
        CommentBubbleStyle(
            id: "p_square_left_tail",
            name: "方角气泡",
            svgData: builtinSquareLeftTailSVG,
            textColorHex: "AUTO",
            sizeMultiplier: defaultSizeMultiplier,
            fontScale: 0.46,
            textOffsetXRatio: 0.03,
            textOffsetYRatio: -0.04,
            numberFormatPattern: nil
        ),
        CommentBubbleStyle(
            id: "p_rounded_rect",
            name: "极简圆框",
            svgData: builtinRoundedRectSVG,
            textColorHex: "AUTO",
            sizeMultiplier: defaultSizeMultiplier,
            fontScale: 0.48,
            textOffsetXRatio: 0.0,
            textOffsetYRatio: 0.0,
            numberFormatPattern: nil
        )
    ]

    nonisolated static let builtinIDs: Set<String> = Set(presets.map(\.id))
    nonisolated static let `default`: CommentBubbleStyle = presets[0]
}

// MARK: - SVG 与图片资源工具

nonisolated enum CommentBubbleAssetFactory {
    static let maxEmbeddedImageDimension: CGFloat = 144

    private static let svgRootRegex = try! NSRegularExpression(
        pattern: #"<svg\b([^>]*)>"#,
        options: .caseInsensitive
    )
    private static let embeddedPNGRegex = try! NSRegularExpression(
        pattern: #"data:image/png;base64,([A-Za-z0-9+/=\s]+)"#,
        options: .caseInsensitive
    )

    static func isValidSVG(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.localizedCaseInsensitiveContains("<svg"),
              trimmed.localizedCaseInsensitiveContains("</svg>") else {
            return false
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        let delegate = SimpleSVGValidationDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        return parser.parse() && delegate.foundSVGRoot && !delegate.hasScript
    }

    static func isEmbeddedPNGSVG(_ svg: String) -> Bool {
        let ns = svg as NSString
        return embeddedPNGRegex.firstMatch(in: svg, range: NSRange(location: 0, length: ns.length)) != nil
    }

    static func embeddedPNGData(from svg: String) -> Data? {
        let ns = svg as NSString
        guard let match = embeddedPNGRegex.firstMatch(in: svg, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let base64 = ns.substring(with: match.range(at: 1))
        return Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    }

    /// 将导入的 UIImage 等比缩放后包装为带精确 viewBox 的 SVG（内嵌 PNG data URL）。
    static func makeEmbeddedPNGSVG(
        image: UIImage,
        maxDimension: CGFloat = maxEmbeddedImageDimension
    ) -> String? {
        let size = image.size
        guard size.width > 0, size.height > 0, maxDimension > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scaleFactor = longest > maxDimension ? (maxDimension / longest) : 1
        let targetSize = CGSize(
            width: max(1, (size.width * scaleFactor).rounded()),
            height: max(1, (size.height * scaleFactor).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let pngData = rendered.pngData(), !pngData.isEmpty else { return nil }
        let w = Int(targetSize.width)
        let h = Int(targetSize.height)
        let base64 = pngData.base64EncodedString()
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w) \(h)" preserveAspectRatio="xMidYMid meet"><image href="data:image/png;base64,\(base64)" x="0" y="0" width="\(w)" height="\(h)" preserveAspectRatio="xMidYMid meet"/></svg>
        """
    }

    static func makeEmbeddedPNGSVG(data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        return makeEmbeddedPNGSVG(image: image)
    }

    static func intrinsicSize(fromSVG svgData: String) -> CGSize? {
        guard let attrs = svgRootAttributes(in: svgData) else { return nil }
        if let w = positiveLength(attribute("width", in: attrs)),
           let h = positiveLength(attribute("height", in: attrs)) {
            return CGSize(width: w, height: h)
        }
        if let vb = attribute("viewBox", in: attrs) {
            return viewBoxSize(from: vb)
        }
        return nil
    }

    static func aspectRatio(fromSVG svgData: String) -> CGFloat? {
        guard let size = intrinsicSize(fromSVG: svgData),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return size.width / size.height
    }

    /// 确保 `<svg>` 拥有 `viewBox` 与 `preserveAspectRatio`，以便在任意像素盒内无裁切缩放。
    static func normalizedResponsiveSVG(_ svgData: String) -> String {
        let trimmed = svgData.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = svgRootRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return trimmed
        }
        let attrs = ns.substring(with: match.range(at: 1))
        var additions = ""
        if attribute("viewBox", in: attrs) == nil,
           let w = positiveLength(attribute("width", in: attrs)),
           let h = positiveLength(attribute("height", in: attrs)) {
            additions += #" viewBox="0 0 \#(Int(w.rounded())) \#(Int(h.rounded()))""#
        }
        if attribute("preserveAspectRatio", in: attrs) == nil {
            additions += #" preserveAspectRatio="xMidYMid meet""#
        }
        guard !additions.isEmpty else { return trimmed }
        let insertionPoint = match.range(at: 1).location + match.range(at: 1).length
        let mutable = NSMutableString(string: trimmed)
        mutable.insert(additions, at: insertionPoint)
        return mutable as String
    }

    private static func svgRootAttributes(in svgData: String) -> String? {
        let ns = svgData as NSString
        guard let match = svgRootRegex.firstMatch(in: svgData, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func attribute(_ name: String, in attributes: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: #"\b\#(escaped)\s*=\s*(['"])(.*?)\1"#, options: .caseInsensitive) else {
            return nil
        }
        let ns = attributes as NSString
        guard let match = regex.firstMatch(in: attributes, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else {
            return nil
        }
        return ns.substring(with: match.range(at: 2))
    }

    private static func positiveLength(_ raw: String?) -> CGFloat? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("%") else { return nil }
        let prefix = trimmed.prefix { $0.isNumber || $0 == "." || $0 == "+" || $0 == "-" }
        guard let value = Double(prefix), value.isFinite, value > 0 else { return nil }
        return CGFloat(value)
    }

    private static func viewBoxSize(from raw: String) -> CGSize? {
        let nums = raw
            .split { $0 == "," || $0.isWhitespace }
            .compactMap { Double($0) }
        guard nums.count >= 4, nums[2] > 0, nums[3] > 0 else { return nil }
        return CGSize(width: nums[2], height: nums[3])
    }

    private final class SimpleSVGValidationDelegate: NSObject, XMLParserDelegate {
        var foundSVGRoot = false
        var hasScript = false

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let lower = elementName.lowercased()
            if lower == "svg" { foundSVGRoot = true }
            if lower == "script" || lower == "foreignobject" {
                hasScript = true
                parser.abortParsing()
            }
        }
    }
}
