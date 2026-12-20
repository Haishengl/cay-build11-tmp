import CryptoKit
import Foundation
import UIKit

nonisolated struct WebViewScrollProgress: Codable, Hashable, Sendable {
    var chapterIndex: Int
    var paragraphIndex: Int
    var utf16Offset: Int
    var textProgress: Double
    var scrollRatio: Double
    var contentHash: String
    var updatedAt: Date

    nonisolated init(
        chapterIndex: Int,
        paragraphIndex: Int,
        utf16Offset: Int,
        textProgress: Double,
        scrollRatio: Double,
        contentHash: String,
        updatedAt: Date = Date()
    ) {
        self.chapterIndex = chapterIndex
        self.paragraphIndex = paragraphIndex
        self.utf16Offset = utf16Offset
        self.textProgress = min(max(textProgress, 0), 1)
        self.scrollRatio = min(max(scrollRatio, 0), 1)
        self.contentHash = contentHash
        self.updatedAt = updatedAt
    }
}

struct WebViewVerticalScrollChapterPayload: Codable, Sendable {
    enum State: String, Codable, Sendable {
        case loading
        case loaded
        case failed
    }

    let chapterIndex: Int
    let title: String
    let chapterTitle: WebViewChapterTitlePayload?
    let state: State
    let text: String
    let comments: [WebViewParagraphCommentPayload]
    let contentHash: String
    let imageBaseURL: String?
    let imageStyle: String?
}

struct WebViewChapterTitlePayload: Codable, Sendable {
    let isEnabled: Bool
    let isHTMLMode: Bool
    let html: String?
    let topSpacing: Double
    let bottomSpacing: Double
}

/// 编辑器预览用：以草稿高亮库替换当前设置。
struct ReaderContentOverride {
    var library: HighlightLibrary
}

struct WebViewHighlightRulePayload: Codable, Equatable, Sendable {
    let id: String
    let pattern: String
    let flags: String
    let noCrossParagraph: Bool
    /// 绑定的样式 id
    let style: String
}

struct WebViewHighlightStylePayload: Codable, Equatable, Sendable {
    let id: String
    let css: String
}

struct WebViewCommentPresentationPayload: Codable, Equatable, Sendable {
    struct Bubble: Codable, Equatable, Sendable {
        let svg: String
        let width: Double
        let height: Double
        let countText: String
        let countFontSize: Double
        let countColorHex: String?
        let offsetXPercent: Double
        let offsetYPercent: Double
    }

    struct HotReview: Codable, Equatable, Sendable {
        let badge: String
        let content: String
    }

    struct ChapterEndBanner: Codable, Equatable, Sendable {
        let title: String
        let trailingText: String?
    }

    struct ChapterEndCard: Codable, Equatable, Sendable {
        let title: String
        let countText: String?
        let emptyMessage: String?
        let items: [CommentPresentation.ChapterEndCommentItem]
    }

    struct AuthorSay: Codable, Equatable, Sendable {
        let title: String
        let authorName: String?
        let body: String
        let expectLabel: String?
        let expectText: String?
    }

    let kind: String
    let bubble: Bubble?
    let hotReview: HotReview?
    let chapterEndBanner: ChapterEndBanner?
    let chapterEndCard: ChapterEndCard?
    let authorSay: AuthorSay?
}

struct WebViewParagraphCommentPayload: Codable, Sendable {
    let index: Int
    let clickActionScript: String?
    let imageTag: String
    let presentation: WebViewCommentPresentationPayload?

    init(
        index: Int,
        clickActionScript: String?,
        imageTag: String,
        presentation: WebViewCommentPresentationPayload? = nil
    ) {
        self.index = index
        self.clickActionScript = clickActionScript
        self.imageTag = imageTag
        self.presentation = presentation
    }
}

struct WebViewVerticalScrollSettingsPayload: Codable, Equatable, Sendable {
    let fontFamily: String
    let fontFaceCSS: String?
    let fontSize: Double
    let fontWeight: Double
    let lineSpacing: Double
    let paragraphSpacing: Double
    let textIndent: Double
    let letterSpacing: Double
    let leftMargin: Double
    let rightMargin: Double
    let topInset: Double
    let bottomInset: Double
    let textColorHex: String
    let backgroundColorHex: String
    let textAlign: String
    let isDarkMode: Bool
    let fullScreen: Bool
    let hasBackgroundImage: Bool
    let backgroundImageDataURL: String?
    /// 翻页模式下是否由原生 `UIGlassEffect` 接管热评与章末卡片（上下滚动模式恒为 false）
    var nativeGlassCommentCards: Bool = false
    let highlightRules: [WebViewHighlightRulePayload]
    let highlightStyles: [WebViewHighlightStylePayload]
    /// 正文片段的 CSS（每个片段一张样式表）
    let bodyStyles: [WebViewHighlightStylePayload]
    /// 规则/全局 CSS 中引用到的已导入字体
    let extFontFaceCSS: String
    /// 用户 JS 钩子包，由原生侧通过 evaluateJavaScript 注入（CSP 禁止页面内 eval），JS 不读取此字段。
    let scriptBundle: ReaderContentScriptBundle
}

enum WebViewVerticalScrollPayloadFactory {
    static func stableContentHash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    static func chapterPayload(
        chapterIndex: Int,
        title: String,
        state: ChapterLoadState?,
        settings: ReadingSettings,
        imageBaseURL: String? = nil,
        imageStyle: String? = nil,
        sourceUrl: String? = nil,
        isVolume: Bool = false,
        book: Book? = nil,
        chapter: Chapter? = nil,
        hasImageDecode: Bool = false
    ) -> WebViewVerticalScrollChapterPayload {
        let chapterTitle = chapterTitlePayload(chapterIndex: chapterIndex, title: title, settings: settings, forceTitle: isVolume)
        guard let state else {
            return WebViewVerticalScrollChapterPayload(
                chapterIndex: chapterIndex,
                title: title,
                chapterTitle: chapterTitle,
                state: .loading,
                text: "",
                comments: [],
                contentHash: stableContentHash(""),
                imageBaseURL: imageBaseURL,
                imageStyle: imageStyle
            )
        }

        switch state {
        case .loading:
            return WebViewVerticalScrollChapterPayload(
                chapterIndex: chapterIndex,
                title: title,
                chapterTitle: chapterTitle,
                state: .loading,
                text: "",
                comments: [],
                contentHash: stableContentHash(""),
                imageBaseURL: imageBaseURL,
                imageStyle: imageStyle
            )
        case .failed(let displayText):
            return WebViewVerticalScrollChapterPayload(
                chapterIndex: chapterIndex,
                title: title,
                chapterTitle: chapterTitle,
                state: .failed,
                text: displayText,
                comments: [],
                contentHash: stableContentHash(displayText),
                imageBaseURL: imageBaseURL,
                imageStyle: imageStyle
            )
        case .loaded(let text, let comments):
            let webViewText = CayImgTagParser.rewriteWebViewImageTags(
                in: text,
                sourceUrl: sourceUrl,
                baseUrl: imageBaseURL,
                book: book,
                chapter: chapter,
                hasImageDecode: hasImageDecode
            )
            return WebViewVerticalScrollChapterPayload(
                chapterIndex: chapterIndex,
                title: title,
                chapterTitle: chapterTitle,
                state: .loaded,
                text: webViewText,
                comments: commentPayloads(
                    from: comments ?? [],
                    chapterText: text,
                    sourceUrl: sourceUrl,
                    imageBaseURL: imageBaseURL,
                    book: book,
                    chapter: chapter,
                    hasImageDecode: hasImageDecode,
                    settings: settings
                ),
                contentHash: stableContentHash(text),
                imageBaseURL: imageBaseURL,
                imageStyle: imageStyle
            )
        }
    }

    @MainActor
    static func settingsPayload(
        from settings: ReadingSettings,
        contentOverride: ReaderContentOverride? = nil,
        allowsNativeGlassCards: Bool = false
    ) -> WebViewVerticalScrollSettingsPayload {
        let resolved = contentOverride?.library.resolved() ?? settings.activeHighlights
        let readerFontAlias = "__cay_reader_font__"
        let fontFaceCSS = settings.fontFamily == "System"
            ? nil
            : CustomFontService.shared.fontFaceCSSWithFileURL(
                for: settings.fontFamily,
                cssFamilyName: readerFontAlias
            )
        return WebViewVerticalScrollSettingsPayload(
            fontFamily: fontFaceCSS == nil ? settings.fontFamily : readerFontAlias,
            fontFaceCSS: fontFaceCSS,
            fontSize: Double(settings.fontSize),
            fontWeight: Double(settings.fontWeight),
            lineSpacing: Double(settings.lineSpacing),
            paragraphSpacing: Double(settings.paragraphSpacing),
            textIndent: Double(settings.textIndent),
            letterSpacing: Double(settings.letterSpacing),
            leftMargin: Double(settings.leftPageMargin),
            rightMargin: Double(settings.rightPageMargin),
            topInset: Double(settings.topInsetExtra),
            bottomInset: Double(settings.bottomInsetExtra),
            textColorHex: settings.textColor.toHex(),
            backgroundColorHex: settings.backgroundColor.toHex(),
            textAlign: settings.textAlignmentCSSValue,
            isDarkMode: settings.isDarkMode,
            fullScreen: settings.verticalScrollFullScreen,
            hasBackgroundImage: settings.backgroundUIImage != nil,
            backgroundImageDataURL: nil,
            nativeGlassCommentCards: allowsNativeGlassCards && settings.useLiquidGlassCommentCards,
            highlightRules: resolved.rules.map {
                WebViewHighlightRulePayload(
                    id: $0.rule.id,
                    pattern: $0.rule.pattern,
                    flags: $0.rule.flags,
                    noCrossParagraph: $0.rule.noCrossParagraph,
                    style: $0.styleID
                )
            },
            highlightStyles: resolved.styles.map { WebViewHighlightStylePayload(id: $0.id, css: $0.css) },
            bodyStyles: resolved.snippets.map { WebViewHighlightStylePayload(id: $0.id, css: $0.css) },
            extFontFaceCSS: customizationFontFaceCSS(resolved),
            scriptBundle: ReaderContentScriptBundle.make(resolved)
        )
    }

    /// 为规则与全局 CSS 中按名称引用的已导入字体生成 @font-face（PostScript 名或显示名均可）。
    @MainActor
    static func customizationFontFaceCSS(_ resolved: HighlightLibrary.Resolved) -> String {
        let css = (resolved.styles.map(\.css) + resolved.snippets.map(\.css))
            .joined(separator: "\n")
        guard !css.isEmpty else { return "" }
        var faces: [String] = []
        for font in CustomFontService.shared.importedFonts {
            for name in Set([font.postScriptName, font.displayName]) where !name.isEmpty && css.contains(name) {
                if let face = CustomFontService.shared.fontFaceCSSWithFileURL(for: font.postScriptName, cssFamilyName: name) {
                    faces.append(face)
                }
            }
        }
        return faces.joined(separator: "\n")
    }

    @MainActor
    private static func chapterTitlePayload(
        chapterIndex: Int,
        title: String,
        settings: ReadingSettings,
        forceTitle: Bool
    ) -> WebViewChapterTitlePayload {
        var config = settings.activeChapterTitleConfig
        if forceTitle { config.isEnabled = true }
        guard config.isEnabled else {
            return WebViewChapterTitlePayload(
                isEnabled: false,
                isHTMLMode: false,
                html: nil,
                topSpacing: 0,
                bottomSpacing: 0
            )
        }

        var html: String?
        if config.isHTMLMode {
            html = ChapterTitleHTMLRenderer.shared.buildResponsiveHTML(
                template: config.htmlTemplate,
                title: title,
                chapterIndex: chapterIndex,
                chapterNumberRegex: config.chapterNumberRegex,
                fontFamily: settings.fontFamily,
                useCustomFont: config.useCustomFont,
                embeddedFontFaceCSS: chapterTitleReadingFontCSS(settings.fontFamily),
                showChapterName: config.showChapterName,
                chapterNumberFont: config.chapterNumberFont,
                chapterNameFont: config.chapterNameFont,
                extraFontFaceCSS: chapterTitleExtraFontCSS(
                    fontFamily: settings.fontFamily,
                    chapterNumberFont: config.chapterNumberFont,
                    chapterNameFont: config.chapterNameFont
                )
            )
        }

        return WebViewChapterTitlePayload(
            isEnabled: true,
            isHTMLMode: config.isHTMLMode,
            html: html,
            topSpacing: Double(config.topSpacing),
            bottomSpacing: Double(config.bottomSpacing)
        )
    }

    @MainActor
    private static func chapterTitleReadingFontCSS(_ fontFamily: String) -> String? {
        guard fontFamily != "System" else { return nil }
        return CustomFontService.shared.fontFaceCSSWithFileURL(
            for: fontFamily,
            cssFamilyName: "__cay_chapter_title_font__"
        )
    }

    @MainActor
    private static func chapterTitleExtraFontCSS(
        fontFamily: String,
        chapterNumberFont: String,
        chapterNameFont: String
    ) -> String {
        var extraFontFace = ""
        if !chapterNumberFont.isEmpty,
           chapterNumberFont != "System",
           chapterNumberFont != fontFamily,
           let css = CustomFontService.shared.fontFaceCSSWithFileURL(
            for: chapterNumberFont,
            cssFamilyName: "__qr_cnum_font__"
           ) {
            extraFontFace += css
        }

        if !chapterNameFont.isEmpty,
           chapterNameFont != "System",
           chapterNameFont != fontFamily,
           let css = CustomFontService.shared.fontFaceCSSWithFileURL(
            for: chapterNameFont,
            cssFamilyName: "__qr_cn_font__"
           ) {
            extraFontFace += css
        } else if chapterNameFont == chapterNumberFont,
                  !chapterNameFont.isEmpty,
                  chapterNameFont != "System",
                  chapterNameFont != fontFamily,
                  let css = CustomFontService.shared.fontFaceCSSWithFileURL(
                    for: chapterNameFont,
                    cssFamilyName: "__qr_cn_font__"
                  ) {
            extraFontFace += css
        }
        return extraFontFace
    }

    @MainActor
    private static func commentPayloads(
        from comments: [ParagraphComment],
        chapterText: String,
        sourceUrl: String?,
        imageBaseURL: String?,
        book: Book?,
        chapter: Chapter?,
        hasImageDecode: Bool,
        settings: ReadingSettings
    ) -> [WebViewParagraphCommentPayload] {
        guard !comments.isEmpty else { return [] }
        let options = settings.commentReplacementOptions(forSourceUrl: sourceUrl)
        let presentations = CommentPresentationClassifier.classifyChapter(
            comments: comments,
            chapterText: chapterText,
            options: options
        )
        let bubbleStyle = settings.commentBubbleStyle
        let bubbleSize = bubbleStyle.canvasSize(forFontSize: settings.fontSize)
        let bubbleSVG = bubbleStyle.renderedSVG(textColorHex: nil)
        let bubbleFontSize = max(
            7.0,
            Double(bubbleSize.height) * min(max(bubbleStyle.fontScale, CommentBubbleStyle.minFontScale), CommentBubbleStyle.maxFontScale)
        )
        let bubbleCountColorHex = bubbleStyle.textColorHex.uppercased() == "AUTO" ? nil : bubbleStyle.textColorHex

        return comments.enumerated().map { offset, comment in
            let payloadPresentation = presentations[safe: offset]
                .flatMap { $0 }
                .map { presentation -> WebViewCommentPresentationPayload in
                    switch presentation {
                    case .inlineBubble(let countText):
                        return WebViewCommentPresentationPayload(
                            kind: "bubble",
                            bubble: .init(
                                svg: bubbleSVG,
                                width: Double(bubbleSize.width),
                                height: Double(bubbleSize.height),
                                countText: bubbleStyle.formatCount(countText),
                                countFontSize: bubbleFontSize,
                                countColorHex: bubbleCountColorHex,
                                offsetXPercent: bubbleStyle.textOffsetXRatio * 100.0,
                                offsetYPercent: bubbleStyle.textOffsetYRatio * 100.0
                            ),
                            hotReview: nil,
                            chapterEndBanner: nil,
                            chapterEndCard: nil,
                            authorSay: nil
                        )
                    case .hotReview(let badge, let content):
                        return WebViewCommentPresentationPayload(
                            kind: "hotReview",
                            bubble: nil,
                            hotReview: .init(badge: badge, content: content),
                            chapterEndBanner: nil,
                            chapterEndCard: nil,
                            authorSay: nil
                        )
                    case .chapterEndBanner(let title, let trailingText):
                        return WebViewCommentPresentationPayload(
                            kind: "chapterEndBanner",
                            bubble: nil,
                            hotReview: nil,
                            chapterEndBanner: .init(title: title, trailingText: trailingText),
                            chapterEndCard: nil,
                            authorSay: nil
                        )
                    case .chapterEndCard(let title, let countText, let emptyMessage, let items):
                        return WebViewCommentPresentationPayload(
                            kind: "chapterEndCard",
                            bubble: nil,
                            hotReview: nil,
                            chapterEndBanner: nil,
                            chapterEndCard: .init(
                                title: title,
                                countText: countText,
                                emptyMessage: emptyMessage,
                                items: items
                            ),
                            authorSay: nil
                        )
                    case .authorSay(let title, let authorName, let body, let expectLabel, let expectText):
                        return WebViewCommentPresentationPayload(
                            kind: "authorSay",
                            bubble: nil,
                            hotReview: nil,
                            chapterEndBanner: nil,
                            chapterEndCard: nil,
                            authorSay: .init(
                                title: title,
                                authorName: authorName,
                                body: body,
                                expectLabel: expectLabel,
                                expectText: expectText
                            )
                        )
                    }
                }
            let renderedImageTag = payloadPresentation == nil
                ? CayImgTagParser.rewriteWebViewImageTags(
                    in: comment.imageTag,
                    sourceUrl: sourceUrl,
                    baseUrl: imageBaseURL,
                    book: book,
                    chapter: chapter,
                    hasImageDecode: hasImageDecode
                )
                : comment.imageTag
            return WebViewParagraphCommentPayload(
                index: offset,
                clickActionScript: comment.clickActionScript,
                imageTag: renderedImageTag,
                presentation: payloadPresentation
            )
        }
    }

    private static func backgroundImageDataURL(from image: UIImage?) -> String? {
        guard let image else {
            return nil
        }
        let jpegData = image.jpegData(compressionQuality: 0.86)
        let data = jpegData ?? image.pngData()
        guard let data else { return nil }
        let mime = jpegData == nil ? "image/png" : "image/jpeg"
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }
}

private extension ReadingSettings.TextAlignmentMode {
    var cssValue: String {
        switch self {
        case .left:
            return "left"
        case .center:
            return "center"
        case .justified:
            return "justify"
        }
    }
}

private extension ReadingSettings {
    var textAlignmentCSSValue: String {
        textAlignment.cssValue
    }
}
