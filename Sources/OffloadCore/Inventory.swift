import Foundation

public struct SourceFile: Equatable, Sendable {
    public var relativePath: String
    public var size: UInt64
    public var url: URL

    public init(relativePath: String, size: UInt64, url: URL) {
        self.relativePath = relativePath
        self.size = size
        self.url = url
    }
}

public enum SourceInventory {
    /// Regular files under `root`, relative paths using `/`, folders preserved.
    /// Skips symlinks (so a card can't point the copy outside itself), AppleDouble
    /// files, `.DS_Store`, hidden names, partial leftovers, and `ascmhl` folders.
    public static func collect(root: URL) throws -> [SourceFile] {
        let info = POSIX.fileInfo(root.path)
        guard info.kind == .directory else {
            throw OffloadError.sourceMissing(root.path)
        }
        var found: [SourceFile] = []
        try walk(root: root, directory: root, into: &found)
        found.sort { $0.relativePath < $1.relativePath }
        return found
    }

    private static func walk(root: URL, directory: URL, into found: inout [SourceFile]) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for name in names.sorted() {
            if shouldSkip(name) { continue }
            let url = directory.appendingPathComponent(name)
            let info = POSIX.fileInfo(url.path)
            switch info.kind {
            case .directory:
                try walk(root: root, directory: url, into: &found)
            case .file:
                let relative = relativePath(root: root, file: url)
                if relative.contains("..") { continue }
                found.append(SourceFile(relativePath: relative, size: info.size, url: url))
            case .symlink, .other, .missing:
                continue
            }
        }
    }

    static func shouldSkip(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return true }
        if name.hasPrefix(".") { return true }
        if name.hasPrefix("._") { return true }
        if name == ".DS_Store" { return true }
        if name.hasSuffix(partialSuffix) { return true }
        if name == "ascmhl" { return true }
        return false
    }

    private static func relativePath(root: URL, file: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        var filePath = file.standardizedFileURL.path
        if filePath.hasPrefix(rootPath) {
            filePath.removeFirst(rootPath.count)
        }
        while filePath.hasPrefix("/") {
            filePath.removeFirst()
        }
        return filePath
    }
}
