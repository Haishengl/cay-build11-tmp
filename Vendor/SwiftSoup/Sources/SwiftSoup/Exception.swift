






import Foundation

public enum ExceptionType: Sendable {
    case IllegalArgumentException
    case IOException
    case XmlDeclaration
    case MalformedURLException
    case CloneNotSupportedException
    case SelectorParseException
}

public enum Exception: Error {
    case Error(type:ExceptionType, Message: String)
}
