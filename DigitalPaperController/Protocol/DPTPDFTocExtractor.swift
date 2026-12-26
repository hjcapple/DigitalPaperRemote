import CoreGraphics
import Foundation
import PDFKit

public enum DPTPDFTocExtractor {
    public static var pdfCacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("DigitalPaperController/pdfs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func cachedFileURL(documentId: String, modifiedDate: String?) -> URL {
        let safeMod = (modifiedDate ?? "v1")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return pdfCacheDirectory.appendingPathComponent("\(documentId)_\(safeMod).pdf")
    }

    public static func storeCachedPDF(data: Data, documentId: String, modifiedDate: String?) -> URL? {
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: pdfCacheDirectory, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent.hasPrefix("\(documentId)_") {
                try? fm.removeItem(at: f)
            }
        }
        let dst = cachedFileURL(documentId: documentId, modifiedDate: modifiedDate)
        do {
            try data.write(to: dst, options: .atomic)
            return dst
        } catch {
            return nil
        }
    }

    /// Parses the hierarchical PDF outline (Table of Contents) from a PDF file URL.
    /// If the PDF has no embedded `PDFOutline` bookmarks (e.g. exported via macOS Print-to-PDF),
    /// automatically falls back to smart heading structure extraction from page text & font metrics.
    public static func extractTOC(from fileURL: URL) -> [DPTTocItem] {
        guard let pdfDoc = PDFDocument(url: fileURL) else {
            return []
        }
        if let root = pdfDoc.outlineRoot {
            let embedded = parseChildren(of: root, in: pdfDoc, level: 0)
            if !embedded.isEmpty {
                return embedded
            }
        }
        return extractSmartHeadingsFallback(from: pdfDoc)
    }

    private static func parseChildren(of parent: PDFOutline, in doc: PDFDocument, level: Int) -> [DPTTocItem] {
        guard level < 10 else { return [] }
        var items: [DPTTocItem] = []
        let count = parent.numberOfChildren
        guard count > 0 else { return [] }

        for idx in 0..<count {
            guard let child = parent.child(at: idx) else { continue }
            let rawTitle = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? String(localized: "Untitled Section") : rawTitle

            let pageNum = resolvePageNumber(for: child, in: doc)
            let subItems = parseChildren(of: child, in: doc, level: level + 1)

            if let page = pageNum {
                items.append(
                    DPTTocItem(
                        title: title,
                        pageNumber: page,
                        level: level,
                        children: subItems.isEmpty ? nil : subItems
                    )
                )
            } else if let firstChildPage = subItems.first?.pageNumber {
                items.append(
                    DPTTocItem(
                        title: title,
                        pageNumber: firstChildPage,
                        level: level,
                        children: subItems
                    )
                )
            }
        }

        return items
    }

    private static func resolvePageNumber(for outline: PDFOutline, in doc: PDFDocument) -> Int? {
        if let destPage = outline.destination?.page {
            let idx = doc.index(for: destPage)
            if idx != NSNotFound {
                return idx + 1
            }
        }
        if let goTo = outline.action as? PDFActionGoTo,
           let destPage = goTo.destination.page {
            let idx = doc.index(for: destPage)
            if idx != NSNotFound {
                return idx + 1
            }
        }
        return nil
    }

    // MARK: - Smart Text Heading Fallback (for Print-to-PDF documents stripped of PDFOutline)

    private struct FlatHeading {
        let title: String
        let pageNumber: Int
        let depth: Int // 0 = chapter, 1 = X.Y, 2 = X.Y.Z
    }

    private static func extractSmartHeadingsFallback(from doc: PDFDocument) -> [DPTTocItem] {
        // Matches:
        // 1) CJK/English chapter titles (e.g. Chapter 1, Di 1 Zhang, Appendix A)
        // 2) Top-level numbered chapters (e.g. "5. C++14: ...", short title <= 24 chars, no sentence comma/period)
        // 3) Multi-level numbered sections (e.g. "4.2.2 ...", "10.6.2 ...", <= 36 chars, no sentence comma/period)
        let cjkNums = "0-9\\u{4E00}\\u{4E8C}\\u{4E09}\\u{56DB}\\u{4E94}\\u{516D}\\u{4E03}\\u{516B}\\u{4E5D}\\u{5341}\\u{767E}"
        let cjkUnits = "\\u{7AE0}\\u{8282}\\u{7BC0}\\u{7BC7}\\u{90E8}\\u{5377}\\u{56DE}"
        let cjkAppendix = "\\u{9644}[\\u{5F55}\\u{9304}]"
        let chapterPattern = "^(?:\\u{7B2C}\\s*[\(cjkNums)]+\\s*[\(cjkUnits)]|\(cjkAppendix)\\s*[A-Z\(cjkNums)]?|Chapter\\s+\\d+)\\b.*$"

        guard let cnChapterRegex = try? NSRegularExpression(pattern: chapterPattern, options: [.caseInsensitive]),
              let topNumberRegex = try? NSRegularExpression(pattern: #"^([1-9][0-9]?)\.\s+([\p{Han}A-Za-z].{1,22})$"#),
              let subSectionRegex = try? NSRegularExpression(pattern: #"^([1-9][0-9]?(?:\.[0-9]{1,2}){1,3})\s+([\p{Han}A-Za-z].{1,34})$"#) else {
            return []
        }

        let forbiddenPunct = CharacterSet(charactersIn: "\u{FF0C}\u{3002}\u{FF1B}\u{FF01}\u{FF09})\u{3011}")
        var flat: [FlatHeading] = []

        let totalPages = doc.pageCount
        for pIdx in 0..<totalPages {
            guard let rawText = doc.page(at: pIdx)?.string else { continue }
            let rawLines = rawText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            guard !rawLines.isEmpty else { continue }
            // Skip running page header (first line if repeated/short) and bottom page number (last line if numeric)
            let startIdx = (rawLines.count > 2) ? 1 : 0
            let endIdx = (rawLines.count > 1 && Int(rawLines.last!) != nil) ? (rawLines.count - 1) : rawLines.count
            guard startIdx < endIdx else { continue }

            for line in rawLines[startIdx..<endIdx] {
                if line.rangeOfCharacter(from: forbiddenPunct) != nil { continue }
                // Skip TOC dot-leader lines (`...... 42`)
                if line.contains("...") || line.contains("\u{2026}\u{2026}") || line.contains(" . . ") { continue }

                let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)

                if cnChapterRegex.firstMatch(in: line, range: nsRange) != nil, line.count <= 34 {
                    flat.append(FlatHeading(title: line, pageNumber: pIdx + 1, depth: 0))
                } else if let m = subSectionRegex.firstMatch(in: line, range: nsRange),
                          let numRange = Range(m.range(at: 1), in: line) {
                    let dots = line[numRange].filter { $0 == "." }.count
                    flat.append(FlatHeading(title: line, pageNumber: pIdx + 1, depth: min(dots, 2)))
                } else if topNumberRegex.firstMatch(in: line, range: nsRange) != nil {
                    // Reject numbered list items containing full-width colon explanation sentences (> 10 chars after colon)
                    if let colonIdx = line.firstIndex(of: "\u{FF1A}") {
                        let afterCount = line.distance(from: colonIdx, to: line.endIndex)
                        if afterCount > 11 { continue }
                    }
                    flat.append(FlatHeading(title: line, pageNumber: pIdx + 1, depth: 0))
                }
            }
        }

        guard flat.count >= 2 else { return [] }
        return buildHierarchy(from: flat)
    }

    private static func buildHierarchy(from flat: [FlatHeading]) -> [DPTTocItem] {
        // Group depth > 0 items under preceding depth == 0 / depth == 1 parents cleanly
        var roots: [DPTTocItem] = []
        var i = 0
        while i < flat.count {
            let cur = flat[i]
            if cur.depth == 0 {
                var j = i + 1
                var subSlice: [FlatHeading] = []
                while j < flat.count && flat[j].depth > 0 {
                    subSlice.append(flat[j])
                    j += 1
                }
                let children = buildLevel1Children(from: subSlice)
                roots.append(
                    DPTTocItem(
                        title: cur.title,
                        pageNumber: cur.pageNumber,
                        level: 0,
                        children: children.isEmpty ? nil : children
                    )
                )
                i = j
            } else {
                // Orphan sub-heading before first depth-0 chapter in partial printouts
                var j = i + 1
                var sub2: [DPTTocItem] = []
                if cur.depth == 1 {
                    while j < flat.count && flat[j].depth > 1 {
                        sub2.append(DPTTocItem(title: flat[j].title, pageNumber: flat[j].pageNumber, level: 2))
                        j += 1
                    }
                }
                roots.append(
                    DPTTocItem(
                        title: cur.title,
                        pageNumber: cur.pageNumber,
                        level: cur.depth,
                        children: sub2.isEmpty ? nil : sub2
                    )
                )
                i = j
            }
        }
        return roots
    }

    private static func buildLevel1Children(from slice: [FlatHeading]) -> [DPTTocItem] {
        var out: [DPTTocItem] = []
        var i = 0
        while i < slice.count {
            let cur = slice[i]
            if cur.depth == 1 {
                var j = i + 1
                var level2: [DPTTocItem] = []
                while j < slice.count && slice[j].depth > 1 {
                    level2.append(DPTTocItem(title: slice[j].title, pageNumber: slice[j].pageNumber, level: 2))
                    j += 1
                }
                out.append(
                    DPTTocItem(
                        title: cur.title,
                        pageNumber: cur.pageNumber,
                        level: 1,
                        children: level2.isEmpty ? nil : level2
                    )
                )
                i = j
            } else {
                out.append(DPTTocItem(title: cur.title, pageNumber: cur.pageNumber, level: cur.depth))
                i += 1
            }
        }
        return out
    }

    /// Finds the ID of the deepest TOC entry whose `pageNumber <= currentPage`.
    public static func activeTocItemId(in items: [DPTTocItem], forPage currentPage: Int) -> UUID? {
        var bestMatch: (id: UUID, page: Int, level: Int)?

        func walk(_ list: [DPTTocItem]) {
            for item in list {
                if item.pageNumber <= currentPage {
                    if let cur = bestMatch {
                        if item.pageNumber > cur.page || (item.pageNumber == cur.page && item.level >= cur.level) {
                            bestMatch = (item.id, item.pageNumber, item.level)
                        }
                    } else {
                        bestMatch = (item.id, item.pageNumber, item.level)
                    }
                }
                if let children = item.children {
                    walk(children)
                }
            }
        }

        walk(items)
        return bestMatch?.id
    }
}
