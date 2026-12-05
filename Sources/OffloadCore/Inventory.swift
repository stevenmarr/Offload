import Foundation

public struct ResolvedSource: Equatable, Sendable {
    public var root: URL
    /// Nil when the selection is one folder and every file under it should be copied.
    public var include: Set<String>?
    public var files: [SourceFile]

    public init(root: URL, include: Set<String>?, files: [SourceFile]) {
        self.root = root
        self.include = include
        self.files = files
    }
}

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

    /// One folder copies everything inside it. A mix of files and folders copies only
    /// what was selected, with paths relative to their common parent. A mounted card
    /// is just a folder, so dropping a volume uses this same path.
    public static func resolve(_ selections: [URL]) throws -> ResolvedSource {
        let urls = selections
            .map(\.standardizedFileURL)
            .filter { POSIX.fileInfo($0.path).kind == .file || POSIX.fileInfo($0.path).kind == .directory }
        guard !urls.isEmpty else {
            throw OffloadError.sourceMissing("Choose at least one file or folder")
        }
        if urls.count == 1, POSIX.fileInfo(urls[0].path).kind == .directory {
            let files = try collect(root: urls[0])
            guard !files.isEmpty else {
                throw OffloadError.sourceMissing("That folder has no media files")
            }
            return ResolvedSource(root: urls[0], include: nil, files: files)
        }
        let rootPath = commonDirectory(of: urls.map(\.path))
        if rootPath == "/" {
            throw OffloadError.sourceMissing("Select files from one card or folder")
        }
        let root = URL(fileURLWithPath: rootPath)
        var files: [SourceFile] = []
        for url in urls {
            let info = POSIX.fileInfo(url.path)
            if info.kind == .directory {
                let prefix = relativePath(root: root, file: url)
                let nested = try collect(root: root).filter { file in
                    prefix.isEmpty || file.relativePath == prefix || file.relativePath.hasPrefix(prefix + "/")
                }
                files.append(contentsOf: nested)
            } else if info.kind == .file {
                let relative = relativePath(root: root, file: url)
                guard !relative.isEmpty, !relative.contains("..") else { continue }
                files.append(SourceFile(relativePath: relative, size: info.size, url: url))
            }
        }
        var seen = Set<String>()
        files = files.filter { seen.insert($0.relativePath).inserted }
        files.sort { $0.relativePath < $1.relativePath }
        guard !files.isEmpty else {
            throw OffloadError.sourceMissing("Nothing to copy in that selection")
        }
        return ResolvedSource(root: root, include: Set(files.map(\.relativePath)), files: files)
    }

    static func commonDirectory(of paths: [String]) -> String {
        let parts = paths.map { $0.split(separator: "/").map(String.init) }
        guard var common = parts.first else { return "/" }
        for next in parts.dropFirst() {
            var shared: [String] = []
            for pair in zip(common, next) {
                if pair.0 == pair.1 { shared.append(pair.0) } else { break }
            }
            common = shared
        }
        let joined = "/" + common.joined(separator: "/")
        if paths.contains(joined), POSIX.fileInfo(joined).kind == .file {
            return URL(fileURLWithPath: joined).deletingLastPathComponent().path
        }
        return common.isEmpty ? "/" : joined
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
