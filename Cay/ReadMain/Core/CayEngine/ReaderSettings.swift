import Foundation
import UIKit





nonisolated struct ReaderSettings: Codable, Equatable {

    
    var fontSize: Double = 20
    var letterSpacing: Double = 0.2
    var lineSpacing: Double = 9          
    var paragraphSpacing: Double = 10    
    var indent: Double = 2               
    
    
    var marginLeft: Double = 22
    var marginRight: Double = 22
    var marginTop: Double = 12
    var marginBottom: Double = 12
    
    
    var verticalJustify: Bool = false
    var fullJustify: Bool = false
    
    var paddingHorizontal: Double = 22
    var paddingVertical: Double = 12

    
    var fontFamily: String = ""
    var fontName: String = ""
    var fontWeight: Int = 0              

    
    var showTitle: Bool = true
    var titleScale: Double = 1.18        
    var titleCentered: Bool = false

    
    var headerMode: Int = 0              
    var footerMode: Int = 1              
    var showFooterLine: Bool = false

    
    var layoutVersion: Int = ReaderSettings.currentLayoutVersion
    static let currentLayoutVersion = 4

    
    var themeId: String = "paper"

    var followSystemDark: Bool = false
    var lightThemeId: String = "cay-lf-default"
    var darkThemeId: String = "cay-lf-night"
    var customThemes: [CayReaderTheme] = []
    var backgroundImage: String?
    var backgroundDim: Double = 0


    var pageStyle: PageTurnStyle = .curl
    var keepScreenOn: Bool = false

    var keepScreenOnMode: Int = 0
    var simplifiedChinese: Bool = false

    var brightness: Double = -1

    var showStatusBar: Bool = false

    var highlightStyleId: String = ""

    var autoHighlightEnabled: Bool = true

    var glassCommentCards: Bool = false

    var interfaceFollowsThemeFont: Bool = false

    var fullScreenDisplay: Bool = false
    var swipeUpToExit: Bool = false
    var underlineEnabled: Bool = false
    var underlineWidth: Double = 1
    var underlineGap: Double = 0
    var underlineMode: Int = 0
    var underlineStyle: Int = 0
    var underlineColor: String = "4A90E2"
    var underlineIndependentColor: Bool = false
    var paragraphBlankLines: Int = 0
    var textAlignment: Int = 0
    var headerFooterCustomFont: Bool = false
    var singleSideMode: Bool = false
    var showBackText: Bool = true
    var backSampleScale: Double = 1.0
    var textColorOverride: String = ""
    var backgroundColorOverride: String = ""
    var useBackgroundImage: Bool = true

    var chapterFirstNoIndent: Bool = false
    var chapterDropCap: Bool = false
    var separatorLineCentered: Bool = false

    
    private var themeIndex: Int?
    private var fontFamilyLegacy: Int?

    init() {}

    var theme: CayReaderTheme {
        var result: CayReaderTheme
        if let custom = customThemes.first(where: { $0.id == themeId }) { result = custom }
        else { result = CayReaderTheme.builtin(id: themeId) ?? CayReaderTheme.builtins[0] }
        if !textColorOverride.isEmpty { result.text = textColorOverride }
        if !backgroundColorOverride.isEmpty { result.background = backgroundColorOverride }
        return result
    }

    var allThemes: [CayReaderTheme] { CayReaderTheme.builtins + customThemes }

    

    private enum CodingKeys: String, CodingKey {
        case fontSize, letterSpacing, lineSpacing, paragraphSpacing, indent
        case paddingHorizontal, paddingVertical, fullJustify
        case marginLeft, marginRight, marginTop, marginBottom, verticalJustify
        case fontFamily, fontName, fontWeight
        case showTitle, titleScale, titleCentered
        case headerMode, footerMode, showFooterLine
        case themeId, followSystemDark, customThemes, backgroundImage, backgroundDim
        case lightThemeId, darkThemeId, interfaceFollowsThemeFont
        case pageStyle, keepScreenOn, brightness, showStatusBar, highlightStyleId, autoHighlightEnabled, glassCommentCards
        case keepScreenOnMode, simplifiedChinese
        case fullScreenDisplay, swipeUpToExit, underlineEnabled, underlineWidth, underlineGap
        case underlineMode, underlineStyle, underlineColor, underlineIndependentColor
        case paragraphBlankLines, textAlignment
        case headerFooterCustomFont, singleSideMode, showBackText, backSampleScale
        case textColorOverride, backgroundColorOverride, useBackgroundImage
        case chapterFirstNoIndent, chapterDropCap, separatorLineCentered
        case layoutVersion
        case themeIndex, fontFamilyLegacy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ReaderSettings()
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? defaults.letterSpacing
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? defaults.lineSpacing
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? defaults.paragraphSpacing
        indent = try c.decodeIfPresent(Double.self, forKey: .indent) ?? defaults.indent
        paddingHorizontal = try c.decodeIfPresent(Double.self, forKey: .paddingHorizontal) ?? defaults.paddingHorizontal
        paddingVertical = try c.decodeIfPresent(Double.self, forKey: .paddingVertical) ?? defaults.paddingVertical
        
        marginLeft = try c.decodeIfPresent(Double.self, forKey: .marginLeft) ?? paddingHorizontal
        marginRight = try c.decodeIfPresent(Double.self, forKey: .marginRight) ?? paddingHorizontal
        marginTop = try c.decodeIfPresent(Double.self, forKey: .marginTop) ?? paddingVertical
        marginBottom = try c.decodeIfPresent(Double.self, forKey: .marginBottom) ?? paddingVertical
        verticalJustify = try c.decodeIfPresent(Bool.self, forKey: .verticalJustify) ?? false
        fullJustify = try c.decodeIfPresent(Bool.self, forKey: .fullJustify) ?? defaults.fullJustify
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? ""
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? ""
        fontWeight = try c.decodeIfPresent(Int.self, forKey: .fontWeight) ?? defaults.fontWeight
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? defaults.showTitle
        titleScale = try c.decodeIfPresent(Double.self, forKey: .titleScale) ?? defaults.titleScale
        titleCentered = try c.decodeIfPresent(Bool.self, forKey: .titleCentered) ?? defaults.titleCentered
        headerMode = try c.decodeIfPresent(Int.self, forKey: .headerMode) ?? defaults.headerMode
        footerMode = try c.decodeIfPresent(Int.self, forKey: .footerMode) ?? defaults.footerMode
        showFooterLine = try c.decodeIfPresent(Bool.self, forKey: .showFooterLine) ?? defaults.showFooterLine
        themeId = try c.decodeIfPresent(String.self, forKey: .themeId) ?? defaults.themeId
        followSystemDark = try c.decodeIfPresent(Bool.self, forKey: .followSystemDark) ?? false
        lightThemeId = try c.decodeIfPresent(String.self, forKey: .lightThemeId) ?? defaults.lightThemeId
        darkThemeId = try c.decodeIfPresent(String.self, forKey: .darkThemeId) ?? defaults.darkThemeId
        interfaceFollowsThemeFont = try c.decodeIfPresent(Bool.self, forKey: .interfaceFollowsThemeFont) ?? false
        customThemes = try c.decodeIfPresent([CayReaderTheme].self, forKey: .customThemes) ?? []
        backgroundImage = try c.decodeIfPresent(String.self, forKey: .backgroundImage)
        backgroundDim = try c.decodeIfPresent(Double.self, forKey: .backgroundDim) ?? 0
        pageStyle = try c.decodeIfPresent(PageTurnStyle.self, forKey: .pageStyle) ?? .curl
        keepScreenOn = try c.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? false
        keepScreenOnMode = try c.decodeIfPresent(Int.self, forKey: .keepScreenOnMode) ?? 0
        simplifiedChinese = try c.decodeIfPresent(Bool.self, forKey: .simplifiedChinese) ?? false
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? -1
        
        showStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showStatusBar) ?? false
        highlightStyleId = try c.decodeIfPresent(String.self, forKey: .highlightStyleId) ?? ""
        autoHighlightEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoHighlightEnabled) ?? true
        glassCommentCards = try c.decodeIfPresent(Bool.self, forKey: .glassCommentCards) ?? false
        fullScreenDisplay = try c.decodeIfPresent(Bool.self, forKey: .fullScreenDisplay) ?? false
        swipeUpToExit = try c.decodeIfPresent(Bool.self, forKey: .swipeUpToExit) ?? false
        underlineEnabled = try c.decodeIfPresent(Bool.self, forKey: .underlineEnabled) ?? false
        underlineWidth = try c.decodeIfPresent(Double.self, forKey: .underlineWidth) ?? 1
        underlineGap = try c.decodeIfPresent(Double.self, forKey: .underlineGap) ?? 0
        underlineMode = try c.decodeIfPresent(Int.self, forKey: .underlineMode) ?? 0
        underlineStyle = try c.decodeIfPresent(Int.self, forKey: .underlineStyle) ?? 0
        underlineColor = try c.decodeIfPresent(String.self, forKey: .underlineColor) ?? "4A90E2"
        underlineIndependentColor = try c.decodeIfPresent(Bool.self, forKey: .underlineIndependentColor) ?? false
        paragraphBlankLines = try c.decodeIfPresent(Int.self, forKey: .paragraphBlankLines) ?? 0
        textAlignment = try c.decodeIfPresent(Int.self, forKey: .textAlignment) ?? 0
        headerFooterCustomFont = try c.decodeIfPresent(Bool.self, forKey: .headerFooterCustomFont) ?? false
        singleSideMode = try c.decodeIfPresent(Bool.self, forKey: .singleSideMode) ?? false
        showBackText = try c.decodeIfPresent(Bool.self, forKey: .showBackText) ?? true
        backSampleScale = try c.decodeIfPresent(Double.self, forKey: .backSampleScale) ?? 1.0
        textColorOverride = try c.decodeIfPresent(String.self, forKey: .textColorOverride) ?? ""
        backgroundColorOverride = try c.decodeIfPresent(String.self, forKey: .backgroundColorOverride) ?? ""
        useBackgroundImage = try c.decodeIfPresent(Bool.self, forKey: .useBackgroundImage) ?? true
        chapterFirstNoIndent = try c.decodeIfPresent(Bool.self, forKey: .chapterFirstNoIndent) ?? false
        chapterDropCap = try c.decodeIfPresent(Bool.self, forKey: .chapterDropCap) ?? false
        separatorLineCentered = try c.decodeIfPresent(Bool.self, forKey: .separatorLineCentered) ?? false

        
        if try c.decodeIfPresent(Int.self, forKey: .themeIndex) != nil, c.contains(.themeId) == false {
            let legacyMap = ["paper", "beige", "green", "night"]
            themeId = legacyMap[min(max(try c.decode(Int.self, forKey: .themeIndex), 0), 3)]
        }

        
        
        let saved = try c.decodeIfPresent(Int.self, forKey: .layoutVersion) ?? 1
        if saved < ReaderSettings.currentLayoutVersion {
            letterSpacing = defaults.letterSpacing
            lineSpacing = defaults.lineSpacing
            paragraphSpacing = defaults.paragraphSpacing
            indent = defaults.indent
            paddingHorizontal = defaults.paddingHorizontal
            paddingVertical = defaults.paddingVertical
            fullJustify = defaults.fullJustify
            titleScale = defaults.titleScale
            headerMode = defaults.headerMode
            footerMode = defaults.footerMode
            showFooterLine = defaults.showFooterLine
            layoutVersion = ReaderSettings.currentLayoutVersion
        }
    }
}
