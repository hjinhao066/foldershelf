import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

// Look and feel: glass panel, motion, thumbnails, dates, footer.

// MARK: - Motion

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var snappy: Animation? { reduced ? nil : .spring(response: 0.28, dampingFraction: 0.82) }
    static var quick: Animation? { reduced ? nil : .easeOut(duration: 0.12) }
}

// MARK: - Glass panel

/// The panel's blurred backing. It hangs from the menu bar, so only its bottom corners are round.
final class GlassView: NSVisualEffectView {
    static let radius: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .behindWindow
        // FolderTop is never the active app; without this the glass would always look inactive.
        state = .active
        maskImage = Self.mask
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static let mask: NSImage = {
        let r = radius
        let image = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            NSRect(x: 0, y: r, width: rect.width, height: rect.height - r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }()
}

enum PanelContent {
    /// Glass with the panel's views on top. Layer-backed so the whole panel can slide.
    static func make() -> NSView {
        let root = NSView(frame: NSRect(origin: .zero, size: PanelSize.defaultSize))
        root.wantsLayer = true
        let host = NSHostingView(rootView: MainView())
        host.sizingOptions = []
        for v in [GlassView(frame: root.bounds), host] as [NSView] {
            v.frame = root.bounds
            v.autoresizingMask = [.width, .height]
            root.addSubview(v)
        }
        return root
    }
}

enum PanelShape {
    static var outline: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomLeadingRadius: GlassView.radius, bottomTrailingRadius: GlassView.radius,
                               style: .continuous)
    }
}

// MARK: - Icons and thumbnails

/// File icons, looked up once per file version (the list asks for them on every redraw).
final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()
    private init() { cache.countLimit = 6000 }

    func icon(_ url: URL, stamp: Date = .distantPast) -> NSImage {
        let key = "\(url.path)|\(stamp.timeIntervalSinceReferenceDate)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Quick Look thumbnails of the files' contents, kept in memory.
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()
    private var missing = Set<String>()     // main thread only
    private init() { cache.countLimit = 400 }

    static func key(_ file: LocalFile, _ side: CGFloat) -> String {
        "\(file.url.path)|\(file.dateModified.timeIntervalSinceReferenceDate)|\(file.size)|\(Int(side))"
    }

    /// Whether reading the file's contents is sensible. A cloud file that is not on this disk
    /// must not be downloaded just to draw it.
    static func wanted(_ file: LocalFile, imagesOnly: Bool) -> Bool {
        guard !file.isDirectory, file.size > 0, !isDataless(file.url) else { return false }
        guard let type = UTType(filenameExtension: file.ext) else { return false }
        // A page of text shrunk to a thumbnail is just a blank sheet; its icon says more.
        return imagesOnly ? type.conforms(to: .image) : !type.conforms(to: .text)
    }

    static func isDataless(_ url: URL) -> Bool {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { return true }
        return s.st_flags & 0x4000_0000 != 0     // SF_DATALESS
    }

    func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    @MainActor
    func load(_ file: LocalFile, side: CGFloat) async -> NSImage? {
        let key = Self.key(file, side)
        if let hit = cached(key) { return hit }
        if missing.contains(key) { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: side, height: side),
                                                   scale: 2, representationTypes: .thumbnail)
        let image = await withTaskCancellationHandler {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
        if let image = image {
            cache.setObject(image, forKey: key as NSString)
        } else if !Task.isCancelled {
            missing.insert(key)
        }
        return image
    }
}

/// A file's picture: its contents when Quick Look can draw them, else its icon.
struct FileThumb: View {
    let file: LocalFile
    let side: CGFloat
    var imagesOnly = false
    @State private var loaded: NSImage?

    private var key: String { Thumbnails.key(file, side) }

    var body: some View {
        Group {
            if let image = Thumbnails.shared.cached(key) ?? loaded {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 5 : 3, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: side > 40 ? 5 : 3, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1))
                    .shadow(color: .black.opacity(side > 40 ? 0.22 : 0), radius: 3, y: 1)
            } else {
                Image(nsImage: IconCache.shared.icon(file.url, stamp: file.dateModified))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: side, height: side)
        .task(id: key) {
            loaded = nil
            if Thumbnails.wanted(file, imagesOnly: imagesOnly) {
                loaded = await Thumbnails.shared.load(file, side: side)
            }
        }
    }
}

// MARK: - Dates and sizes

enum FileText {
    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "zh_CN")
        d.dateFormat = f
        return d
    }
    private static let time = formatter("HH:mm")
    private static let thisYear = formatter("M月d日 HH:mm")
    private static let dayOnly = formatter("M月d日")
    private static let older = formatter("yyyy年M月d日")
    private static let bytes: ByteCountFormatter = {
        let b = ByteCountFormatter()
        b.countStyle = .file
        return b
    }()

    /// Leaves the time out of an older date when the column is too narrow for both.
    static func date(_ date: Date, width: CGFloat = .infinity, now: Date = Date(), calendar: Calendar = .current) -> String {
        if date == .distantPast { return "--" }
        if calendar.isDate(date, inSameDayAs: now) { return "今天 " + time.string(from: date) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return "昨天 " + time.string(from: date)
        }
        guard calendar.isDate(date, equalTo: now, toGranularity: .year) else { return older.string(from: date) }
        return (width < 96 ? dayOnly : thisYear).string(from: date)
    }

    private static var kindWidths: [String: CGFloat] = [:]     // main thread only

    /// "PDF document", or just "PDF" when that does not fit the column.
    static func kind(_ file: LocalFile, width: CGFloat) -> String {
        let full = file.typeDescription
        guard !file.isDirectory, !file.ext.isEmpty else { return full }
        let need = kindWidths[full] ?? TagBar.textWidth(full, size: 12, weight: .regular)
        kindWidths[full] = need
        return need > width ? file.ext.uppercased() : full
    }

    static func size(_ n: Int64) -> String { n == 0 ? "--" : bytes.string(fromByteCount: n) }

    /// "2,084 项", or "已选 3 项 · 12 MB" while something is selected.
    static func summary(count: Int, selected: [LocalFile]) -> String {
        guard !selected.isEmpty else { return "\(count.formatted(.number.locale(Locale(identifier: "zh_CN")))) 项" }
        let total = selected.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
        return "已选 \(selected.count) 项" + (total > 0 ? " · " + size(total) : "")
    }
}

// MARK: - Path

enum Crumbs {
    /// The folders from the mount down to `current`, both included.
    static func make(root: URL, rootName: String, current: URL) -> [(name: String, url: URL)] {
        let base = root.standardizedFileURL.path, here = current.standardizedFileURL.path
        var out = [(name: rootName, url: root)]
        guard here.hasPrefix(base + "/") else { return out }
        var url = root
        for part in here.dropFirst(base.count + 1).split(separator: "/") {
            url = url.appendingPathComponent(String(part), isDirectory: true)
            out.append((String(part), url))
        }
        return out
    }
}

/// Path on the left (each part opens its folder), counts on the right.
struct DetailFooter: View {
    let crumbs: [(name: String, url: URL)]
    let summary: String
    let open: (URL) -> Void

    var body: some View {
        HStack(spacing: 2) {
            // At the top the header already names the folder: say where it is instead.
            if crumbs.count == 1 {
                Text((crumbs[0].url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
            }
            ForEach(Array(crumbs.enumerated()).filter { _ in crumbs.count > 1 }, id: \.offset) { i, c in
                if i > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                }
                CrumbButton(name: c.name, isCurrent: i == crumbs.count - 1) { open(c.url) }
                    .layoutPriority(i == crumbs.count - 1 ? 1 : 0)
            }
            Spacer(minLength: 12)
            Text(summary)
                .font(.system(size: 11).monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .frame(height: 30)
        .overlay(HairlineH(), alignment: .top)
    }
}

struct CrumbButton: View {
    let name: String
    let isCurrent: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(name)
                .font(.system(size: 11, weight: isCurrent ? .medium : .regular))
                .foregroundColor(isCurrent || isHovering ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isCurrent)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Sidebar icons

enum FolderSymbol {
    /// Finder's symbol for the well-known folders, a plain folder for the rest.
    static func name(_ path: String, home: String = NSHomeDirectory()) -> String {
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        switch p {
        case home: return "house.fill"
        case home + "/Downloads": return "arrow.down.circle.fill"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc.fill"
        case home + "/Pictures": return "photo.fill"
        case home + "/Movies": return "film.fill"
        case home + "/Music": return "music.note"
        case "/Applications", home + "/Applications": return "square.grid.2x2.fill"
        default:
            return p.hasPrefix(home + "/Library/CloudStorage/") ? "cloud.fill" : "folder.fill"
        }
    }
}

// MARK: - Controls

/// A 28pt icon button with the panel's hover treatment and label.
struct IconButton: View {
    let symbol: String
    let tip: String
    var size: CGFloat = 12
    var tint: Color = Theme.textSecondary
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundColor(isHovering && tint == Theme.textSecondary ? Theme.textPrimary : tint)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.10 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.quick, value: isHovering)
        .onHover { isHovering = $0 }
        .hoverTip(tip)
    }
}

/// Two-way list/grid switch with a sliding thumb.
struct ViewModeSwitch: View {
    @Binding var mode: ViewMode
    @Namespace private var ns

    private func half(_ m: ViewMode, _ symbol: String, _ tip: String) -> some View {
        Button(action: { mode = m }) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(mode == m ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 30, height: 28)
                .background {
                    if mode == m {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.thumb)
                            .matchedGeometryEffect(id: "thumb", in: ns)
                            .padding(2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == m ? .isSelected : [])
        .hoverTip(tip)
    }

    var body: some View {
        HStack(spacing: 0) {
            half(.list, "list.bullet", "列表")
            half(.grid, "square.grid.2x2", "图标")
        }
        .animation(Motion.snappy, value: mode)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
    }
}

/// Search field with its scope switch inside it.
struct SearchField: View {
    @Binding var text: String
    @Binding var everywhere: Bool
    @FocusState.Binding var focused: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Theme.textSecondary)
            TextField("", text: $text, prompt: Text(everywhere ? "搜索全部" : "搜索").foregroundColor(Theme.textSecondary))
                .accessibilityLabel("搜索")
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(Theme.textPrimary)
                .focused($focused)
            if !text.isEmpty {
                small("xmark.circle.fill", "清空", Theme.textSecondary) { text = "" }
            }
            small(everywhere ? "square.stack.3d.up.fill" : "square.stack.3d.up",
                  everywhere ? "正在搜索全部挂载目录" : "搜索全部挂载目录",
                  everywhere ? .accentColor : Theme.textSecondary) { everywhere.toggle() }
        }
        .padding(.leading, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(focused ? Color.accentColor.opacity(0.8) : Color.clear, lineWidth: 1.5))
        .animation(Motion.quick, value: focused)
    }

    private func small(_ symbol: String, _ tip: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(color)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTip(tip)
        .padding(.horizontal, symbol == "xmark.circle.fill" ? -5 : 0)
    }
}

// MARK: - Sorted list cache

/// The visible rows, worked out again only when something they depend on changed. (Comparing
/// an unchanged array is free: same storage.)
final class VisibleRows {
    struct Key: Equatable {
        let source: [LocalFile]
        let sort: FolderSort
        let foldersOnTop: Bool
        let query: String
        let tag: String?
    }
    private var key: Key?
    private var rows: [LocalFile] = []

    func get(_ k: Key, _ make: () -> [LocalFile]) -> [LocalFile] {
        if k != key { rows = make(); key = k }
        return rows
    }
}

// MARK: - Dropping files on folders

enum FileDrop {
    /// A drag that started in FolderTop.
    static var isOurDrag = false
    /// Files dragged inside FolderTop move, files from elsewhere are copied; ⌥ always copies.
    static var moves: Bool { isOurDrag && !NSEvent.modifierFlags.contains(.option) }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// Leaves out what is already in `dir`, `dir` itself, and folders that contain it.
    static func accepted(_ urls: [URL], into dir: URL) -> [URL] {
        let target = dir.standardizedFileURL.path
        return urls.filter { u in
            let p = u.standardizedFileURL.path
            return u.deletingLastPathComponent().standardizedFileURL.path != target && p != target && !target.hasPrefix(p + "/")
        }
    }

    static func perform(_ urls: [URL], into dir: URL, move: Bool) {
        let files = accepted(urls, into: dir)
        guard !files.isEmpty else { return }
        if move { FileOps.shared.move(files, to: dir) {} } else { FileOps.shared.copy(files, to: dir) {} }
    }
}

// MARK: - Scroll views

/// Thin scrollers that fade out, also when a mouse is plugged in, and no native row highlight
/// under the sidebar's own.
struct QuietScroll: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
            NotificationCenter.default.removeObserver(self)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(styleChanged),
                                                       name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            }
        }
        @objc private func styleChanged() { DispatchQueue.main.async { [weak self] in self?.apply() } }
        func apply() {
            guard let scroll = enclosingScrollView else { return }
            scroll.scrollerStyle = .overlay
            (scroll.documentView as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }
}
