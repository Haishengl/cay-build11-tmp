






import Foundation

private let uppercaseSet = CharacterSet.uppercaseLetters
private let lowercaseSet = CharacterSet.lowercaseLetters
private let alphaSet = CharacterSet.letters
private let alphaNumericSet = CharacterSet.alphanumerics
private let symbolSet = CharacterSet.symbols
private let digitSet = CharacterSet.decimalDigits

extension UnicodeScalar {
    public static let Ampersand: UnicodeScalar = "&"
    public static let LessThan: UnicodeScalar = "<"
    public static let GreaterThan: UnicodeScalar = ">"

    public static let Space: UnicodeScalar = " "
	public static let BackslashF: UnicodeScalar = UnicodeScalar(12)
    public static let BackslashT: UnicodeScalar = "\t"
    public static let BackslashN: UnicodeScalar = "\n"
    public static let BackslashR: UnicodeScalar = "\r"
    public static let Slash: UnicodeScalar = "/"

    public static let FormFeed: UnicodeScalar = "\u{000B}"
    public static let VerticalTab: UnicodeScalar = "\u{000C}"

	func isMemberOfCharacterSet(_ set: CharacterSet) -> Bool {
		return set.contains(self)
	}

	
	var isWhitespace: Bool {

		switch self {

		case UnicodeScalar.Space, UnicodeScalar.BackslashT, UnicodeScalar.BackslashN, UnicodeScalar.BackslashR, UnicodeScalar.BackslashF: return true

		case UnicodeScalar.FormFeed, UnicodeScalar.VerticalTab: return true 

		default: return false

		}

	}

	
	var isUppercase: Bool {
		return isMemberOfCharacterSet(uppercaseSet)
	}

	
	var isLowercase: Bool {
		return isMemberOfCharacterSet(lowercaseSet)

	}

	var uppercase: UnicodeScalar {
		let str = String(self).uppercased()
		return str.unicodeScalar(0)
	}
}
