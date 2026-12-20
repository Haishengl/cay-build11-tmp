












import Foundation





































 public class Whitelist {

    
    public enum URLWhitespaceMode {
        
        case strict
        
        case trim
        
        case allow

        func prepareForValidation(_ value: [UInt8]) -> [UInt8] {
            switch self {
            case .strict: value
            case .trim, .allow: value.trim()
            }
        }

        func prepareForOutput(_ value: [UInt8]) -> [UInt8] {
            switch self {
            case .trim: value.trim()
            case .strict, .allow: value
            }
        }
    }

    private var tagNames: Set<TagName> 
    private var attributes: Dictionary<TagName, Set<AttributeKey>> 
    private var cssProperties: Dictionary<TagName, Set<CSSPropertyName>> 
    private var enforcedAttributes: Dictionary<TagName, Dictionary<AttributeKey, AttributeValue>> 
    private var protocols: Dictionary<TagName, Dictionary<AttributeKey, Set<Protocol>>> 
    private var preserveRelativeLinks: Bool  
    private var urlWhitespaceMode: URLWhitespaceMode

    




    public static func none() -> Whitelist {
        return Whitelist()
    }

    





    public static func simpleText()throws ->Whitelist {
        return try Whitelist().addTags("b", "em", "i", "strong", "u")
    }

    










    public static func basic()throws->Whitelist {
        return try Whitelist()
            .addTags(
                "a", "b", "blockquote", "br", "cite", "code", "dd", "dl", "dt", "em",
                "i", "li", "ol", "p", "pre", "q", "small", "span", "strike", "strong", "sub",
                "sup", "u", "ul")

            .addAttributes("a", "href")
            .addAttributes("blockquote", "cite")
            .addAttributes("q", "cite")

            .addProtocols("a", "href", "ftp", "http", "https", "mailto")
            .addProtocols("blockquote", "cite", "http", "https")
            .addProtocols("cite", "cite", "http", "https")

            .addEnforcedAttribute("a", "rel", "nofollow")
    }

    





    public static func basicWithImages()throws->Whitelist {
        return try basic()
            .addTags("img")
            .addAttributes("img", "align", "alt", "height", "src", "title", "width")
            .addProtocols("img", "src", "http", "https")

    }

    








    public static func relaxed()throws->Whitelist {
        return try Whitelist()
            .addTags(
                "a", "b", "blockquote", "br", "caption", "cite", "code", "col",
                "colgroup", "dd", "div", "dl", "dt", "em", "h1", "h2", "h3", "h4", "h5", "h6",
                "i", "img", "li", "ol", "p", "pre", "q", "small", "span", "strike", "strong",
                "sub", "sup", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "u",
                "ul")

            .addAttributes("a", "href", "title")
            .addAttributes("blockquote", "cite")
            .addAttributes("col", "span", "width")
            .addAttributes("colgroup", "span", "width")
            .addAttributes("img", "align", "alt", "height", "src", "title", "width")
            .addAttributes("ol", "start", "type")
            .addAttributes("q", "cite")
            .addAttributes("table", "summary", "width")
            .addAttributes("td", "abbr", "axis", "colspan", "rowspan", "width")
            .addAttributes(
                "th", "abbr", "axis", "colspan", "rowspan", "scope",
                "width")
            .addAttributes("ul", "type")

            .addProtocols("a", "href", "ftp", "http", "https", "mailto")
            .addProtocols("blockquote", "cite", "http", "https")
            .addProtocols("cite", "cite", "http", "https")
            .addProtocols("img", "src", "http", "https")
            .addProtocols("q", "cite", "http", "https")
    }

    




    init() {
        tagNames = Set<TagName>()
        attributes = Dictionary<TagName, Set<AttributeKey>>()
        cssProperties = Dictionary<TagName, Set<CSSPropertyName>>()
        enforcedAttributes = Dictionary<TagName, Dictionary<AttributeKey, AttributeValue>>()
        protocols = Dictionary<TagName, Dictionary<AttributeKey, Set<Protocol>>>()
        preserveRelativeLinks = false
        urlWhitespaceMode = .allow
    }

    





    @discardableResult
    open func addTags(_ tags: String...) throws -> Whitelist {
        for tagName in tags {
            try Validate.notEmpty(string: tagName)
            tagNames.insert(TagName.valueOf(tagName))
        }
        return self
    }

    





    @discardableResult
    open func removeTags(_ tags: String...) throws -> Whitelist {
        try Validate.notNull(obj: tags)

        for tag in tags {
            try Validate.notEmpty(string: tag)
            let tagName: TagName = TagName.valueOf(tag)

            if(tagNames.contains(tagName)) { 
                tagNames.remove(tagName)
                attributes.removeValue(forKey: tagName)
                cssProperties.removeValue(forKey: tagName)
                enforcedAttributes.removeValue(forKey: tagName)
                protocols.removeValue(forKey: tagName)
            }
        }
        return self
    }

    








    @discardableResult
    open func addCSSProperties(_ tag: String, _ properties: String...) throws -> Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.isTrue(val: !properties.isEmpty, msg: "No CSS properties supplied.")

        let tagName = TagName.valueOf(tag)
        if !tagNames.contains(tagName) {
            tagNames.insert(tagName)
        }

        var propertySet = cssProperties[tagName] ?? Set<CSSPropertyName>()
        for property in properties {
            try Validate.notEmpty(string: property)
            propertySet.insert(CSSPropertyName.valueOf(property))
        }
        cssProperties[tagName] = propertySet

        return self
    }

    








    @discardableResult
    open func removeCSSProperties(_ tag: String, _ properties: String...) throws -> Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.isTrue(val: !properties.isEmpty, msg: "No CSS properties supplied.")

        let tagName = TagName.valueOf(tag)
        var propertySet = Set<CSSPropertyName>()
        for property in properties {
            try Validate.notEmpty(string: property)
            propertySet.insert(CSSPropertyName.valueOf(property))
        }

        if tagNames.contains(tagName), var currentSet = cssProperties[tagName] {
            for property in propertySet {
                currentSet.remove(property)
            }
            if currentSet.isEmpty {
                cssProperties.removeValue(forKey: tagName)
            } else {
                cssProperties[tagName] = currentSet
            }
        }

        if tag == ":all" {
            for name in cssProperties.keys {
                var currentSet = cssProperties[name]!
                for property in propertySet {
                    currentSet.remove(property)
                }
                if currentSet.isEmpty {
                    cssProperties.removeValue(forKey: name)
                } else {
                    cssProperties[name] = currentSet
                }
            }
        }

        return self
    }

    












    @discardableResult
    open func addAttributes(_ tag: String, _ keys: String...)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.isTrue(val: !keys.isEmpty, msg: "No attributes supplied.")

        let tagName = TagName.valueOf(tag)
        if (!tagNames.contains(tagName)) {
            tagNames.insert(tagName)
        }
        var attributeSet = Set<AttributeKey>()
        for key in keys {
            try Validate.notEmpty(string: key)
            attributeSet.insert(AttributeKey.valueOf(key))
        }

        if var currentSet = attributes[tagName] {
            for at in attributeSet {
                currentSet.insert(at)
            }
            attributes[tagName] = currentSet
        } else {
            attributes[tagName] = attributeSet
        }

        return self
    }

    












    @discardableResult
    open func removeAttributes(_ tag: String, _ keys: String...)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.isTrue(val: !keys.isEmpty, msg: "No attributes supplied.")

        let tagName: TagName = TagName.valueOf(tag)
        var attributeSet = Set<AttributeKey>()
        for key in keys {
            try Validate.notEmpty(string: key)
            attributeSet.insert(AttributeKey.valueOf(key))
        }

        if(tagNames.contains(tagName)) { 
            if var currentSet = attributes[tagName] {
                for l in attributeSet {
                    currentSet.remove(l)
                }
                attributes[tagName] = currentSet
                if(currentSet.isEmpty) { 
                    attributes.removeValue(forKey: tagName)
                }
            }

        }

        if(tag == ":all") { 
            for name in attributes.keys {
                var currentSet: Set<AttributeKey> = attributes[name]!
                for l in attributeSet {
                    currentSet.remove(l)
                }
                attributes[name] = currentSet
                if(currentSet.isEmpty) { 
                    attributes.removeValue(forKey: name)
                }
            }
        }
        return self
    }

    











    @discardableResult
    open func addEnforcedAttribute(_ tag: String, _ key: String, _ value: String)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.notEmpty(string: key)
        try Validate.notEmpty(string: value)

        let tagName: TagName = TagName.valueOf(tag)
        if (!tagNames.contains(tagName)) {
            tagNames.insert(tagName)
        }
        let attrKey: AttributeKey = AttributeKey.valueOf(key)
        let attrVal: AttributeValue = AttributeValue.valueOf(value)

        if (enforcedAttributes[tagName] != nil) {
            enforcedAttributes[tagName]?[attrKey] = attrVal
        } else {
            var attrMap: Dictionary<AttributeKey, AttributeValue> = Dictionary<AttributeKey, AttributeValue>()
            attrMap[attrKey] = attrVal
            enforcedAttributes[tagName] = attrMap
        }
        return self
    }

    






    @discardableResult
    open func removeEnforcedAttribute(_ tag: String, _ key: String)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.notEmpty(string: key)

        let tagName: TagName = TagName.valueOf(tag)
        if(tagNames.contains(tagName) && (enforcedAttributes[tagName] != nil)) {
            let attrKey: AttributeKey = AttributeKey.valueOf(key)
            var attrMap: Dictionary<AttributeKey, AttributeValue> = enforcedAttributes[tagName]!
            attrMap.removeValue(forKey: attrKey)
            enforcedAttributes[tagName] = attrMap

            if(attrMap.isEmpty) { 
                enforcedAttributes.removeValue(forKey: tagName)
            }
        }
        return self
    }

    













    @discardableResult
    open func preserveRelativeLinks(_ preserve: Bool) -> Whitelist {
        preserveRelativeLinks = preserve
        return self
    }

    









    @discardableResult
    open func urlWhitespace(_ mode: URLWhitespaceMode) -> Whitelist {
        urlWhitespaceMode = mode
        return self
    }

    













    @discardableResult
    open func addProtocols(_ tag: String, _ key: String, _ protocols: String...)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.notEmpty(string: key)

        let tagName: TagName = TagName.valueOf(tag)
        let attrKey: AttributeKey = AttributeKey.valueOf(key)
        var attrMap: Dictionary<AttributeKey, Set<Protocol>>
        var protSet: Set<Protocol>

        if (self.protocols[tagName] != nil) {
            attrMap = self.protocols[tagName]!
        } else {
            attrMap =  Dictionary<AttributeKey, Set<Protocol>>()
            self.protocols[tagName] = attrMap
        }

        if (attrMap[attrKey] != nil) {
            protSet = attrMap[attrKey]!
        } else {
            protSet = Set<Protocol>()
            attrMap[attrKey] = protSet
            self.protocols[tagName] = attrMap
        }
        for ptl in protocols {
            try Validate.notEmpty(string: ptl)
            let prot: Protocol = Protocol.valueOf(ptl)
            protSet.insert(prot)
        }
        attrMap[attrKey] = protSet
        self.protocols[tagName] = attrMap

        return self
    }

    









    @discardableResult
    open func removeProtocols(_ tag: String, _ key: String, _ protocols: String...)throws->Whitelist {
        try Validate.notEmpty(string: tag)
        try Validate.notEmpty(string: key)

        let tagName: TagName = TagName.valueOf(tag)
        let attrKey: AttributeKey = AttributeKey.valueOf(key)

        if(self.protocols[tagName] != nil) {
            var attrMap: Dictionary<AttributeKey, Set<Protocol>> = self.protocols[tagName]!
            if(attrMap[attrKey] != nil) {
                var protSet: Set<Protocol> = attrMap[attrKey]!
                for ptl in protocols {
                    try Validate.notEmpty(string: ptl)
                    let prot: Protocol = Protocol.valueOf(ptl)
                    protSet.remove(prot)
                }
                attrMap[attrKey] = protSet

                if(protSet.isEmpty) { 
                    attrMap.removeValue(forKey: attrKey)
                    if(attrMap.isEmpty) { 
                        self.protocols.removeValue(forKey: tagName)
                    }

                }
            }
            self.protocols[tagName] = attrMap
        }
        return self
    }

    




    public func isSafeTag(_ tag: [UInt8]) -> Bool {
        return tagNames.contains(TagName.valueOf(tag))
    }

    






    public func isSafeAttribute(_ tagName: String, _ el: Element, _ attr: Attribute)throws -> Bool {
        let tag: TagName = TagName.valueOf(tagName)
        let key: AttributeKey = AttributeKey.valueOf(attr.getKey())

        if attributes[tag]?.contains(key) ?? false {
            if let attrProts = protocols[tag] {
                if let protocols = attrProts[key] {
                    
                    return try testValidProtocol(el, attr, protocols)
                } else {
                    
                    return true
                }
            } else { 
                return true
            }
        }
        
        return try (tagName != ":all") && isSafeAttribute(":all", el, attr)
    }
    
    







    public func safeAttribute(_ tagName: String, _ el: Element, _ attr: Attribute)throws -> Attribute? {
        guard try isSafeAttribute(tagName, el, attr) else {
            return nil
        }

        let clonedAttr = attr.clone()

        if isStyleAttribute(attr), let allowedCSSProperties = configuredCSSProperties(for: tagName) {
            guard let sanitizedStyle = sanitizeStyleAttribute(attr.getValue(), allowedProperties: allowedCSSProperties) else {
                return nil
            }
            if sanitizedStyle != attr.getValue() {
                clonedAttr.setValue(value: sanitizedStyle.utf8Array)
            }
            return clonedAttr
        }

        
        
        
        
        guard isURLAttribute(tagName, attr) else {
            return clonedAttr
        }

        let resolutionCandidate = resolutionCandidateValue(el, attr)
        if !preserveRelativeLinks && shouldResolveURLAttribute(resolutionCandidate) {
            let resolved = resolveURL(el, resolutionCandidate)
            if !resolved.isEmpty {
                clonedAttr.setValue(value: resolved)
                return clonedAttr
            }
        }

        
        let originalValue = attr.getValueUTF8()
        let outputValue = urlWhitespaceMode.prepareForOutput(originalValue)
        if outputValue != originalValue {
            clonedAttr.setValue(value: outputValue)
        }

        return clonedAttr
    }

    
    private func isURLAttribute(_ tagName: String, _ attr: Attribute) -> Bool {
        let tag = TagName.valueOf(tagName)
        let key = AttributeKey.valueOf(attr.getKey())
        if protocols[tag]?[key] != nil {
            return true
        }
        return tagName != ":all" && isURLAttribute(":all", attr)
    }

    
    
    private func shouldResolveURLAttribute(_ normalizedValue: [UInt8]) -> Bool {
        if normalizedValue.first?.isWhitespace == true || normalizedValue.last?.isWhitespace == true {
            return false
        }
        if normalizedValue.first == TokeniserStateVars.slashByte {
            return true
        }
        let value = String(decoding: normalizedValue, as: UTF8.self)
        return URL(string: value)?.scheme?.isEmpty == false
    }

    
    
    private func resolutionCandidateValue(_ el: Element, _ attr: Attribute) -> [UInt8] {
        let rawValue = attr.getValueUTF8()
        let baseUri = el.getBaseUri()
        if baseUri.isEmpty {
            return rawValue
        }
        return rawValue.trim()
    }

    
    
    
    private func resolveWithTrimmedURL(_ el: Element, _ attr: Attribute) -> [UInt8] {
        resolveURL(el, resolutionCandidateValue(el, attr))
    }

    private func resolveURL(_ el: Element, _ normalizedValue: [UInt8]) -> [UInt8] {
        let baseUri = el.getBaseUri()
        let relUrl = String(decoding: normalizedValue, as: UTF8.self)
        let resolved = StringUtil.resolve(baseUri, relUrl: relUrl)
        return resolved.utf8Array
    }

    private func isStyleAttribute(_ attr: Attribute) -> Bool {
        AttributeKey.valueOf(attr.getKey()) == AttributeKey.valueOf("style")
    }

    private func configuredCSSProperties(for tagName: String) -> Set<CSSPropertyName>? {
        let tag = TagName.valueOf(tagName)
        let allTag = TagName.valueOf(":all")
        let tagProperties = cssProperties[tag]
        let allProperties = tagName == ":all" ? nil : cssProperties[allTag]

        guard tagProperties != nil || allProperties != nil else {
            return nil
        }

        var allowedProperties = Set<CSSPropertyName>()
        if let tagProperties {
            allowedProperties.formUnion(tagProperties)
        }
        if let allProperties {
            allowedProperties.formUnion(allProperties)
        }
        return allowedProperties
    }

    
    
    private func sanitizeStyleAttribute(_ style: String, allowedProperties: Set<CSSPropertyName>) -> String? {
        let safeDeclarations = parseStyleDeclarations(style).compactMap { declaration -> String? in
            let propertyName = declaration.name.lowercased()
            guard allowedProperties.contains(CSSPropertyName.valueOf(propertyName)) else {
                return nil
            }
            guard !isAlwaysUnsafeCSSProperty(propertyName),
                  isSafeCSSValue(declaration.value) else {
                return nil
            }
            return "\(propertyName):\(declaration.value)"
        }

        guard !safeDeclarations.isEmpty else {
            return nil
        }

        return safeDeclarations.joined(separator: "; ")
    }

    private func parseStyleDeclarations(_ style: String) -> [CSSDeclaration] {
        let styleWithoutComments = stripCSSComments(style)
        var declarations = [CSSDeclaration]()
        var buffer = ""
        var quote: Character?
        var isEscaped = false
        var parenthesisDepth = 0

        for character in styleWithoutComments {
            if let activeQuote = quote {
                buffer.append(character)
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == activeQuote {
                    quote = nil
                }
                continue
            }

            switch character {
            case "\"", "'":
                quote = character
                buffer.append(character)
            case "(":
                parenthesisDepth += 1
                buffer.append(character)
            case ")":
                parenthesisDepth = max(0, parenthesisDepth - 1)
                buffer.append(character)
            case ";" where parenthesisDepth == 0:
                if let declaration = parseStyleDeclaration(buffer) {
                    declarations.append(declaration)
                }
                buffer.removeAll(keepingCapacity: true)
            default:
                buffer.append(character)
            }
        }

        if let declaration = parseStyleDeclaration(buffer) {
            declarations.append(declaration)
        }

        return declarations
    }

    private func stripCSSComments(_ style: String) -> String {
        var result = ""
        var quote: Character?
        var isEscaped = false
        var index = style.startIndex

        while index < style.endIndex {
            let character = style[index]

            if let activeQuote = quote {
                result.append(character)
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == activeQuote {
                    quote = nil
                }
                index = style.index(after: index)
                continue
            }

            if character == "\"" || character == "'" {
                quote = character
                result.append(character)
                index = style.index(after: index)
                continue
            }

            if character == "/", style.index(after: index) < style.endIndex, style[style.index(after: index)] == "*" {
                index = style.index(index, offsetBy: 2)
                while index < style.endIndex {
                    if style[index] == "*",
                       style.index(after: index) < style.endIndex,
                       style[style.index(after: index)] == "/" {
                        index = style.index(index, offsetBy: 2)
                        break
                    }
                    index = style.index(after: index)
                }
                continue
            }

            result.append(character)
            index = style.index(after: index)
        }

        return result
    }

    private func isAlwaysUnsafeCSSProperty(_ propertyName: String) -> Bool {
        switch propertyName {
        case "behavior", "-moz-binding":
            return true
        default:
            return false
        }
    }

    private func isSafeCSSValue(_ value: String) -> Bool {
        let sanitized = stripCSSComments(value)
        let normalized = sanitized.lowercased()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)

        return !normalized.contains("expression(")
            && !normalized.contains("@import")
            && !normalized.contains("url(")
    }

    private func parseStyleDeclaration(_ declaration: String) -> CSSDeclaration? {
        let trimmedDeclaration = declaration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDeclaration.isEmpty else {
            return nil
        }

        var quote: Character?
        var isEscaped = false
        var parenthesisDepth = 0
        var colonIndex: String.Index?
        var index = trimmedDeclaration.startIndex

        while index < trimmedDeclaration.endIndex {
            let character = trimmedDeclaration[index]

            if let activeQuote = quote {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == activeQuote {
                    quote = nil
                }
            } else {
                switch character {
                case "\"", "'":
                    quote = character
                case "(":
                    parenthesisDepth += 1
                case ")":
                    parenthesisDepth = max(0, parenthesisDepth - 1)
                case ":" where parenthesisDepth == 0:
                    colonIndex = index
                    index = trimmedDeclaration.endIndex
                    continue
                default:
                    break
                }
            }

            index = trimmedDeclaration.index(after: index)
        }

        guard let colonIndex else {
            return nil
        }

        let name = trimmedDeclaration[..<colonIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        let valueStart = trimmedDeclaration.index(after: colonIndex)
        let value = trimmedDeclaration[valueStart...].trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty, !value.isEmpty else {
            return nil
        }

        return CSSDeclaration(name: name, value: value)
    }

    private func testValidProtocol(_ el: Element, _ attr: Attribute, _ protocols: Set<Protocol>) throws -> Bool {
        
        
        var checkedValue = resolveWithTrimmedURL(el, attr)
        if checkedValue.isEmpty {
            checkedValue = urlWhitespaceMode.prepareForValidation(attr.getValueUTF8())
        }

        for ptl in protocols {
            var prot: String = ptl.toString()

            if prot == "#" { 
                if isValidAnchor(checkedValue) {
                    return true
                } else {
                    continue
                }
            }

            prot += ":"

            if checkedValue.lowercased().hasPrefix(prot.utf8Array) {
                return true
            }

        }

        return false
    }

    private func isValidAnchor(_ value: [UInt8]) -> Bool {
        return value.starts(with: "#".utf8Array) && Pattern(".*\\s.*").matcher(in: String(decoding: value, as: UTF8.self)).count == 0
    }

    public func getEnforcedAttributes(_ tagName: String)throws->Attributes {
        let attrs: Attributes = Attributes()
        let tag: TagName = TagName.valueOf(tagName)
        if let keyVals: Dictionary<AttributeKey, AttributeValue> = enforcedAttributes[tag] {
            for entry in keyVals {
                try attrs.put(entry.key.toString(), entry.value.toString())
            }
        }
        return attrs
    }

    func isTextOnly() -> Bool {
        tagNames.isEmpty
    }

}



open class TagName: TypedValue {
    override init(_ value: String) {
        super.init(value)
    }
    
    init(_ value: [UInt8]) {
        super.init(String(decoding: value.lowercased(), as: UTF8.self))
    }

    static func valueOf(_ value: String) -> TagName {
        return TagName(value)
    }
    
    static func valueOf(_ value: [UInt8]) -> TagName {
        return TagName(value)
    }
}

open class  AttributeKey: TypedValue {
    override init(_ value: String) {
        super.init(value)
    }

    static func valueOf(_ value: String) -> AttributeKey {
        return AttributeKey(value)
    }
    
    static func valueOf(_ value: [UInt8]) -> AttributeKey {
        return AttributeKey(String(decoding: value, as: UTF8.self))
    }
}

open class CSSPropertyName: TypedValue {
    override init(_ value: String) {
        super.init(value.lowercased())
    }

    static func valueOf(_ value: String) -> CSSPropertyName {
        return CSSPropertyName(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

open class AttributeValue: TypedValue {
    override init(_ value: String) {
        super.init(value)
    }

    static func valueOf(_ value: String) -> AttributeValue {
        return AttributeValue(value)
    }
}

open class Protocol: TypedValue {
    override init(_ value: String) {
        super.init(value)
    }

    static func valueOf(_ value: String) -> Protocol {
        return Protocol(value)
    }
}

open class TypedValue {
    fileprivate let value: String

    init(_ value: String) {
        self.value = value
    }

    public func toString() -> String {
        return value
    }
}

extension TypedValue: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

public func == (lhs: TypedValue, rhs: TypedValue) -> Bool {
    if(lhs === rhs) {return true}
    return lhs.value == rhs.value
}

private struct CSSDeclaration {
    let name: String
    let value: String
}
