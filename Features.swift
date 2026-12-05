import AppKit
import Foundation
import SwiftUI

// Logic behind tags, cross-folder search, undoable file operations and the shelf.
// The views live in App.swift.

// MARK: - Finder tags

struct FileTag: Hashable {
    let name: String
    /// Finder's colour number: 0 none, 1 gray, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange.
    let color: Int

    static func nsColor(_ color: Int) -> NSColor? {
        switch color {
        case 1: return .systemGray
        case 2: return .systemGreen
        case 3: return .systemPurple
        case 4: return .systemBlue
        case 5: return .systemYellow
        case 6: return .systemRed
        case 7: return .systemOrange
        default: return nil
        }
    }

    /// Round swatch for menus; a hollow ring when the tag has no colour.
    var swatch: NSImage {
        let img = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5))
            if let c = FileTag.nsColor(color) {
                c.setFill(); path.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke(); path.lineWidth = 1; path.stroke()
            }
            return true
        }
        return img
    }
}

enum FileTags {
    static let attribute = "com.apple.metadata:_kMDItemUserTags"
    private static let finderInfo = "com.apple.FinderInfo"

    /// Stored as a binary plist of "name\ncolour" strings.
    static func parse(_ data: Data) -> [FileTag] {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        var seen = Set<String>()
        return raw.compactMap { entry in
            let parts = entry.components(separatedBy: "\n")
            guard let name = parts.first, !name.isEmpty, seen.insert(name).inserted else { return nil }
            let color = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            return FileTag(name: name, color: (0...7).contains(color) ? color : 0)
        }
    }

    static func read(_ url: URL) -> [FileTag] {
        guard let data = getAttribute(attribute, url) else { return [] }
        return parse(data)
    }

    /// Written directly rather than through URLResourceValues.tagNames, which resets every
    /// tag's colour to "none".
    static func write(_ tags: [FileTag], to url: URL) throws {
        if tags.isEmpty {
            try removeAttribute(attribute, url)
        } else {
            let data = try PropertyListSerialization.data(fromPropertyList: tags.map { "\($0.name)\n\($0.color)" },
                                                          format: .binary, options: 0)
            try setAttribute(attribute, data, url)
        }
        // Finder also keeps the last colour as a legacy label in FinderInfo; left stale, a
        // removed tag would come back as a plain coloured label.
        let label = UInt8(tags.last(where: { $0.color != 0 })?.color ?? 0)
        var info = getAttribute(finderInfo, url) ?? Data()
        if info.count < 32 {
            if label == 0 { return }
            info.append(Data(count: 32 - info.count))
        }
        info[info.startIndex + 9] = (info[info.startIndex + 9] & ~0x0E) | (label << 1)
        if info.allSatisfy({ $0 == 0 }) {
            try removeAttribute(finderInfo, url)
        } else {
            try setAttribute(finderInfo, info, url)
        }
    }

    /// Tags offered in the menu: Finder's own favourites first, then others met on files.
    static func menuTags(favorites: [String], known: [String: Int]) -> [FileTag] {
        let favs = favorites.filter { !$0.isEmpty }
        var colors: [String: Int] = known
        for (name, color) in inferColors(favs, known: known) { colors[name] = color }
        let rest = known.keys.filter { !favs.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (favs + rest).map { FileTag(name: $0, color: colors[$0] ?? 0) }
    }

    /// Finder's default favourites run red, orange, yellow, green, blue, purple, gray. A renamed
    /// favourite keeps its place, so an unseen one's colour is certain when only one colour
    /// fits between its neighbours.
    static func inferColors(_ favorites: [String], known: [String: Int]) -> [String: Int] {
        let order = [6, 7, 5, 2, 4, 3, 1]
        let standard = ["Red": 6, "Orange": 7, "Yellow": 5, "Green": 2, "Blue": 4, "Purple": 3, "Gray": 1, "Grey": 1,
                        "红色": 6, "橙色": 7, "黄色": 5, "绿色": 2, "蓝色": 4, "紫色": 3, "灰色": 1]
        var result: [String: Int] = [:]
        func color(_ n: String) -> Int? { known[n] ?? result[n] ?? standard[n] }
        for (i, name) in favorites.enumerated() where known[name] == nil {
            if let c = standard[name] { result[name] = c; continue }
            let before = favorites[..<i].reversed().compactMap(color).first.flatMap { order.firstIndex(of: $0) } ?? -1
            let after = favorites[(i + 1)...].compactMap(color).first.flatMap { order.firstIndex(of: $0) } ?? order.count
            if after - before == 2 { result[name] = order[before + 1] }
        }
        return result
    }

    static func finderFavorites() -> [String] {
        (CFPreferencesCopyAppValue("FavoriteTagNames" as CFString, "com.apple.finder" as CFString) as? [Any])?
            .map { "\($0)" } ?? []
    }

    // Colours of tags met so far, so a tag keeps its colour when applied to a new file.
    static let knownKey = "FolderTopKnownTags"
    static func known(_ d: UserDefaults = .standard) -> [String: Int] { d.dictionary(forKey: knownKey) as? [String: Int] ?? [:] }
    static func learn(_ tags: [FileTag], _ d: UserDefaults = .standard) {
        var k = known(d), changed = false
        for t in tags where k[t.name] == nil || (k[t.name] == 0 && t.color != 0) { k[t.name] = t.color; changed = true }
        if changed { d.set(k, forKey: knownKey) }
    }

    private static func getAttribute(_ name: String, _ url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path = path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, 0)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            let n = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
            return n > 0 ? data.prefix(n) : nil
        }
    }
    private static func setAttribute(_ name: String, _ data: Data, _ url: URL) throws {
        let ok = url.withUnsafeFileSystemRepresentation { path in
            data.withUnsafeBytes { setxattr(path!, name, $0.baseAddress, data.count, 0, 0) == 0 }
        }
        if !ok { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func removeAttribute(_ name: String, _ url: URL) throws {
        let rc = url.withUnsafeFileSystemRepresentation { removexattr($0!, name, 0) }
        if rc != 0 && errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

/// Tag → number of files, biggest first (the filter dots in the header).
func tagCounts(_ files: [LocalFile]) -> [(tag: FileTag, count: Int)] {
    var counts: [String: (FileTag, Int)] = [:]
    for f in files { for t in f.tags { counts[t.name] = (t, (counts[t.name]?.1 ?? 0) + 1) } }
    return counts.values.map { (tag: $0.0, count: $0.1) }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.name < $1.tag.name }
}

// MARK: - Cross-folder search

/// File names under every mounted folder, kept as one byte buffer plus parent links (about
/// 35 bytes per file), so most of a million entries fit in a few tens of MB. Spotlight is not
/// used: its index can be off or read-only.
final class FileIndex {
    struct Hit { let path: String; let isDirectory: Bool }

    private var names: [UInt8] = []
    private var offsets: [UInt32] = []      // start of entry i in names
    private var parents: [Int32] = []       // entry index of the parent folder, -(root+1) for a root's children
    private var isDir: [Bool] = []
    private var depths: [UInt8] = []
    private let roots: [String]
    var count: Int { offsets.count }

    static let maxEntries = 1_500_000
    /// Listed but not descended into: dependency caches nobody searches by hand.
    static let skippedFolders: Set<String> = ["node_modules", "site-packages", "__pycache__", "venv", "DerivedData", "Pods"]
    static let packageSuffixes = [".app", ".framework", ".bundle", ".photoslibrary", ".xcodeproj", ".xcworkspace",
                                  ".rtfd", ".pages", ".numbers", ".key", ".playground", ".xcarchive"]

    /// Mounted paths with duplicates and folders inside another mounted folder removed.
    static func distinctRoots(_ paths: [String]) -> [String] {
        let std = Array(Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })).sorted()
        return std.filter { p in !std.contains { $0 != p && p.hasPrefix($0 == "/" ? "/" : $0 + "/") && !isPruned(p, under: $0) } }
    }
    private static func isPruned(_ path: String, under root: String) -> Bool {
        path.dropFirst(root.count).split(separator: "/").contains { skip(String($0)) }
    }
    private static func skip(_ name: String) -> Bool {
        name.hasPrefix(".") || skippedFolders.contains(name) || packageSuffixes.contains { name.hasSuffix($0) }
    }

    init(roots: [String]) { self.roots = FileIndex.distinctRoots(roots) }

    /// Walks every root. Call on a background thread; stops early when `cancelled` turns true.
    /// `progress` runs every `step` entries; folders are walked level by level, so the shallow
    /// files people look for are searchable first.
    func build(step: Int = 100_000, progress: () -> Void = {}, cancelled: () -> Bool = { false }) {
        var nextStep = step
        // Cloud folders that are not downloaded yet are left alone instead of being fetched.
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        var queue: [(path: String, entry: Int32, depth: UInt8)] = roots.enumerated().map { ($1, -Int32($0) - 1, 0) }
        var head = 0
        while head < queue.count && count < FileIndex.maxEntries && !cancelled() {
            let (path, entry, depth) = queue[head]
            queue[head].path = ""
            head += 1
            guard let dir = opendir(path) else { continue }
            while let e = readdir(dir) {
                let len = Int(e.pointee.d_namlen)
                let type = e.pointee.d_type
                withUnsafePointer(to: &e.pointee.d_name) { tuple in
                    tuple.withMemoryRebound(to: UInt8.self, capacity: len + 1) { p in
                        if len == 0 || p[0] == 0x2E /* . */ { return }
                        let index = Int32(offsets.count)
                        offsets.append(UInt32(names.count))
                        names.append(contentsOf: UnsafeBufferPointer(start: p, count: len))
                        names.append(0)
                        parents.append(entry)
                        depths.append(depth)
                        isDir.append(type == DT_DIR)
                        if type == DT_DIR && depth < 60 {
                            let name = String(cString: p)
                            if !FileIndex.skip(name) { queue.append((path + "/" + name, index, depth + 1)) }
                        }
                    }
                }
            }
            closedir(dir)
            if count >= nextStep { nextStep = count + step; progress() }
        }
    }

    /// Every word must appear in the name (ASCII case ignored). Names starting with the first
    /// word come first, then word starts, then shallower files.
    func search(_ query: String, limit: Int = 200, cancelled: () -> Bool = { false }) -> [Hit] {
        // Each word in composed and (when different) decomposed form: file names come in both.
        let words: [[[UInt8]]] = query.split(whereSeparator: { $0.isWhitespace }).map { part in
            let composed: [UInt8] = part.precomposedStringWithCanonicalMapping.utf8.map(FileIndex.fold)
            let decomposed: [UInt8] = part.decomposedStringWithCanonicalMapping.utf8.map(FileIndex.fold)
            return composed == decomposed ? [composed] : [composed, decomposed]
        }
        guard !words.isEmpty, count > 0 else { return [] }
        var found: [(score: Int, index: Int)] = []
        names.withUnsafeBufferPointer { buf in
            for i in 0..<count {
                if i & 0xFFFF == 0 && cancelled() { return }
                let start = Int(offsets[i])
                let end = (i + 1 < count ? Int(offsets[i + 1]) : buf.count) - 1
                var score = 0, all = true
                for (n, variants) in words.enumerated() {
                    var pos = -1
                    for v in variants { pos = FileIndex.find(v, buf, start, end); if pos >= 0 { break } }
                    if pos < 0 { all = false; break }
                    if n == 0 {
                        if pos == start { score = 200 } else if !FileIndex.isWordByte(buf[pos - 1]) { score = 100 }
                    }
                }
                if all { found.append((score - Int(depths[i]), i)) }
            }
        }
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return found.prefix(limit).map { Hit(path: path(of: $0.index), isDirectory: isDir[$0.index]) }
    }

    func path(of entry: Int) -> String {
        var parts: [String] = []
        var i = Int32(entry)
        while i >= 0 {
            let start = Int(offsets[Int(i)])
            let end = names[start...].firstIndex(of: 0) ?? names.count
            parts.append(String(decoding: names[start..<end], as: UTF8.self))
            i = parents[Int(i)]
        }
        let root = roots[Int(-i - 1)]
        return (root == "/" ? "" : root) + "/" + parts.reversed().joined(separator: "/")
    }

    private static func fold(_ b: UInt8) -> UInt8 { (b >= 65 && b <= 90) ? b + 32 : b }
    private static func isWordByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b >= 128
    }
    private static func find(_ needle: [UInt8], _ buf: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Int {
        let n = needle.count
        if n == 0 || end - start < n { return -1 }
        let first = needle[0]
        var i = start
        while i <= end - n {
            if fold(buf[i]) == first {
                var j = 1
                while j < n && fold(buf[i + j]) == needle[j] { j += 1 }
                if j == n { return i }
            }
            i += 1
        }
        return -1
    }
}

/// Owns the index: builds it in the background when first needed, refreshes it when stale,
/// drops it a few minutes after the panel closes.
final class GlobalSearch: ObservableObject {
    @Published private(set) var results: [LocalFile] = []
    @Published private(set) var isSearching = false

    private let queue = DispatchQueue(label: "foldertop.search", qos: .userInitiated)
    private var index: FileIndex?            // queue only
    private var indexRoots: [String] = []    // queue only
    private var builtAt = Date.distantPast   // queue only
    private var generation = 0               // main only
    private let lock = NSLock()
    private var liveGeneration = 0
    private var dropWork: DispatchWorkItem?

    static let maxAge: TimeInterval = 120
    static let dropAfter: TimeInterval = 300

    func search(_ query: String, roots: [String]) {
        generation += 1
        let gen = generation
        lock.lock(); liveGeneration = gen; lock.unlock()
        let stale = { [weak self] () -> Bool in
            guard let self = self else { return true }
            self.lock.lock(); defer { self.lock.unlock() }
            return self.liveGeneration != gen
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            results = []; isSearching = false
            return
        }
        isSearching = true
        // Short pause so a fast typist does not start a search per letter.
        queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self = self, !stale() else { return }
            if self.index == nil || self.indexRoots != roots {
                // The first build is kept even if the query changes meanwhile.
                self.index = nil
                self.rebuild(roots) { self.publish(query, gen, stale, in: $0) }
            }
            self.publish(query, gen, stale)
            if Date().timeIntervalSince(self.builtAt) > GlobalSearch.maxAge && !stale() {
                self.rebuild(roots)
                self.publish(query, gen, stale)
            }
            DispatchQueue.main.async { if self.generation == gen { self.isSearching = false } }
        }
    }

    /// A file operation changed the disk: look again next time.
    func invalidate() { queue.async { self.builtAt = .distantPast } }

    func panelShown() { dropWork?.cancel(); dropWork = nil }
    func panelHidden() {
        dropWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.index = nil }
        dropWork = work
        queue.asyncAfter(deadline: .now() + GlobalSearch.dropAfter, execute: work)
    }

    private func rebuild(_ roots: [String], partial: (FileIndex) -> Void = { _ in }) {
        let fresh = FileIndex(roots: roots)
        fresh.build(progress: { partial(fresh) })
        index = fresh
        indexRoots = roots
        builtAt = Date()
    }

    private func publish(_ query: String, _ gen: Int, _ stale: () -> Bool, in partial: FileIndex? = nil) {
        guard let hits = (partial ?? index)?.search(query, cancelled: stale), !stale() else { return }
        let files = hits.filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { LocalFile(url: URL(fileURLWithPath: $0.path, isDirectory: $0.isDirectory)) }
        DispatchQueue.main.async { if self.generation == gen { self.results = files } }
    }
}

// MARK: - File operations with undo

/// What has to happen to take an operation back.
enum UndoStep {
    case moveBack([(from: URL, to: URL)])   // `from` is where the item is now
    case trash([URL])                        // created items
    case tags([(url: URL, tags: [FileTag])])
    case run(() -> Void)                     // a change to the panel itself
}

final class FileOps: ObservableObject {
    static let shared = FileOps()
    struct Entry { let title: String; let step: UndoStep }
    struct Notice: Equatable { let id: Int; let text: String; let canUndo: Bool }

    @Published private(set) var stack: [Entry] = []
    @Published var notice: Notice?
    private var noticeID = 0
    private let fm = FileManager.default
    private let work = DispatchQueue(label: "foldertop.fileops", qos: .userInitiated)

    /// A free name in `dir`: "a.txt", "a_副本.txt", "a_副本2.txt", …
    static func uniqueURL(_ name: String, in dir: URL, suffix: String = "_副本") -> URL {
        var dest = dir.appendingPathComponent(name)
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var n = 1
        while (try? dest.checkResourceIsReachable()) == true {
            let tail = suffix + (n == 1 ? "" : "\(n)")
            // No trailing dot for extension-less files/folders.
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base)\(tail)" : "\(base)\(tail).\(ext)")
            n += 1
        }
        return dest
    }

    private func push(_ title: String, _ step: UndoStep, notice: String? = nil) {
        stack.append(Entry(title: title, step: step))
        if stack.count > 50 { stack.removeFirst() }
        show(notice ?? title, canUndo: true)
    }
    func show(_ text: String, canUndo: Bool = false) {
        noticeID += 1
        notice = Notice(id: noticeID, text: text, canUndo: canUndo)
    }
    /// Records a change that is not a file operation, with how to take it back.
    func didChange(_ title: String, _ text: String, undo: @escaping () -> Void) {
        push(title, .run(undo), notice: text)
    }
    private func fail(_ what: String, _ error: Error?) {
        NSSound.beep()
        show("\(what)失败" + (error.map { "：\($0.localizedDescription)" } ?? ""))
    }

    // Small, same-disk operations run inline; anything that can copy bytes runs on `work`.

    func rename(_ url: URL, to newName: String) -> URL? {
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            try fm.moveItem(at: url, to: dest)
            push("重命名", .moveBack([(dest, url)]), notice: "已重命名为“\(newName)”")
            return dest
        } catch { fail("重命名", error); return nil }
    }

    func trash(_ urls: [URL]) {
        var moved: [(from: URL, to: URL)] = [], lastError: Error?
        for u in urls {
            do {
                var out: NSURL?
                try fm.trashItem(at: u, resultingItemURL: &out)
                if let o = out as URL? { moved.append((o, u)) }
            } catch { lastError = error }
        }
        if !moved.isEmpty { push("移到废纸篓", .moveBack(moved), notice: "已把 \(moved.count) 项移到废纸篓") }
        if let e = lastError { fail("移到废纸篓", e) }
    }

    func newFolder(named name: String, in dir: URL) -> URL? {
        let dest = FileOps.uniqueURL(name, in: dir, suffix: "")
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
            push("新建文件夹", .trash([dest]), notice: "已新建“\(dest.lastPathComponent)”")
            return dest
        } catch { fail("新建文件夹", error); return nil }
    }

    func move(_ urls: [URL], to dir: URL, done: @escaping () -> Void) {
        work.async {
            var moved: [(from: URL, to: URL)] = [], lastError: Error?
            for u in urls where u.deletingLastPathComponent().standardizedFileURL.path != dir.standardizedFileURL.path {
                let dest = FileOps.uniqueURL(u.lastPathComponent, in: dir)
                do { try self.fm.moveItem(at: u, to: dest); moved.append((dest, u)) } catch { lastError = error }
            }
            DispatchQueue.main.async {
                if !moved.isEmpty { self.push("移动", .moveBack(moved), notice: "已把 \(moved.count) 项移到“\(dir.lastPathComponent)”") }
                if let e = lastError { self.fail("移动", e) }
                done()
            }
        }
    }

    func copy(_ urls: [URL], to dir: URL, done: @escaping () -> Void) {
        work.async {
            var made: [URL] = [], lastError: Error?
            for u in urls {
                let dest = FileOps.uniqueURL(u.lastPathComponent, in: dir)
                do {
                    try self.fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try self.fm.copyItem(at: u, to: dest); made.append(dest)
                } catch { lastError = error }
            }
            DispatchQueue.main.async {
                if !made.isEmpty { self.push("拷贝", .trash(made), notice: "已拷贝 \(made.count) 项到“\(dir.lastPathComponent)”") }
                if let e = lastError { self.fail("拷贝", e) }
                done()
            }
        }
    }

    /// All items must share one parent folder; the archive lands next to them.
    func zip(_ urls: [URL], done: @escaping (URL?) -> Void) {
        guard let first = urls.first else { return done(nil) }
        let dir = first.deletingLastPathComponent()
        let name = urls.count == 1 ? first.lastPathComponent + ".zip" : "归档.zip"
        show("正在压缩…")
        work.async {
            let dest = FileOps.uniqueURL(name, in: dir, suffix: " ")
            let p = Process()
            if urls.count == 1 {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, dest.path]
            } else {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                p.currentDirectoryURL = dir
                // "./" keeps a name starting with "-" from being read as an option.
                p.arguments = ["-q", "-r", "-y", dest.path] + urls.map { "./" + $0.lastPathComponent }
            }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            var ok = false
            do { try p.run(); p.waitUntilExit(); ok = p.terminationStatus == 0 } catch {}
            DispatchQueue.main.async {
                if ok { self.push("压缩", .trash([dest]), notice: "已压缩为“\(dest.lastPathComponent)”") } else { self.fail("压缩", nil) }
                done(ok ? dest : nil)
            }
        }
    }

    /// Finder's rule: if every file already has the tag, take it off; otherwise add it to all.
    func toggleTag(_ tag: FileTag, on urls: [URL]) {
        let before = urls.map { (url: $0, tags: FileTags.read($0)) }
        let remove = before.allSatisfy { $0.tags.contains { $0.name == tag.name } }
        var changed: [(url: URL, tags: [FileTag])] = [], lastError: Error?
        for b in before {
            var tags = b.tags.filter { $0.name != tag.name }
            if !remove { tags.append(tag) }
            if tags == b.tags { continue }
            do { try FileTags.write(tags, to: b.url); changed.append(b) } catch { lastError = error }
        }
        FileTags.learn([tag])
        if !changed.isEmpty { push(remove ? "去掉标签" : "加标签", .tags(changed), notice: "\(remove ? "已去掉" : "已加上")标签“\(tag.name)”") }
        if let e = lastError { fail("改标签", e) }
    }

    /// Never overwrites: an item whose old place is taken comes back under a free name.
    func undo() {
        guard let entry = stack.popLast() else { NSSound.beep(); return }
        var lastError: Error?
        switch entry.step {
        case .moveBack(let items):
            for item in items.reversed() {
                let dest = FileOps.uniqueURL(item.to.lastPathComponent, in: item.to.deletingLastPathComponent())
                do { try fm.moveItem(at: item.from, to: dest) } catch { lastError = error }
            }
        case .run(let back): back()
        case .trash(let urls):
            for u in urls { do { try fm.trashItem(at: u, resultingItemURL: nil) } catch { lastError = error } }
        case .tags(let items):
            for item in items { do { try FileTags.write(item.tags, to: item.url) } catch { lastError = error } }
        }
        if let e = lastError { fail("撤销“\(entry.title)”", e) } else { show("已撤销“\(entry.title)”") }
    }
}

// MARK: - Shelf

/// Files parked for a moment on their way to another app. Only references: nothing is copied
/// or moved, and taking a file off the shelf never touches it.
final class Shelf: ObservableObject {
    static let shared = Shelf()
    static let key = "FolderTopShelf"
    @Published private(set) var items: [URL] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = (defaults.stringArray(forKey: Shelf.key) ?? []).map { URL(fileURLWithPath: $0) }
        prune()
    }
    func add(_ urls: [URL]) {
        let have = Set(items.map { $0.standardizedFileURL.path })
        var seen = have
        items += urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL.path).inserted }
        save()
    }
    func remove(_ urls: [URL]) {
        let gone = Set(urls.map { $0.standardizedFileURL.path })
        items.removeAll { gone.contains($0.standardizedFileURL.path) }
        save()
    }
    func clear() { items = []; save() }
    /// Drops entries whose file was moved or deleted.
    func prune() {
        let alive = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if alive != items { items = alive; save() }
    }
    private func save() { defaults.set(items.map { $0.path }, forKey: Shelf.key) }
}

/// Loads every file URL of a drop, in order, then calls back once on the main thread.
func loadFileURLs(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
    var urls = [URL?](repeating: nil, count: providers.count)
    let group = DispatchGroup(), lock = NSLock()
    for (i, p) in providers.enumerated() {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            lock.lock(); urls[i] = url; lock.unlock()
            group.leave()
        }
    }
    group.notify(queue: .main) { done(urls.compactMap { $0 }.filter { $0.isFileURL }) }
}

// MARK: - Path jump

/// Turns what was pasted into the search field into an existing file or folder.
/// Accepts /abs/path, ~/path, file:// URLs, surrounding quotes and shell-escaped spaces.
enum PathJump {
    static func looksLikePath(_ text: String) -> Bool {
        let t = clean(text)
        return t.hasPrefix("/") || t.hasPrefix("~/") || t == "~" || t.hasPrefix("file://")
    }

    static func resolve(_ text: String) -> (url: URL, isDirectory: Bool)? {
        guard looksLikePath(text) else { return nil }
        var t = clean(text)
        if t.hasPrefix("file://"), let u = URL(string: t), u.isFileURL {
            t = u.path
        } else {
            t = (t as NSString).expandingTildeInPath
        }
        let candidates = [t, unescapeShell(t)]
        for path in candidates {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                return (url, isDir.boolValue)
            }
        }
        return nil
    }

    private static func clean(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("`", "`")] {
            if t.count >= 2, t.hasPrefix(open), t.hasSuffix(close) {
                t = String(t.dropFirst().dropLast())
                break
            }
        }
        while t.count > 1, t.hasSuffix("/") { t.removeLast() }
        return t
    }

    /// "/a/My\ File" → "/a/My File" (what a terminal drag produces).
    private static func unescapeShell(_ s: String) -> String {
        var out = "", escaping = false
        for c in s {
            if escaping { out.append(c); escaping = false }
            else if c == "\\" { escaping = true }
            else { out.append(c) }
        }
        return out
    }
}
