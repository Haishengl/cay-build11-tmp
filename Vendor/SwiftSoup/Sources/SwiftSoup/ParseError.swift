






import Foundation




open class ParseError {
    private let pos: Int
    private let errorMsg: String

    init(_ pos: Int, _ errorMsg: String) {
        self.pos = pos
        self.errorMsg = errorMsg
    }

    



    open func getErrorMessage() -> String {
        return errorMsg
    }

    



    open func getPosition() -> Int {
    return pos
    }

    open func toString() -> String {
        return "\(pos): " + errorMsg
    }
}
