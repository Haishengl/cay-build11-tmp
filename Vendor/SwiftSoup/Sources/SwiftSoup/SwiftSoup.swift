






import Foundation

	









	public func parse(_ html: String, _ baseUri: String) throws -> Document {
		if looksLikeXml(html) {
			return try Parser.xmlParser().parseInput(html, baseUri)
		}
		return try Parser.parse(html, baseUri)
	}

	









    public func parse(_ data: Data, _ baseUri: String) throws -> Document {
        let bytes = [UInt8](data)
        if looksLikeXml(bytes) {
            return try Parser.xmlParser().parseInput(bytes, baseUri)
        }
        return try Parser.parse(data, baseUri)
    }

    






    public func parse(_ baseUri: String,
                      withBytes provider: (_ parse: (UnsafeBufferPointer<UInt8>) throws -> Document) throws -> Document) rethrows -> Document {
        return try Parser.parse(baseUri, withBytes: provider)
    }

    





    public func parse(withBytes provider: (_ parse: (UnsafeBufferPointer<UInt8>) throws -> Document) throws -> Document) rethrows -> Document {
        return try Parser.parse("", withBytes: provider)
    }

	









	public func parse(_ html: String, _ baseUri: String, _ parser: Parser) throws -> Document {
		return try parser.parseInput(html, baseUri)
	}

    









    public func parse(_ html: [UInt8], _ baseUri: String, _ parser: Parser) throws -> Document {
        return try parser.parseInput(html, baseUri)
    }

	







	public func parse(_ html: String) throws -> Document {
		return try parse(html, "")
	}

    







	public func parse(_ data: Data) throws -> Document {
		return try parse(data, "")
	}

    







    public func parseXML(_ xml: String, _ baseUri: String) throws -> Document {
        return try parse(xml, baseUri, Parser.xmlParser())
    }

    






    public func parseXML(_ xml: String) throws -> Document {
        return try parseXML(xml, "")
    }

    






    public func parseXML(_ data: Data, _ baseUri: String) throws -> Document {
        return try Parser.xmlParser().parseInput([UInt8](data), baseUri)
    }

    






    public func parseXML(_ data: Data) throws -> Document {
        return try parseXML(data, "")
    }

    






    public func parse(_ url: URL) throws -> Document {
        return try parse(Data(contentsOf: url), url.absoluteString)
    }

    






    public func parse(_ url: URL, _ parser: Parser) throws -> Document {
        return try parser.parseInput([UInt8](Data(contentsOf: url)), url.absoluteString)
    }

    

    







    public func parseHTML(_ html: String, _ baseUri: String) throws -> Document {
        return try Parser.parse(html, baseUri)
    }

    






    public func parseHTML(_ html: String) throws -> Document {
        return try parseHTML(html, "")
    }

    






    public func parseHTML(_ data: Data, _ baseUri: String) throws -> Document {
        return try Parser.parse(data, baseUri)
    }

    






    public func parseHTML(_ data: Data) throws -> Document {
        return try parseHTML(data, "")
    }

    

    private func looksLikeXml(_ string: String) -> Bool {
        var i = string.startIndex
        while i < string.endIndex && string[i].isWhitespace {
            i = string.index(after: i)
        }
        return string[i...].hasPrefix("<?xml")
    }

    private func looksLikeXml(_ bytes: [UInt8]) -> Bool {
        let xmlDecl: [UInt8] = [0x3C, 0x3F, 0x78, 0x6D, 0x6C] 
        var i = 0
        while i < bytes.count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) {
            i += 1
        }
        guard i + xmlDecl.count <= bytes.count else { return false }
        for j in 0..<xmlDecl.count {
            if bytes[i + j] != xmlDecl[j] { return false }
        }
        return true
    }

	















	















	















































	







	public func parseBodyFragment(_ bodyHtml: String, _ baseUri: String) throws -> Document {
		return try Parser.parseBodyFragment(bodyHtml, baseUri)
	}

	






	public func parseBodyFragment(_ bodyHtml: String) throws -> Document {
		return try Parser.parseBodyFragment(bodyHtml, "")
	}
























	









	public func clean(_ bodyHtml: String, _ baseUri: String, _ whitelist: Whitelist) throws -> String? {
		let dirty: Document = try parseBodyFragment(bodyHtml, baseUri)
		let cleaner: Cleaner = Cleaner(whitelist)
		let clean: Document = try cleaner.clean(dirty)
        let html = try clean.body()?.html()
        return normalizeTextOnlyNbsp(html, whitelist: whitelist)
	}

	








	public func clean(_ bodyHtml: String, _ whitelist: Whitelist) throws -> String? {
				return try clean(bodyHtml, "", whitelist)

	}

	










	public func clean(
        _ bodyHtml: String, _ baseUri: String, _ whitelist: Whitelist, _ outputSettings: OutputSettings
    ) throws -> String? {
		        let dirty: Document = try parseBodyFragment(bodyHtml, baseUri)

		let cleaner: Cleaner = Cleaner(whitelist)
		let clean: Document = try cleaner.clean(dirty)
		clean.outputSettings(outputSettings)
        let html = try clean.body()?.html()
        return normalizeTextOnlyNbsp(html, whitelist: whitelist)
	}

    private func normalizeTextOnlyNbsp(_ html: String?, whitelist: Whitelist) -> String? {
        guard whitelist.isTextOnly(), let html else {
            return html
        }

        var normalized = html.replacingOccurrences(of: "&nbsp;", with: " ")
        normalized = normalized.replacingOccurrences(
            of: "&#(?:160|x[aA]0);",
            with: " ",
            options: .regularExpression
        )
        return normalized
    }

	







    public func isValid(_ bodyHtml: String, _ whitelist: Whitelist) throws -> Bool {
        let dirty = try parseBodyFragment(bodyHtml, "")
        let cleaner  = Cleaner(whitelist)
        return try cleaner.isValid(dirty)
    }
