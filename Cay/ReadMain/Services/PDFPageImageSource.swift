import Foundation
import PDFKit
import UIKit

struct PDFPageImageRequest: Sendable {
    let bookId: String
    let fileName: String
    let pageIndex: Int
}

struct PDFDocumentMetadata: Sendable {
    let title: String?
    let author: String?
    let pageCount: Int
    let coverData: Data?
}

nonisolated enum PDFPageImageSource {
    static let scheme = "cay-pdf-page"

    static func makeURL(bookId: String, fileName: String, pageIndex: Int) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = bookId
        components.path = "/\(pageIndex)"
        components.queryItems = [URLQueryItem(name: "file", value: fileName)]
        return components.string ?? "\(scheme)://\(bookId)/\(pageIndex)"
    }

    static func parse(_ value: String) -> PDFPageImageRequest? {
        guard let components = URLComponents(string: value),
              components.scheme == scheme,
              let bookId = components.host,
              !bookId.isEmpty,
              let pageIndex = Int(components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
              pageIndex >= 0,
              let fileName = components.queryItems?.first(where: { $0.name == "file" })?.value,
              !fileName.isEmpty else {
            return nil
        }
        return PDFPageImageRequest(bookId: bookId, fileName: fileName, pageIndex: pageIndex)
    }

    static func fileURL(for fileName: String) -> URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsPath.appendingPathComponent("Books").appendingPathComponent(fileName)
    }

    static func inspectDocument(at url: URL) -> PDFDocumentMetadata? {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return nil }
        let title = cleanMetadata(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)
        let author = cleanMetadata(document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String)
        let coverData = renderPage(document: document, pageIndex: 0, maxPixelSize: 720)?.jpegData(compressionQuality: 0.82)
        return PDFDocumentMetadata(
            title: title,
            author: author,
            pageCount: document.pageCount,
            coverData: coverData
        )
    }

    static func directoryChapters(at url: URL, pageCount: Int) -> [LocalChapter] {
        guard pageCount > 0 else { return [] }
        guard let document = PDFDocument(url: url),
              let outlineRoot = document.outlineRoot else {
            return pageDirectory(pageCount: pageCount)
        }

        var outlineItems: [(title: String, pageIndex: Int, order: Int)] = []

        func visit(_ outline: PDFOutline, depth: Int) {
            for childIndex in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: childIndex) else { continue }
                if let page = child.destination?.page {
                    let pageIndex = document.index(for: page)
                    if pageIndex >= 0, pageIndex < pageCount {
                        let fallbackTitle = "第\(pageIndex + 1)页"
                        let label = cleanMetadata(child.label) ?? fallbackTitle
                        let prefix = depth > 0 ? String(repeating: "  ", count: depth) : ""
                        outlineItems.append(("\(prefix)\(label)", pageIndex, outlineItems.count))
                    }
                }
                if child.numberOfChildren > 0 {
                    visit(child, depth: depth + 1)
                }
            }
        }

        visit(outlineRoot, depth: 0)
        guard !outlineItems.isEmpty else { return pageDirectory(pageCount: pageCount) }

        return outlineItems
            .sorted { lhs, rhs in
                if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
                return lhs.order < rhs.order
            }
            .enumerated()
            .map { index, item in
                LocalChapter(
                    id: index,
                    title: item.title,
                    startPosition: item.pageIndex,
                    endPosition: min(item.pageIndex + 1, pageCount)
                )
            }
    }

    static func renderPage(document: PDFDocument, pageIndex: Int, maxPixelSize: CGFloat = 2048) -> UIImage? {
        guard let page = document.page(at: pageIndex) else { return nil }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let longestSide = max(bounds.width, bounds.height)
        let scale = maxPixelSize / longestSide
        let imageSize = CGSize(
            width: max(1, floor(bounds.width * scale)),
            height: max(1, floor(bounds.height * scale))
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: imageSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: imageSize))

            let cgContext = context.cgContext
            cgContext.saveGState()
            cgContext.translateBy(x: 0, y: imageSize.height)
            cgContext.scaleBy(x: imageSize.width / bounds.width, y: -imageSize.height / bounds.height)
            cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .cropBox, to: cgContext)
            cgContext.restoreGState()
        }
    }

    private static func cleanMetadata(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func pageDirectory(pageCount: Int) -> [LocalChapter] {
        (0..<pageCount).map { index in
            LocalChapter(
                id: index,
                title: "第\(index + 1)页",
                startPosition: index,
                endPosition: index + 1
            )
        }
    }
}