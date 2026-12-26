import Foundation
import PDFKit
#if os(macOS)
import AppKit
import Darwin
#endif

/// Safely copies incoming external PDF files (from macOS Print Dialog "PDF" workflows, Finder Open-With,
/// Dock drops, CLI `--print`, or iOS Share Sheet) into a private staging folder before connection completes,
/// preserving or recovering the document's human-readable title.
public enum DPTIncomingPDFStager {
    private static var stagingRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DigitalPaperRemote-Incoming", isDirectory: true)
    }

    public static func isPDFFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "dptkey" { return false }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        if ext == "pdf" { return true }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), !head.isEmpty else { return false }
        return head.range(of: Data("%PDF-".utf8)) != nil
    }

    public static func stagePDF(from sourceURL: URL) -> URL? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        guard isPDFFile(sourceURL) else { return nil }

        let fileName = resolvedPDFFileName(for: sourceURL)
        let jobDir = stagingRootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dstURL = jobDir.appendingPathComponent(fileName, isDirectory: false)

        do {
            try FileManager.default.createDirectory(at: jobDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: dstURL)
            return dstURL
        } catch {
            try? FileManager.default.removeItem(at: jobDir)
            return nil
        }
    }

    public static func cleanupStagedPDF(_ stagedURL: URL) {
        let parent = stagedURL.deletingLastPathComponent()
        if parent.deletingLastPathComponent().lastPathComponent == "DigitalPaperRemote-Incoming" {
            try? FileManager.default.removeItem(at: parent)
        } else if stagedURL.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
            try? FileManager.default.removeItem(at: stagedURL)
        }
    }

    private static func resolvedPDFFileName(for sourceURL: URL) -> String {
        let rawName = sourceURL.lastPathComponent
        let hasPDFExt = sourceURL.pathExtension.lowercased() == "pdf"
        let rawStem = (rawName as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var chosenStem = rawStem
        if shouldPreferEmbeddedTitle(rawStem: rawStem, hasPDFExtension: hasPDFExt),
           let doc = PDFDocument(url: sourceURL),
           let metaTitle = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !metaTitle.isEmpty {
            chosenStem = metaTitle
        }

        let sanitized = sanitizeStem(chosenStem)
        return "\(sanitized).pdf"
    }

    private static func shouldPreferEmbeddedTitle(rawStem: String, hasPDFExtension: Bool) -> Bool {
        if rawStem.isEmpty || !hasPDFExtension { return true }
        let lower = rawStem.lowercased()
        if lower == "untitled" || lower == "unnamed document" || rawStem == "未命名" || rawStem == "未命名文件" {
            return true
        }
        if lower.hasPrefix("printing.") || lower.hasPrefix("pmprinting") || lower.hasPrefix("tmp.") {
            return true
        }
        return false
    }

    private static func sanitizeStem(_ raw: String) -> String {
        var s = raw
        for bad in ["/", ":", "\0", "\r", "\n", "\t"] {
            s = s.replacingOccurrences(of: bad, with: "-")
        }
        while s.lowercased().hasSuffix(".pdf") {
            s = String(s.dropLast(4))
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        if s.count > 160 {
            s = String(s.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.isEmpty ? "Printed Document" : s
    }
}

#if os(macOS)
public enum DPTMacPDFPrintServiceError: LocalizedError {
    case notRunningFromAppBundle
    case unexpectedDirectoryConflict(String)
    case unlinkFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .notRunningFromAppBundle:
            return "Paper Remote must be run as a .app bundle to register in macOS PDF Services."
        case .unexpectedDirectoryConflict(let path):
            return "Refusing to overwrite existing directory at \(path)."
        case .unlinkFailed(let code):
            return String(cString: strerror(code))
        }
    }
}

public enum DPTMacPDFPrintServiceStatus: Equatable {
    case installed(targetPath: String, isCurrentApp: Bool)
    case broken(targetPath: String)
    case notInstalled

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }
}

/// Registers "Print PDF to Paper Remote" inside `~/Library/PDF Services` so every macOS Print dialog
/// (Safari, Preview, Chrome, Pages, Keynote, Word, etc.) shows it in the bottom-left "PDF" menu,
/// matching Sony's official Mac integration without requiring root privileges or background daemons.
public enum DPTMacPDFPrintService {
    public static let menuTitle = "Print PDF to Paper Remote"
    private static let disabledDefaultsKey = "dpt.disableMacPDFPrintService"

    public static var pdfServicesDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/PDF Services", isDirectory: true)
    }

    public static var serviceItemURL: URL {
        pdfServicesDirectoryURL.appendingPathComponent(menuTitle, isDirectory: false)
    }

    public static func currentStatus() -> DPTMacPDFPrintServiceStatus {
        let path = serviceItemURL.path
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else {
            return .notInstalled
        }

        let currentAppPath = Bundle.main.bundleURL.standardizedFileURL.path
        let fileType = st.st_mode & S_IFMT

        if fileType == S_IFLNK {
            guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                return .broken(targetPath: path)
            }
            let resolvedURL = URL(fileURLWithPath: dest, relativeTo: pdfServicesDirectoryURL).standardizedFileURL
            if FileManager.default.fileExists(atPath: resolvedURL.path) {
                return .installed(
                    targetPath: resolvedURL.path,
                    isCurrentApp: resolvedURL.path == currentAppPath
                )
            } else {
                return .broken(targetPath: resolvedURL.path)
            }
        }

        if let resolvedAlias = try? URL(resolvingAliasFileAt: serviceItemURL),
           FileManager.default.fileExists(atPath: resolvedAlias.path) {
            let stdPath = resolvedAlias.standardizedFileURL.path
            return .installed(
                targetPath: stdPath,
                isCurrentApp: stdPath == currentAppPath
            )
        }

        return .broken(targetPath: path)
    }

    public static func install(targetAppURL: URL = Bundle.main.bundleURL) throws {
        let appURL = targetAppURL.standardizedFileURL
        guard appURL.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: appURL.path) else {
            throw DPTMacPDFPrintServiceError.notRunningFromAppBundle
        }

        try FileManager.default.createDirectory(at: pdfServicesDirectoryURL, withIntermediateDirectories: true)
        try removeExistingEntryIfPresent()
        try FileManager.default.createSymbolicLink(atPath: serviceItemURL.path, withDestinationPath: appURL.path)
        UserDefaults.standard.set(false, forKey: disabledDefaultsKey)
    }

    public static func uninstall() throws {
        try removeExistingEntryIfPresent()
        UserDefaults.standard.set(true, forKey: disabledDefaultsKey)
    }

    /// Automatically installs or updates `~/Library/PDF Services/Print PDF to Paper Remote` on app launch
    /// unless the user explicitly turned it off in Settings. If the user moved `DigitalPaperRemote.app`
    /// (for example from Downloads to `/Applications`), this heals the symlink target automatically.
    public static func syncOnAppLaunch() {
        let appURL = Bundle.main.bundleURL.standardizedFileURL
        guard appURL.pathExtension.lowercased() == "app" else { return }
        if appURL.path.hasPrefix("/tmp/") || appURL.path.hasPrefix("/private/tmp/") {
            return
        }
        guard !UserDefaults.standard.bool(forKey: disabledDefaultsKey) else { return }

        switch currentStatus() {
        case .installed(_, isCurrentApp: true):
            return
        case .installed(_, isCurrentApp: false), .broken, .notInstalled:
            try? install(targetAppURL: appURL)
        }
    }

    public static func revealInFinder() {
        try? FileManager.default.createDirectory(at: pdfServicesDirectoryURL, withIntermediateDirectories: true)
        var st = Darwin.stat()
        if Darwin.lstat(serviceItemURL.path, &st) == 0 {
            NSWorkspace.shared.activateFileViewerSelecting([serviceItemURL])
        } else {
            NSWorkspace.shared.open(pdfServicesDirectoryURL)
        }
    }

    private static func removeExistingEntryIfPresent() throws {
        let path = serviceItemURL.path
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFDIR {
            throw DPTMacPDFPrintServiceError.unexpectedDirectoryConflict(path)
        }
        if Darwin.unlink(path) != 0 && errno != ENOENT {
            throw DPTMacPDFPrintServiceError.unlinkFailed(errno)
        }
    }
}
#endif
