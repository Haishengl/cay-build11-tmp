






import Foundation




open class BooleanAttribute: Attribute {
    



    @usableFromInline
    init(key: [UInt8]) throws {
        try super.init(key: key, value: [])
    }

    @usableFromInline
    init(keySlice: ByteSlice) throws {
        try super.init(keySlice: keySlice, valueSlice: ByteSlice.empty)
    }

    public convenience init(keySlice: ArraySlice<UInt8>) throws {
        try self.init(key: Array(keySlice))
    }

    override public func isBooleanAttribute() -> Bool {
        return true
    }
}
