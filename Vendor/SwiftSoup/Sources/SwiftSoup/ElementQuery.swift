
























public protocol ElementQuery {
    
    
    
    
    func attr(_ attributeKey: String) throws -> String

    
    
    
    
    func hasAttr(_ attributeKey: String) -> Bool

    
    
    
    
    func hasClass(_ className: String) -> Bool

    
    
    
    func val() throws -> String

    
    
    
    
    func text(trimAndNormaliseWhitespace: Bool) throws -> String

    
    
    
    func hasText() -> Bool

    
    
    
    func html() throws -> String

    
    
    
    func outerHtml() throws -> String

    
    
    
    
    func select(_ cssQuery: String) throws -> Elements

    
    
    
    
    func select(_ evaluator: Evaluator) throws -> Elements
}

extension ElementQuery {
    
    
    
    public func text() throws -> String {
        return try text(trimAndNormaliseWhitespace: true)
    }
}



extension Element: ElementQuery {}
extension Elements: ElementQuery {}
