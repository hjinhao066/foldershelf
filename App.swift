import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Quartz   // QLPreviewPanel (Quick Look)

// MARK: - Models

struct FolderItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var displayName: String
    
    var url: URL {
        URL(fileURLWithPath: path)
    }
}

struct Workspace: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var folders: [FolderItem]
}

enum ViewMode: String, Codable {
    case list
    case grid
}

enum SortField: String, Codable {
    case name
    case dateModified
    case dateCreated
    case size
    case type
}

/// How one mounted folder is sorted.
struct FolderSort: Codable, Equatable {
    var field: SortField
    var ascending: Bool
}

/// List column widths of one mounted folder.
struct ColumnWidths: Codable, Equatable {
    var name: CGFloat = 200   // auto-expands to fill when the window is wide
    var type: CGFloat = 100
    var dateModified: CGFloat = 120
    var dateCreated: CGFloat = 120
    var size: CGFloat = 70
}

// The optional columns shown to the right of the (always-first) name column.
// Order is user-customizable by dragging the headers; visibility via the menu.
enum FileColumn: String, Codable, CaseIterable, Identifiable {
    case type
    case dateModified
    case dateCreated
    case size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .type: return "种类"
        case .dateModified: return "修改日期"
        case .dateCreated: return "创建日期"
        case .size: return "大小"
        }
    }

    var sortField: SortField {
        switch self {
        case .type: return .type
        case .dateModified: return .dateModified
        case .dateCreated: return .dateCreated
        case .size: return .size
        }
    }

    var minWidth: CGFloat {
        switch self {
        case .type: return 50
        case .dateModified: return 60
        case .dateCreated: return 60
        case .size: return 40
        }
    }
}

// Parse the persisted "type,dateModified,…" string into a complete, de-duplicated
// column list (any columns missing from storage are appended in their default order).
func decodeColumnOrder(_ raw: String) -> [FileColumn] {
    var result: [FileColumn] = []
    for token in raw.split(separator: ",") {
        if let c = FileColumn(rawValue: token.trimmingCharacters(in: .whitespaces)), !result.contains(c) {
            result.append(c)
        }
    }
    for c in FileColumn.allCases where !result.contains(c) { result.append(c) }
    return result
}

struct LocalFile: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let dateModified: Date
    let dateCreated: Date
    let size: Int64
    let typeDescription: String
    let tags: [FileTag]
    let ext: String
    let isDirectory: Bool

    init(url: URL) {
        self.url = url
        self.ext = url.pathExtension

        let resources = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .localizedNameKey, .isDirectoryKey])
        // Use the Finder display name (handles localized / custom folder names);
        // fall back to the raw path component if unavailable.
        self.name = resources?.localizedName ?? url.lastPathComponent
        self.dateModified = resources?.contentModificationDate ?? Date.distantPast
        self.dateCreated = resources?.creationDate ?? Date.distantPast
        self.size = Int64(resources?.fileSize ?? 0)
        self.typeDescription = resources?.localizedTypeDescription ?? "文件"
        self.isDirectory = resources?.isDirectory ?? false
        self.tags = FileTags.read(url)
    }
}

// MARK: - Window Drag Handler (AppKit helper to enable custom drag area)

struct WindowDragHandler: NSViewRepresentable {
    class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            // Initiate standard macOS window dragging
            self.window?.performDrag(with: event)
        }
    }
    
    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        return view
    }
    
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - Helpers

/// Uniform hover treatment for the small toolbar icon buttons (pin, close,
/// back, reveal-in-Finder, add-workspace): a soft rounded highlight that
/// fades in/out instead of each button hand-rolling its own background.
struct IconHover: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.10) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

extension View {
    func iconHover() -> some View { modifier(IconHover()) }
    /// Label on hover. `.help` never appears here because FolderTop is never the active app.
    func hoverTip(_ text: String, delay: TimeInterval = 0.5) -> some View { modifier(HoverTip(text: text, delay: delay)) }
}

struct HoverTip: ViewModifier {
    let text: String
    let delay: TimeInterval
    @State private var timer: Timer?
    func body(content: Content) -> some View {
        content
            .accessibilityLabel(text)
            .onHover { inside in
                timer?.invalidate()
                timer = nil
                if inside && delay <= 0 {
                    HoverTooltip.shared.show(text, near: NSEvent.mouseLocation)
                } else if inside {
                    timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
                        HoverTooltip.shared.show(text, near: NSEvent.mouseLocation)
                    }
                } else {
                    HoverTooltip.shared.hide()
                }
            }
            .onDisappear { timer?.invalidate(); HoverTooltip.shared.hide() }
    }
}

/// True while the 添加本地文件夹 open panel is up: the panel must not auto-hide when the
/// mouse moves onto the dialog.
var isAddFolderDialogOpen = false
/// Same while one of our menus is open (submenus reach past the panel's edge) or a name is
/// being typed.
var isMenuOpen = false
var isPromptOpen = false
var isPanelPinned = false
var panelMayAutoHide: Bool { !isPanelPinned && !isAddFolderDialogOpen && !isMenuOpen && !isPromptOpen }

var folderTopWindow: NSWindow? {
    NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" })
}
func hidePanelIfMouseLeft(after delay: TimeInterval = 0.2) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        if panelMayAutoHide && !isMouseInsideWindow() { folderTopWindow?.orderOut(nil) }
    }
}

func isMouseInsideWindow() -> Bool {
    guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }),
          window.isVisible else { return false }
    return NSMouseInRect(NSEvent.mouseLocation, window.frame, false)
}

extension Notification.Name {
    /// Posted each time the panel is popped up; the storage bar refreshes on it (no polling).
    static let folderTopPanelDidShow = Notification.Name("FolderTopPanelDidShow")
    static let folderTopPanelDidHide = Notification.Name("FolderTopPanelDidHide")
}

// MARK: - Startup-disk storage

struct StorageInfo: Equatable {
    let name: String
    let available: Int64
    let total: Int64

    /// Used share of the disk, clamped to 0...1 (0 when the total is unknown).
    var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(total - available) / Double(total), 0), 1)
    }

    var summary: String {
        "\(name) 剩 \(Self.bytes(available)) / 共 \(Self.bytes(total))"
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// Reads the volume that holds `url` ("/" = the startup disk). "Important usage"
    /// counts purgeable space as free, which is what Finder shows.
    static func load(at url: URL = URL(fileURLWithPath: "/")) -> StorageInfo? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity,
              let avail = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return StorageInfo(name: v.volumeName ?? "启动盘", available: avail, total: Int64(total))
    }
}

struct StorageBarView: View {
    @State private var storage: StorageInfo? = StorageInfo.load()

    var body: some View {
        if let info = storage {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    Text("剩 \(StorageInfo.bytes(info.available))")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 6)
                    Text("共 \(StorageInfo.bytes(info.total))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(Theme.textSecondary)
                }
                .lineLimit(1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.14))
                        Capsule()
                            .fill(info.usedFraction >= 0.9 ? Color.orange : Color.accentColor)
                            .frame(width: geo.size.width * CGFloat(info.usedFraction))
                    }
                }
                .frame(height: 4)
            }
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
            .hoverTip(info.summary)
            // Refresh only when the panel pops up, never on a timer.
            .onReceive(NotificationCenter.default.publisher(for: .folderTopPanelDidShow)) { _ in
                storage = StorageInfo.load()
            }
        }
    }
}

// MARK: - Quick Look (space bar)

enum GridMetrics {
    static let item: CGFloat = 104
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 14
    static let thumb: CGFloat = 72
}

enum PreviewNav {
    /// Index `delta` rows away from `index`, clamped to 0..<count. With no current row,
    /// moving forward lands on the first row and moving back on the last.
    static func move(from index: Int?, count: Int, delta: Int) -> Int {
        guard count > 0 else { return 0 }
        guard let i = index else { return delta >= 0 ? 0 : count - 1 }
        return min(max(i + delta, 0), count - 1)
    }

    /// Next/previous index in a list of `count` rows, clamped at both ends.
    static func step(from index: Int?, count: Int, forward: Bool) -> Int {
        move(from: index, count: count, delta: forward ? 1 : -1)
    }

    /// Arrows belong to the sidebar's folder list whenever it has focus, unless a preview
    /// is open (then they step the preview through the files, as before).
    static func arrowsMoveFiles(previewVisible: Bool, focusInSidebarList: Bool) -> Bool {
        previewVisible || !focusInSidebarList
    }

    /// True when `responder` is, or sits inside, an NSTableView (the sidebar List).
    static func isInsideTable(_ responder: NSResponder?) -> Bool {
        var v = responder as? NSView
        while let cur = v {
            if cur is NSTableView { return true }
            v = cur.superview
        }
        return false
    }

    /// Columns of the adaptive icon grid (see GridMetrics).
    static func gridColumns(width: CGFloat) -> Int {
        max(1, Int((width - GridMetrics.padding * 2 + GridMetrics.spacing) / (GridMetrics.item + GridMetrics.spacing)))
    }
}

final class PreviewController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = PreviewController()
    private var urls: [URL] = []
    private weak var hostWindow: NSWindow?
    private var resignObserver: NSObjectProtocol?
    /// Key handler (set by PreviewKeyCatcher). Used when the preview panel itself has key
    /// focus: its remote view swallows keys before an NSEvent monitor sees them, so they
    /// arrive through the panel delegate instead.
    var keyHandler: ((NSEvent) -> Bool)?

    private var panel: QLPreviewPanel? {
        QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
    }
    /// Alpha 0 counts as closed: see close() for why the panel is sometimes only hidden that way.
    var isVisible: Bool { (panel?.isVisible ?? false) && (panel?.alphaValue ?? 0) > 0 }
    func owns(_ window: NSWindow?) -> Bool { window != nil && window === panel }

    func show(_ urls: [URL], host: NSWindow?) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        hostWindow = host
        panel.dataSource = self
        panel.delegate = self
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false      // FolderTop is never the active app
        // One level above the folder panel (.floating), so the preview sits on top of it
        // instead of underneath.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.reloadData()
        // Not makeKey: the folder panel keeps key focus, so space / Esc / arrows keep
        // reaching it and no other app is deactivated.
        panel.orderFrontRegardless()
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
            ) { [weak self] _ in self?.closeIfFocusLost() }
        }
    }

    func update(_ urls: [URL]) {
        guard isVisible, !urls.isEmpty else { return }
        self.urls = urls
        panel?.reloadData()
        panel?.currentPreviewItemIndex = 0
    }

    func close() {
        guard isVisible, let p = panel else { urls = []; return }
        // The shared Quick Look panel ignores close()/orderOut() while FolderTop is not the
        // active app (it only goes away when the folder panel hides), so hide it ourselves:
        // transparent + click-through first (instant, no animation, so no flash), then the
        // normal orderOut. show() restores everything.
        p.animationBehavior = .none
        p.alphaValue = 0
        p.ignoresMouseEvents = true
        urls = []
        p.orderOut(nil)
    }

    /// Closes the preview unless the folder panel or the preview itself holds key focus.
    func closeIfFocusLost() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isVisible else { return }
            if self.hostWindow?.isKeyWindow == true || self.panel?.isKeyWindow == true { return }
            self.close()
        }
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        return keyHandler?(event) ?? false
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as NSURL
    }
}

/// Invisible view that installs a key-down monitor for the window it lives in (and
/// the Quick Look panel), so space / Esc / arrows work without a focused text control.
struct PreviewKeyCatcher: NSViewRepresentable {
    let onKey: (NSEvent) -> Bool
    func makeNSView(context: Context) -> PreviewKeyCatcherNSView {
        let v = PreviewKeyCatcherNSView()
        v.onKey = onKey
        PreviewController.shared.keyHandler = onKey
        return v
    }
    func updateNSView(_ nsView: PreviewKeyCatcherNSView, context: Context) {
        nsView.onKey = onKey
        PreviewController.shared.keyHandler = onKey
    }
}

final class PreviewKeyCatcherNSView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let w = self.window,
                  event.window === w || PreviewController.shared.owns(event.window) else { return event }
            return self.onKey?(event) == true ? nil : event
        }
    }
    private func removeMonitor() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
    deinit { removeMonitor() }
}

/// The folder panel hides through several paths (close button, hover-out, status item);
/// closing the preview in orderOut covers them all.
final class FolderPanel: NSPanel {
    // A borderless panel refuses key status by default. Allow it so a row click can make it
    // key (becomesKeyOnlyIfNeeded keeps plain hovering/showing from ever taking focus).
    override var canBecomeKey: Bool { true }

    private(set) var isHiding = false
    var isShown: Bool { isVisible && !isHiding }

    /// Drops in from the menu bar. Showing it again mid-hide just brings it back.
    func present() {
        let wasShown = isShown, wasVisible = isVisible
        isHiding = false
        ignoresMouseEvents = false
        guard !wasShown, !Motion.reduced else {
            alphaValue = 1
            orderFrontRegardless()
            return
        }
        if !wasVisible { alphaValue = 0 }
        orderFrontRegardless()
        let drop = CASpringAnimation(keyPath: "transform.translation.y")
        drop.fromValue = 22
        drop.toValue = 0
        drop.mass = 1
        drop.stiffness = 420
        drop.damping = 30
        drop.duration = drop.settlingDuration
        contentView?.layer?.add(drop, forKey: "foldertop.slide")
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.14
            animator().alphaValue = 1
        }, completionHandler: { [weak self] in self?.invalidateShadow() })
    }

    override func orderOut(_ sender: Any?) {
        guard !isHiding else { return }
        if isVisible && !Motion.reduced {
            isHiding = true
            ignoresMouseEvents = true
            let lift = CABasicAnimation(keyPath: "transform.translation.y")
            lift.toValue = 14
            lift.duration = 0.13
            lift.timingFunction = CAMediaTimingFunction(name: .easeIn)
            lift.fillMode = .forwards
            lift.isRemovedOnCompletion = false
            contentView?.layer?.add(lift, forKey: "foldertop.slide")
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.13
                animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // Shown again meanwhile: leave it up.
                guard let self = self, self.isHiding else { return }
                self.finishHiding(sender)
            })
        } else {
            finishHiding(sender)
        }
        NotificationCenter.default.post(name: .folderTopPanelDidHide, object: nil)
        HoverTooltip.shared.hide()
        // The extra async pass covers a close the Quick Look panel ignores mid-hide.
        PreviewController.shared.close()
        DispatchQueue.main.async { PreviewController.shared.close() }
    }

    private func finishHiding(_ sender: Any?) {
        super.orderOut(sender)
        isHiding = false
        ignoresMouseEvents = false
        alphaValue = 1
        contentView?.layer?.removeAnimation(forKey: "foldertop.slide")
    }
}

// MARK: - Theme

/// One adaptive palette for the whole panel: three clearly separated surfaces
/// (chrome / sidebar / content), high-contrast text and hairline separators that
/// hold up in both light and dark mode.
enum Theme {
    private static func ns(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { ap in
            let v = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                           green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
    }
    static let chromeNS = ns(0xEEF0F5, 0x13151A)    // top bar, bottom bar, window
    static let contentNS = ns(0xFFFFFF, 0x1F232B)
    static let chrome = Color(nsColor: chromeNS)
    /// Laid over the glass: lets the desktop's colour through, keeps text readable on any wallpaper.
    static let glassTint = Color(nsColor: ns(0xF0F2F7, 0x14161C)).opacity(0.64)
    /// Recessed controls (search, segmented) and the raised thumb inside them.
    static let well = Color.primary.opacity(0.07)
    static let thumb = Color(nsColor: ns(0xFFFFFF, 0x4A515E))
    static let content = Color(nsColor: contentNS)
    static let textPrimary = Color(nsColor: ns(0x14161A, 0xF3F5F9))
    static let textSecondary = Color(nsColor: ns(0x4B5260, 0xB4BBC8))
    static let textTertiary = Color(nsColor: ns(0x667085, 0x949CAB))
    static let hairline = Color(nsColor: NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.10)
    })
    static let folderBlue = Color(nsColor: ns(0x2F6FEB, 0x5AA2FF))
}

extension View {
    /// Drops the List's own material so the Theme surface behind it shows through.
    @ViewBuilder func hideListBackground() -> some View {
        if #available(macOS 13.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self.background(Color.clear)
        }
    }
}

struct HairlineH: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}
struct HairlineV: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(width: 1) }
}

// MARK: - Data Store

class AppStore: ObservableObject {
    @Published var workspaces: [Workspace] = []
    // Both selections are written to disk the moment they change, so a relaunch reopens
    // exactly where the user left off (before, only add/remove saved, so the app kept
    // reopening whatever workspace was current the last time a folder was added).
    @Published var selectedWorkspaceID: UUID? { didSet { persistSelection() } }
    @Published var selectedFolderID: UUID? { didSet { persistSelection() } }
    /// Last folder the user opened in each workspace (workspace UUID → folder UUID).
    private var lastFolderByWorkspace: [String: String] = [:]
    /// Each mounted folder's own sort, keyed by folder path: the same folder mounted in two
    /// workspaces shares one setting, and removing/re-adding a folder keeps it.
    @Published private(set) var folderSorts: [String: FolderSort] = [:]
    /// Each mounted folder's own column widths, same keys. Not @Published: the view keeps the
    /// live copy while dragging, this only remembers it.
    private var folderWidths: [String: ColumnWidths] = [:]
    private var isLoading = false
    private let defaults: UserDefaults

    static let selectedWorkspaceKey = "FolderShelfSelectedWorkspaceID"
    static let lastFolderKey = "FolderShelfLastFolderByWorkspace"
    static let folderSortsKey = "FolderShelfSortByFolder"
    static let folderWidthsKey = "FolderShelfColumnWidthsByFolder"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
        if workspaces.isEmpty {
            // Default workspaces: 学习, 工作, 生活
            let studyWS = Workspace(name: "学习", folders: [])
            let workWS = Workspace(name: "工作", folders: [])
            let lifeWS = Workspace(name: "生活", folders: [])
            workspaces = [studyWS, workWS, lifeWS]
            selectedWorkspaceID = studyWS.id
        }
    }
    
    var selectedWorkspace: Workspace? {
        workspaces.first(where: { $0.id == selectedWorkspaceID })
    }
    
    var selectedFolder: FolderItem? {
        selectedWorkspace?.folders.first(where: { $0.id == selectedFolderID })
    }
    
    /// Sort for folders the user never sorted: the old app-wide setting, read but no longer
    /// written, so sorting one folder can't change any other.
    var defaultSort: FolderSort {
        FolderSort(field: SortField(rawValue: defaults.string(forKey: "FolderShelfSortField") ?? "") ?? .dateModified,
                   ascending: defaults.bool(forKey: "FolderShelfSortAscending"))
    }

    private func folderKey(_ folder: FolderItem) -> String { folder.url.standardizedFileURL.path }

    /// The selected mounted folder's sort (its subfolders follow it).
    var currentSort: FolderSort {
        get { selectedFolder.flatMap { folderSorts[folderKey($0)] } ?? defaultSort }
        set {
            guard let folder = selectedFolder else { return }
            folderSorts[folderKey(folder)] = newValue
            if let data = try? JSONEncoder().encode(folderSorts) {
                defaults.set(data, forKey: Self.folderSortsKey)
            }
        }
    }

    /// Every mounted folder once, the current workspace's first.
    var allMounts: [FolderItem] {
        let ordered = (selectedWorkspace?.folders ?? []) + workspaces.filter { $0.id != selectedWorkspaceID }.flatMap { $0.folders }
        var seen = Set<String>()
        return ordered.filter { seen.insert(folderKey($0)).inserted }
    }

    /// The mounted folder to open `url` in: the selected one if it holds it, else the closest
    /// one in this workspace, else in any workspace.
    func mount(containing url: URL) -> (workspace: Workspace, folder: FolderItem)? {
        let path = url.standardizedFileURL.path
        func holds(_ f: FolderItem) -> Bool { path == folderKey(f) || path.hasPrefix(folderKey(f) + "/") }
        if let ws = selectedWorkspace, let f = selectedFolder, holds(f) { return (ws, f) }
        let ordered = workspaces.filter { $0.id == selectedWorkspaceID } + workspaces.filter { $0.id != selectedWorkspaceID }
        for ws in ordered {
            if let f = ws.folders.filter(holds).max(by: { $0.path.count < $1.path.count }) { return (ws, f) }
        }
        return nil
    }

    /// "Downloads › Coffee Chat": where a search result lives.
    func location(of url: URL) -> String {
        let dir = url.deletingLastPathComponent().standardizedFileURL.path
        let best = allMounts.filter { dir == folderKey($0) || dir.hasPrefix(folderKey($0) + "/") }
            .max(by: { $0.path.count < $1.path.count })
        guard let m = best else { return dir }
        let rest = dir.dropFirst(folderKey(m).count).split(separator: "/").map(String.init)
        return ([m.displayName] + rest).joined(separator: " › ")
    }

    func select(workspace: UUID, folder: UUID) {
        if selectedWorkspaceID != workspace { selectedWorkspaceID = workspace }
        selectedFolderID = folder
    }

    /// The selected mounted folder's column widths (defaults until the user drags a divider).
    var currentWidths: ColumnWidths {
        get { selectedFolder.flatMap { folderWidths[folderKey($0)] } ?? ColumnWidths() }
        set {
            guard let folder = selectedFolder else { return }
            folderWidths[folderKey(folder)] = newValue
            if let data = try? JSONEncoder().encode(folderWidths) {
                defaults.set(data, forKey: Self.folderWidthsKey)
            }
        }
    }

    func addWorkspace(name: String) {
        let ws = Workspace(name: name, folders: [])
        workspaces.append(ws)
        selectedWorkspaceID = ws.id
        save()
    }
    
    func renameWorkspace(_ ws: Workspace, to name: String) {
        guard let i = workspaces.firstIndex(where: { $0.id == ws.id }) else { return }
        workspaces[i].name = name
        save()
    }

    /// Puts the mounts back as they were (undo of a removal).
    private func restore(_ old: [Workspace], _ ws: UUID?, _ folder: UUID?) {
        workspaces = old
        selectedWorkspaceID = ws
        selectedFolderID = folder
        save()
    }

    func removeWorkspace(_ ws: Workspace) {
        let old = (workspaces, selectedWorkspaceID, selectedFolderID)
        defer { FileOps.shared.didChange("删除工作区", "已删除工作区“\(ws.name)”") { self.restore(old.0, old.1, old.2) } }
        workspaces.removeAll(where: { $0.id == ws.id })
        if selectedWorkspaceID == ws.id {
            selectedWorkspaceID = workspaces.first?.id
            // Don't leave the folder selection dangling inside the deleted workspace.
            selectedFolderID = selectedWorkspace?.folders.first?.id
        }
        save()
    }
    
    func addFolder(path: String, displayName: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == selectedWorkspaceID }) else { return }
        if workspaces[index].folders.contains(where: { $0.path == path }) {
            return
        }
        let item = FolderItem(path: path, displayName: displayName)
        workspaces[index].folders.append(item)
        selectedFolderID = item.id
        save()
    }
    
    /// Mounts the folders of a drop.
    func mountFolders(_ providers: [NSItemProvider]) -> Bool {
        loadFileURLs(providers) { urls in
            for u in urls where FileDrop.isFolder(u) { self.addFolder(path: u.standardizedFileURL.path, displayName: u.lastPathComponent) }
        }
        return true
    }

    func removeFolder(_ folder: FolderItem) {
        let old = (workspaces, selectedWorkspaceID, selectedFolderID)
        guard let index = workspaces.firstIndex(where: { $0.id == selectedWorkspaceID }) else { return }
        workspaces[index].folders.removeAll(where: { $0.id == folder.id })
        if selectedFolderID == folder.id {
            selectedFolderID = workspaces[index].folders.first?.id
        }
        save()
        FileOps.shared.didChange("移除挂载", "已移除“\(folder.displayName)”（文件没有动）") { self.restore(old.0, old.1, old.2) }
    }
    
    func reorderFolders(from source: IndexSet, to destination: Int) {
        guard let index = workspaces.firstIndex(where: { $0.id == selectedWorkspaceID }) else { return }
        workspaces[index].folders.move(fromOffsets: source, toOffset: destination)
        save()
    }
    
    func save() {
        if let data = try? JSONEncoder().encode(workspaces) {
            defaults.set(data, forKey: "FolderShelfWorkspaces")
        }
        persistSelection()
    }

    /// Switch workspace and reopen the folder last used there (else its first folder).
    func selectWorkspace(_ id: UUID) {
        selectedWorkspaceID = id
        selectedFolderID = rememberedFolderID(for: id)
    }

    func rememberedFolderID(for wsID: UUID) -> UUID? {
        guard let ws = workspaces.first(where: { $0.id == wsID }) else { return nil }
        if let raw = lastFolderByWorkspace[wsID.uuidString], let fid = UUID(uuidString: raw),
           ws.folders.contains(where: { $0.id == fid }) {
            return fid
        }
        return ws.folders.first?.id
    }

    private func persistSelection() {
        guard !isLoading, let wsID = selectedWorkspaceID else { return }
        defaults.set(wsID.uuidString, forKey: Self.selectedWorkspaceKey)
        // Only remember a folder that really belongs to the current workspace (during a
        // workspace switch the old folder ID is briefly still set).
        if let fid = selectedFolderID, selectedWorkspace?.folders.contains(where: { $0.id == fid }) == true {
            lastFolderByWorkspace[wsID.uuidString] = fid.uuidString
            defaults.set(lastFolderByWorkspace, forKey: Self.lastFolderKey)
        }
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        if let data = defaults.data(forKey: "FolderShelfWorkspaces"),
           let decoded = try? JSONDecoder().decode([Workspace].self, from: data) {
            workspaces = decoded
        }
        if let data = defaults.data(forKey: Self.folderSortsKey),
           let decoded = try? JSONDecoder().decode([String: FolderSort].self, from: data) {
            folderSorts = decoded
        }
        if let data = defaults.data(forKey: Self.folderWidthsKey),
           let decoded = try? JSONDecoder().decode([String: ColumnWidths].self, from: data) {
            folderWidths = decoded
        }
        lastFolderByWorkspace = defaults.dictionary(forKey: Self.lastFolderKey) as? [String: String] ?? [:]
        if let wsIDString = defaults.string(forKey: Self.selectedWorkspaceKey),
           let wsID = UUID(uuidString: wsIDString),
           workspaces.contains(where: { $0.id == wsID }) {
            selectedWorkspaceID = wsID
        } else {
            // Nothing remembered yet: start in 学习 (Study), whose first folder is Downloads.
            selectedWorkspaceID = (workspaces.first(where: { $0.name.hasPrefix("学习") }) ?? workspaces.first)?.id
        }
        // Open a folder straight away so launching never lands on the empty placeholder.
        if let wsID = selectedWorkspaceID {
            selectedFolderID = rememberedFolderID(for: wsID)
        }
    }
}

// MARK: - Main View

struct MainView: View {
    @StateObject var store = AppStore()
    @State private var isPinned = false
    @State private var prompt: NamePrompt?
    @Namespace private var tabs

    private func promptNewWorkspace() {
        prompt = NamePrompt(title: "新建工作区", text: "") { store.addWorkspace(name: $0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(store.workspaces) { ws in
                            WorkspaceTabView(name: ws.name,
                                             isSelected: store.selectedWorkspaceID == ws.id,
                                             namespace: tabs) {
                                store.selectWorkspace(ws.id)
                            }
                            .contextMenu {
                                Button("重命名…") {
                                    prompt = NamePrompt(title: "重命名工作区", text: ws.name) { store.renameWorkspace(ws, to: $0) }
                                }
                                if store.workspaces.count > 1 {
                                    Button("删除工作区", role: .destructive) { store.removeWorkspace(ws) }
                                }
                            }
                        }
                        IconButton(symbol: "plus", tip: "新建工作区", action: promptNewWorkspace)
                    }
                    .animation(Motion.snappy, value: store.selectedWorkspaceID)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)
                // Pin only governs auto-hide; the panel always floats.
                IconButton(symbol: isPinned ? "pin.fill" : "pin", tip: isPinned ? "取消固定" : "固定面板",
                           tint: isPinned ? .accentColor : Theme.textSecondary) {
                    isPinned.toggle()
                    isPanelPinned = isPinned
                    folderTopWindow?.level = .floating
                }
                IconButton(symbol: "xmark", tip: "收起", size: 11) { folderTopWindow?.orderOut(nil) }
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(WindowDragHandler())

            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 188)

                DetailView(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.content)
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 1))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
            }
        }
        .overlay {
            if let p = prompt { NamePromptView(prompt: p) { prompt = nil }.id(p.id) }
        }
        // Rounded fills, never .clipShape: a clip around the panel hides drop targets that are
        // not inside a scroll view from real drags (the shelf stopped accepting files).
        .background(PanelShape.outline.fill(Theme.glassTint))
        .overlay(PanelShape.outline.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
        .onHover { isHovering in
            // Hide automatically when the mouse exits the window, unless pinned
            if !isHovering && panelMayAutoHide { hidePanelIfMouseLeft() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            isMenuOpen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isMenuOpen = false
            hidePanelIfMouseLeft()
        }
        .onReceive(NotificationCenter.default.publisher(for: .folderTopPanelDidHide)) { _ in prompt = nil }
    }
}

// MARK: - Workspace Tab

struct WorkspaceTabView: View {
    let name: String
    let isSelected: Bool
    let namespace: Namespace.ID
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Text(name)
            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            .foregroundColor(isSelected || isHovering ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                if isSelected {
                    Capsule(style: .continuous).fill(Color.primary.opacity(0.13))
                        .matchedGeometryEffect(id: "tab", in: namespace)
                }
            }
            .contentShape(Capsule(style: .continuous))
            .animation(Motion.quick, value: isHovering)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: onSelect)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Sidebar View

struct SidebarFolderRow: View {
    let folder: FolderItem
    let isSelected: Bool
    let onRemove: () -> Void
    @State private var isHovering = false
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: FolderSymbol.name(folder.path))
                .foregroundColor(isSelected ? .white : Theme.folderBlue)
                .font(.system(size: 13))
                .frame(width: 18)
            Text(folder.displayName)
                .foregroundColor(isSelected ? .white : Theme.textPrimary)
                .fontWeight(isSelected ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 13))
            Spacer(minLength: 0)

            // Reveal the remove button only on hover — calmer rows, and no
            // accidental clicks while scanning the list.
            if isHovering {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundColor(isSelected ? .white.opacity(0.85) : Theme.textSecondary)
                        .font(.system(size: 11))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverTip("移除该挂载目录")
                .padding(.trailing, -8)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        // Own selection fill: the native sidebar highlight turns grey whenever the
        // panel is not key, which is nearly always for this non-activating panel.
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor
                      : isTargeted ? Color.accentColor.opacity(0.25)
                      : Color.primary.opacity(isHovering ? 0.08 : 0))
        )
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(isTargeted ? (isSelected ? Color.white : Color.accentColor) : Color.clear, lineWidth: 2))
        .padding(.horizontal, -12)
        .animation(Motion.quick, value: isHovering)
        .animation(Motion.quick, value: isTargeted)
        .onHover { isHovering = $0 }
        // Dropping files on a folder puts them in it.
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
            let move = FileDrop.moves
            loadFileURLs(providers) { FileDrop.perform($0, into: folder.url, move: move) }
            return true
        }
        .contextMenu {
            Button("在访达中打开") { NSWorkspace.shared.open(folder.url) }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.path, forType: .string)
            }
            Divider()
            Button("移除该挂载目录", action: onRemove)
        }
    }
}

struct SidebarView: View {
    @ObservedObject var store: AppStore
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("文件夹")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
                IconButton(symbol: "plus", tip: "添加文件夹", action: addFolderDialog)
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.bottom, -8)

            // Bind selection to the store so a single click selects a folder.
            // The List's own selection handling does NOT swallow the row-reorder
            // drag the way a manual .onTapGesture on the row content did, which is
            // what previously blocked .onMove from ever starting a drag.
            List(selection: $store.selectedFolderID) {
                if let folders = store.selectedWorkspace?.folders, !folders.isEmpty {
                    ForEach(folders) { folder in
                        SidebarFolderRow(folder: folder, isSelected: store.selectedFolderID == folder.id) { store.removeFolder(folder) }
                        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
                        // Native sidebar selection now draws the highlight; keep the
                        // row background clear so we don't double-paint the selection.
                        .listRowBackground(Color.clear)
                        .background(QuietScroll().frame(width: 0, height: 0))
                        .tag(folder.id)
                    }
                    .onMove(perform: store.reorderFolders)
                }
            }
            .listStyle(.sidebar)
            .hideListBackground()
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(isTargeted ? 0.14 : 0))
                    .padding(.horizontal, 6)
            )
            // A folder dropped beside the rows is mounted. (Only on the list: around the whole
            // sidebar it would take the shelf's drops.)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { store.mountFolders($0) }

            ShelfView()
                .padding(.horizontal, 10)
            StorageBarView()
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 14)
        }
    }

    func addFolderDialog() {
        // Why the first click used to "do nothing": FolderTop is an accessory app that is
        // never active, so the open panel came up behind the frontmost app (and below our
        // .floating panel); moving the mouse toward it then auto-hid FolderTop. The second
        // click only worked because clicking during the hidden modal session activated the
        // app and surfaced the dialog. Fix: activate for the dialog, put it above the
        // floating panel, keep the panel up meanwhile, then hand focus back.
        let previousApp = NSWorkspace.shared.frontmostApplication
        isAddFolderDialogOpen = true
        defer { isAddFolderDialogOpen = false }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择要挂载到该工作区的本地文件夹"
        panel.level = .modalPanel
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        // Without this the dialog lands on whatever screen AppKit calls "main" (often the
        // other monitor). Centre it on the screen the FolderTop panel is on, once the
        // modal session has placed it.
        let panelScreen = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" })?.screen
        DispatchQueue.main.async {
            guard let screen = panelScreen ?? NSScreen.main else { return }
            let v = screen.visibleFrame, size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2))
            panel.orderFrontRegardless()
        }
        let response = panel.runModal()
        if response == .OK, let url = panel.url {
            store.addFolder(path: url.path, displayName: url.lastPathComponent)
        }
        if let prev = previousApp, prev != NSRunningApplication.current {
            prev.activate()
        }
    }
}

// MARK: - Detail View (Files list/grid)

struct DetailView: View {
    @ObservedObject var store: AppStore
    
    @State private var files: [LocalFile] = []
    @State private var currentURL: URL? = nil
    @State private var searchText = ""
    // What the field held before the last edit: a jump of 2+ characters is a paste.
    @State private var lastSearchText = ""
    // Search every mounted folder instead of just the open one.
    @AppStorage("FolderTopSearchAll") private var searchAll = false
    @StateObject private var search = GlobalSearch()
    @ObservedObject private var ops = FileOps.shared
    @State private var tagFilter: String? = nil
    @State private var detailWidth: CGFloat = 800
    @State private var prompt: NamePrompt? = nil
    // Where to go once the sidebar selection has switched (opening a search result's place).
    @State private var pendingURL: URL? = nil
    // Multi-selection: cmd-click toggles a row, shift-click selects a range from
    // the anchor, a plain click selects just one. Anchor is the last plain/cmd click.
    @State private var selectedFileIDs: Set<URL> = []
    @State private var selectionAnchorID: URL? = nil
    // Set by keyboard navigation so the list/grid scrolls the new selection into view.
    @State private var scrollTarget: URL? = nil
    @State private var gridColumnCount = 1
    @State private var rowCache = VisibleRows()
    @FocusState private var searchFocused: Bool
    private var gridStride: Int { viewMode == .grid ? gridColumnCount : 1 }
    // Persisted so the list/grid choice survives app restarts.
    @AppStorage("FolderShelfViewMode") private var viewMode: ViewMode = .list
    // Every mounted folder keeps its own sort (see AppStore.currentSort).
    // Default: newest-modified first, with no folder grouping, so a fresh install
    // opens straight into a pure "most recently modified on top" order.
    private var sortField: SortField {
        get { store.currentSort.field }
        nonmutating set { store.currentSort.field = newValue }
    }
    private var sortAscending: Bool {
        get { store.currentSort.ascending }
        nonmutating set { store.currentSort.ascending = newValue }
    }
    // When on, folders are grouped above files ("文件夹始终置顶", Finder's default).
    // Off by default → a pure single-key sort (everything strictly by modified date).
    @AppStorage("FolderShelfFoldersOnTop") private var foldersOnTop = false

    // Column visibility (persisted)
    @AppStorage("FolderShelfShowType") private var showType = true
    @AppStorage("FolderShelfShowModified") private var showDateModified = true
    @AppStorage("FolderShelfShowCreated") private var showDateCreated = true
    @AppStorage("FolderShelfShowSize") private var showSize = true

    // Column order (persisted as comma-separated rawValues); drag a header to reorder.
    @AppStorage("FolderShelfColumnOrder") private var columnOrderRaw: String = "type,dateModified,dateCreated,size"
    @State private var columns: [FileColumn] = FileColumn.allCases
    @State private var draggingColumn: FileColumn? = nil

    // Resizable Columns Widths
    // (remembered per mounted folder, see AppStore.currentWidths)
    @State private var widths = ColumnWidths()
    
    let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    
    // Column helpers (visibility / width / order) ------------------------------
    private func isVisible(_ c: FileColumn) -> Bool {
        switch c {
        case .type: return showType
        case .dateModified: return showDateModified
        case .dateCreated: return showDateCreated
        case .size: return showSize
        }
    }
    private func columnWidth(_ c: FileColumn) -> CGFloat {
        switch c {
        case .type: return widths.type
        case .dateModified: return widths.dateModified
        case .dateCreated: return widths.dateCreated
        case .size: return widths.size
        }
    }
    private func remembered(_ key: WritableKeyPath<ColumnWidths, CGFloat>) -> Binding<CGFloat> {
        Binding(get: { widths[keyPath: key] }, set: { setWidth(key, $0) })
    }
    private func setWidth(_ key: WritableKeyPath<ColumnWidths, CGFloat>, _ value: CGFloat) {
        widths[keyPath: key] = value
        store.currentWidths = widths
    }
    private func columnWidthBinding(_ c: FileColumn) -> Binding<CGFloat> {
        switch c {
        case .type: return remembered(\.type)
        case .dateModified: return remembered(\.dateModified)
        case .dateCreated: return remembered(\.dateCreated)
        case .size: return remembered(\.size)
        }
    }
    private var visibleColumns: [FileColumn] { columns.filter { isVisible($0) } }
    private func persistColumnOrder() {
        columnOrderRaw = columns.map { $0.rawValue }.joined(separator: ",")
    }

    var sortedFiles: [LocalFile] {
        let sort = store.currentSort
        let sortField = sort.field, sortAscending = sort.ascending
        return (searchingAll ? search.results : files).sorted { (f1, f2) -> Bool in
            // Keep folders above files only when "文件夹始终置顶" is on (Finder-like).
            // Off → a single pure sort key (e.g. strict created-date order).
            if foldersOnTop && f1.isDirectory != f2.isDirectory {
                return f1.isDirectory
            }
            switch sortField {
            case .name:
                return sortAscending ? f1.name.localizedStandardCompare(f2.name) == .orderedAscending : f1.name.localizedStandardCompare(f2.name) == .orderedDescending
            case .dateModified:
                return sortAscending ? f1.dateModified < f2.dateModified : f1.dateModified > f2.dateModified
            case .dateCreated:
                return sortAscending ? f1.dateCreated < f2.dateCreated : f1.dateCreated > f2.dateCreated
            case .size:
                return sortAscending ? f1.size < f2.size : f1.size > f2.size
            case .type:
                return sortAscending ? f1.typeDescription.localizedCompare(f2.typeDescription) == .orderedAscending : f1.typeDescription.localizedCompare(f2.typeDescription) == .orderedDescending
            }
        }
    }
    
    private var searchingAll: Bool {
        searchAll && !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Before the tag filter (the filter dots count these).
    private func matchesSearch(_ f: LocalFile) -> Bool {
        searchText.isEmpty || searchingAll || f.name.localizedCaseInsensitiveContains(searchText)
    }

    var filteredFiles: [LocalFile] {
        let key = VisibleRows.Key(source: searchingAll ? search.results : files, sort: store.currentSort,
                                  foldersOnTop: foldersOnTop, query: searchingAll ? "" : searchText, tag: tagFilter)
        return rowCache.get(key) {
            sortedFiles.filter { f in
                matchesSearch(f) && (tagFilter == nil || f.tags.contains { $0.name == tagFilter })
            }
        }
    }

    private func open(_ dir: URL) {
        currentURL = dir
        tagFilter = nil
        selectedFileIDs = []
        selectionAnchorID = nil
        refreshFiles()
    }

    private var emptyText: String {
        if PathJump.looksLikePath(searchText) { return "找不到这个路径（按回车重试）" }
        if searchingAll && search.isSearching { return "搜索中…" }
        return searchText.isEmpty && tagFilter == nil ? "当前文件夹为空，或无法访问" : "没有找到匹配的文件"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header control bar
            HStack(spacing: 8) {
                // Navigation / Breadcrumbs
                if let folder = store.selectedFolder, let current = currentURL {
                    // Compare standardized paths so a trailing slash can't fool us into
                    // thinking we're below root and let the user navigate ABOVE the mount.
                    let atRoot = current.standardizedFileURL.path == folder.url.standardizedFileURL.path
                    HStack(spacing: 2) {
                        if !atRoot {
                            IconButton(symbol: "chevron.left", tip: "返回上一级", size: 13) { open(current.deletingLastPathComponent()) }
                                .padding(.leading, -8)
                        }

                        Text(atRoot ? folder.displayName : current.lastPathComponent)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minWidth: 44, alignment: .leading)
                            .padding(.trailing, 4)

                        IconButton(symbol: "arrow.up.forward.app", tip: "在访达中打开当前目录") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: current.path)
                        }
                        IconButton(symbol: "folder.badge.plus", tip: "新建文件夹", action: promptNewFolder)
                    }
                    // The search field gives way before the folder name does.
                    .layoutPriority(1)
                }

                Spacer(minLength: 4)

                if store.selectedFolder != nil { tagFilterBar }

                if store.selectedFolder != nil {
                    ViewModeSwitch(mode: $viewMode)
                    SearchField(text: $searchText, everywhere: $searchAll, focused: $searchFocused)
                        .onSubmit { jumpToPath(searchText) }
                        .frame(minWidth: 128, idealWidth: 170, maxWidth: 170)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: store.selectedFolder == nil ? 0 : 52)

            if store.selectedFolder != nil { HairlineH() }

            // Files browser area
            if let folder = store.selectedFolder {
                Group {
                    if viewMode == .list {
                        listTableView(folder: folder)
                    } else if filteredFiles.isEmpty {
                        emptyFilesView(folder: folder)
                    } else {
                        gridFilesView(folder: folder)
                    }
                }
                // Blank area (rows bring their own menu).
                .contextMenu {
                    Button("新建文件夹…", action: promptNewFolder)
                    if let last = ops.stack.last {
                        Button("撤销“\(last.title)”") { ops.undo() }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 34, weight: .light))
                        .foregroundColor(Theme.textTertiary)
                    Text("把文件夹拖到这里")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { store.mountFolders($0) }
            }

            if let folder = store.selectedFolder {
                DetailFooter(crumbs: searchingAll ? [] : Crumbs.make(root: folder.url, rootName: folder.displayName, current: currentURL ?? folder.url),
                             summary: FileText.summary(count: filteredFiles.count,
                                                       selected: selectedFileIDs.isEmpty ? [] : filteredFiles.filter { selectedFileIDs.contains($0.id) }),
                             open: open)
            }
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { detailWidth = geo.size.width }
                .onChange(of: geo.size.width) { w in detailWidth = w }
        })
        .overlay(alignment: .bottom) {
            noticeBar.animation(Motion.snappy, value: ops.notice)
        }
        .overlay {
            if let p = prompt {
                NamePromptView(prompt: p) { prompt = nil }
                    .id(p.id)
            }
        }
        .onChange(of: searchText) { text in
            let pasted = text.count - lastSearchText.count > 1
            lastSearchText = text
            // A pasted full path opens its place right away; a typed one waits for Return,
            // so "/Users" on the way to a deeper path does not jump early.
            if pasted && jumpToPath(text) { return }
            runGlobalSearch()
        }
        .onChange(of: searchAll) { _ in runGlobalSearch() }
        .onChange(of: ops.notice) { n in
            // Every file operation and undo ends in a notice.
            guard let n = n else { return }
            refreshFiles()
            selectedFileIDs = selectedFileIDs.filter { FileManager.default.fileExists(atPath: $0.path) }
            Shelf.shared.prune()
            search.invalidate()
            if searchingAll { runGlobalSearch() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                if ops.notice?.id == n.id { ops.notice = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .folderTopPanelDidShow)) { _ in
            refreshInBackground()
            search.panelShown()
            Shelf.shared.prune()
        }
        .onReceive(NotificationCenter.default.publisher(for: .folderTopPanelDidHide)) { _ in
            search.panelHidden()
            prompt = nil
        }
        .onChange(of: store.selectedFolderID) { _ in
            currentURL = pendingURL ?? store.selectedFolder?.url
            pendingURL = nil
            tagFilter = nil
            widths = store.currentWidths
            refreshFiles()
        }
        .onChange(of: selectedFileIDs) { _ in
            // Keep an open Quick Look preview in step with the selection.
            guard PreviewController.shared.isVisible else { return }
            let urls = selectedURLsInOrder
            if urls.isEmpty { PreviewController.shared.close() } else { PreviewController.shared.update(urls) }
        }
        .background(PreviewKeyCatcher(onKey: handlePreviewKey))
        .onAppear {
            columns = decodeColumnOrder(columnOrderRaw)
            widths = store.currentWidths
            if currentURL == nil {
                currentURL = store.selectedFolder?.url
            }
            refreshFiles()
        }
        .onReceive(timer) { _ in
            if folderTopWindow?.isVisible != false { refreshInBackground() }
        }
    }
    
    // MARK: Tag filter, search, notices

    @ViewBuilder
    private var tagFilterBar: some View {
        let counts = tagCounts((searchingAll ? search.results : files).filter(matchesSearch))
        let all = counts.map { $0.tag } + (tagFilter.map { f in counts.contains { $0.tag.name == f } ? [] : [FileTag(name: f, color: FileTags.known()[f] ?? 0)] } ?? [])
        let title = currentURL?.lastPathComponent ?? ""
        let room = TagBar.room(detailWidth: detailWidth, title: title)
        let fit = TagBar.fitting(all.map { TagBar.itemWidth($0.name) }, in: room)
        // An active filter stays visible even when it would not fit.
        let shown = all.enumerated().filter { $0.offset < fit || $0.element.name == tagFilter }.map { $0.element }
        let rest = all.filter { t in !shown.contains { $0.name == t.name } }
        HStack(spacing: 0) {
            // Dot above, name below: readable without hovering.
            ForEach(shown, id: \.name) { tag in
                let on = tagFilter == tag.name
                Button(action: { tagFilter = on ? nil : tag.name }) {
                    VStack(spacing: 3) {
                        TagDot(color: tag.color, size: 9).frame(height: 9)
                        Text(tag.name)
                            .font(.system(size: TagBar.fontSize, weight: on ? .semibold : .medium))
                            .foregroundColor(on ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: TagBar.itemWidth(tag.name), height: 32)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? Color.primary.opacity(0.14) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .hoverTip("\(tag.name)  \(counts.first { $0.tag.name == tag.name }?.count ?? 0)", delay: 0)
            }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest, id: \.name) { tag in
                        Button(tag.name) { tagFilter = tag.name }
                    }
                } label: { Image(systemName: "tag") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: TagBar.menuWidth, height: 28)
            }
        }
        .fixedSize()
    }

    private func runGlobalSearch() {
        // A path is not a name to look for.
        let query = PathJump.looksLikePath(searchText) ? "" : searchText
        search.search(searchAll ? query : "", roots: store.allMounts.map { $0.path })
    }

    /// Search field holding a path to something that exists: open its folder and select it
    /// (a folder path opens the folder itself). Returns whether it jumped.
    @discardableResult
    private func jumpToPath(_ text: String) -> Bool {
        guard let (url, isDir) = PathJump.resolve(text) else { return false }
        if isDir { reveal(url) } else { reveal(url.deletingLastPathComponent(), select: url) }
        searchFocused = false
        return true
    }

    @ViewBuilder
    private var noticeBar: some View {
        if let n = ops.notice {
            HStack(spacing: 10) {
                Text(n.text).font(.system(size: 12)).foregroundColor(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                if n.canUndo && !ops.stack.isEmpty {
                    Button(action: { ops.undo() }) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .hoverTip("撤销")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, n.canUndo ? 6 : 14)
            .frame(minHeight: 32)
            .background(Capsule(style: .continuous).fill(Theme.chrome))
            .overlay(Capsule(style: .continuous).stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
            .transition(Motion.reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Opens `dir` in the mounted folder it belongs to and selects `file` there.
    private func reveal(_ dir: URL, select file: URL? = nil) {
        guard let m = store.mount(containing: dir) else {
            NSWorkspace.shared.activateFileViewerSelecting([file ?? dir])
            return
        }
        searchText = ""
        tagFilter = nil
        if store.selectedFolderID == m.folder.id {
            currentURL = dir
            refreshFiles()
        } else {
            pendingURL = dir
            store.select(workspace: m.workspace.id, folder: m.folder.id)
        }
        selectedFileIDs = []
        selectionAnchorID = nil
        guard let file = file else { return }
        // After the new list is in place.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let match = files.first(where: { $0.url.standardizedFileURL.path == file.standardizedFileURL.path }) else { return }
            selectedFileIDs = [match.id]
            selectionAnchorID = match.id
            scrollTarget = match.id
        }
    }

    private func promptNewFolder() {
        guard let dir = currentURL ?? store.selectedFolder?.url else { return }
        prompt = NamePrompt(title: "新建文件夹", text: "新建文件夹") { name in
            if let made = ops.newFolder(named: name, in: dir) {
                refreshFiles()
                if let f = files.first(where: { $0.url.lastPathComponent == made.lastPathComponent }) {
                    selectedFileIDs = [f.id]
                    selectionAnchorID = f.id
                    scrollTarget = f.id
                }
            }
        }
    }

    // Total width of every column to the right of the name column, including the
    // 15pt gap/divider that follows each one (and the gap after the name column).
    private var otherColumnsWidth: CGFloat {
        var w: CGFloat = 15
        for c in visibleColumns { w += columnWidth(c) + 15 }
        return w
    }

    @ViewBuilder
    private func headerLabel(_ title: String, _ field: SortField) -> some View {
        HStack(spacing: 2) {
            Text(title)
            if sortField == field {
                Image(systemName: sortAscending ? "chevron.up" : "chevron.down").font(.system(size: 9))
            }
        }
        .font(.system(size: 11, weight: sortField == field ? .semibold : .medium))
        .foregroundColor(sortField == field ? Theme.textPrimary : Theme.textSecondary)
    }

    @ViewBuilder
    private func listHeader(nameW: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(action: { toggleSort(.name) }) { headerLabel("名称", .name) }
                .buttonStyle(.plain)
                .frame(width: nameW, alignment: .leading)
            // Dragging this resizes the name column (and triggers horizontal scroll for long names).
            ResizableHeaderDivider(width: Binding(get: { nameW }, set: { setWidth(\.name, $0) }), minWidth: 120)

            // Optional columns: rendered in the user's order; drag a header onto
            // another to reorder (the name column always stays first, like Finder).
            ForEach(visibleColumns) { col in
                Button(action: { toggleSort(col.sortField) }) { headerLabel(col.title, col.sortField) }
                    .buttonStyle(.plain)
                    .frame(width: columnWidth(col), alignment: .leading)
                    .opacity(draggingColumn == col ? 0.35 : 1)
                    .onDrag {
                        draggingColumn = col
                        return NSItemProvider(object: col.rawValue as NSString)
                    }
                    .onDrop(of: [UTType.text.identifier],
                            delegate: ColumnDropDelegate(target: col,
                                                         columns: $columns,
                                                         dragging: $draggingColumn,
                                                         persist: persistColumnOrder))
                ResizableHeaderDivider(width: columnWidthBinding(col), minWidth: col.minWidth)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .frame(width: 48 + nameW + otherColumnsWidth, alignment: .leading)
        // Opaque base so the pinned header never shows the rows scrolling underneath it.
        .background(Theme.content)
        .overlay(HairlineH(), alignment: .bottom)
        .contextMenu {
            Menu("排序方式") {
                Button { setSort(.name) } label: { sortMenuLabel("名称", .name) }
                Button { setSort(.type) } label: { sortMenuLabel("种类", .type) }
                Button { setSort(.dateModified) } label: { sortMenuLabel("修改日期", .dateModified) }
                Button { setSort(.dateCreated) } label: { sortMenuLabel("创建日期", .dateCreated) }
                Button { setSort(.size) } label: { sortMenuLabel("大小", .size) }
                Divider()
                Button { sortAscending = true } label: {
                    Label("升序", systemImage: sortAscending ? "checkmark" : "arrow.up")
                }
                Button { sortAscending = false } label: {
                    Label("降序", systemImage: !sortAscending ? "checkmark" : "arrow.down")
                }
            }
            Toggle("文件夹始终置顶", isOn: $foldersOnTop)
            Divider()
            Section("显示列") {
                Toggle("种类", isOn: $showType)
                Toggle("修改日期", isOn: $showDateModified)
                Toggle("创建日期", isOn: $showDateCreated)
                Toggle("大小", isOn: $showSize)
            }
        }
    }

    private func setSort(_ field: SortField) {
        if sortField == field { sortAscending.toggle() } else { sortField = field }
    }

    @ViewBuilder
    private func sortMenuLabel(_ title: String, _ field: SortField) -> some View {
        if sortField == field {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    @ViewBuilder
    func listTableView(folder: FolderItem) -> some View {
        GeometryReader { geo in
            let basePad: CGFloat = 48
            // Name column fills the viewport when there's room; grows past it (→ horizontal
            // scroll) when the user widens it or the window is too narrow for all columns.
            let nameW = max(widths.name, geo.size.width - basePad - otherColumnsWidth)
            let totalW = basePad + nameW + otherColumnsWidth
            ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                LazyVStack(spacing: 2, pinnedViews: [.sectionHeaders]) {
                    Section {
                        if filteredFiles.isEmpty {
                            Text(emptyText)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.textSecondary)
                                .frame(width: geo.size.width, height: max(60, geo.size.height - 60))
                        } else {
                            ForEach(filteredFiles) { file in
                                FileRowView(
                                    file: file,
                                    location: searchingAll ? store.location(of: file.url) : nil,
                                    isSelected: selectedFileIDs.contains(file.id),
                                    columns: visibleColumns,
                                    nameWidth: nameW,
                                    typeWidth: widths.type,
                                    modifiedWidth: widths.dateModified,
                                    createdWidth: widths.dateCreated,
                                    sizeWidth: widths.size,
                                    onClick: { shift, cmd in selectFile(file, shift: shift, command: cmd) },
                                    onDoubleClick: { handleFileDoubleTap(file: file) },
                                    dragURLs: { dragURLs(for: file) },
                                    menuItems: { menuItems(for: file) },
                                    onDropFiles: dropHandler(for: file)
                                )
                            }
                        }
                    } header: {
                        listHeader(nameW: nameW)
                    }
                }
                .frame(width: totalW, alignment: .leading)
                .padding(.bottom, 6)
                .background(QuietScroll().frame(width: 0, height: 0))
                // A two-axis ScrollView centres content smaller than the viewport, which
                // left a blank band above short folders. Pin it to the top-left instead.
                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
                handleDrop(providers: providers, destFolder: folder)
            }
            .onChange(of: scrollTarget) { id in
                if let id = id { proxy.scrollTo(id) }
            }
            }
        }
    }

    @ViewBuilder
    func emptyFilesView(folder: FolderItem) -> some View {
        VStack {
            Spacer()
            Text(emptyText)
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            handleDrop(providers: providers, destFolder: folder)
        }
    }

    @ViewBuilder
    func gridFilesView(folder: FolderItem) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: GridMetrics.item), spacing: GridMetrics.spacing)], spacing: GridMetrics.spacing) {
                ForEach(filteredFiles) { file in
                    FileCardView(
                        file: file,
                        location: searchingAll ? store.location(of: file.url) : nil,
                        isSelected: selectedFileIDs.contains(file.id),
                        onClick: { shift, cmd in selectFile(file, shift: shift, command: cmd) },
                        onDoubleClick: { handleFileDoubleTap(file: file) },
                        dragURLs: { dragURLs(for: file) },
                        menuItems: { menuItems(for: file) },
                        onDropFiles: dropHandler(for: file)
                    )
                }
            }
            .padding(GridMetrics.padding)
            .background(QuietScroll().frame(width: 0, height: 0))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            handleDrop(providers: providers, destFolder: folder)
        }
        .onChange(of: scrollTarget) { id in
            if let id = id { proxy.scrollTo(id) }
        }
        // Track the grid's column count so up/down move by a whole row.
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { gridColumnCount = PreviewNav.gridColumns(width: geo.size.width) }
                .onChange(of: geo.size.width) { w in gridColumnCount = PreviewNav.gridColumns(width: w) }
        })
        }
    }

    func toggleSort(_ field: SortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = true
        }
    }
    
    func refreshFiles() {
        guard let folderURL = currentURL ?? store.selectedFolder?.url else {
            files = []
            return
        }
        setFiles(Self.list(folderURL))
    }

    /// Listing a big folder takes a few hundred ms, so the periodic refresh stays off the main
    /// thread.
    private func refreshInBackground() {
        guard let folderURL = currentURL ?? store.selectedFolder?.url else { return }
        DispatchQueue.global(qos: .utility).async {
            let fresh = Self.list(folderURL)
            DispatchQueue.main.async {
                if folderURL == currentURL ?? store.selectedFolder?.url { setFiles(fresh) }
            }
        }
    }

    private func setFiles(_ fresh: [LocalFile]) {
        // The 3-second refresh usually finds nothing new; don't redraw for it.
        guard fresh != files else { return }
        files = fresh
        FileTags.learn(Array(Set(fresh.flatMap { $0.tags })))
    }

    private static func list(_ folderURL: URL) -> [LocalFile] {
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey, .localizedNameKey], options: [.skipsHiddenFiles])
            return urls.map { LocalFile(url: $0) }
        } catch {
            print("Failed to read directory \(folderURL.path): \(error)")
            return []
        }
    }
    
    func handleFileDoubleTap(file: LocalFile) {
        if file.isDirectory && searchingAll {
            reveal(file.url)
        } else if file.isDirectory {
            currentURL = file.url
            tagFilter = nil
            searchText = ""          // start fresh in the new folder, like Finder
            selectedFileIDs = []
            selectionAnchorID = nil
            refreshFiles()
        } else {
            Self.openBringingToFront(file.url)
        }
    }

    /// Plain open, without activating FolderTop first. r12 activated FolderTop and yielded
    /// focus to the file's handler, but under Stage Manager every extra activation pushes
    /// the current stage (e.g. Obsidian) into the strip. FolderTop is never active, so it
    /// cannot hand focus over anyway: the opened app has to raise itself (the Obsidian
    /// opener plugin does). (2026-11-23, r13)
    static func openBringingToFront(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: Quick Look (space / Esc / arrows)

    private var selectedURLsInOrder: [URL] {
        filteredFiles.filter { selectedFileIDs.contains($0.id) }.map { $0.url }
    }

    /// Returns true when the key was consumed.
    private func handlePreviewKey(_ event: NSEvent) -> Bool {
        if event.window?.firstResponder is NSText { return false }   // typing in the search field
        if event.keyCode == 6, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {   // ⌘Z
            if prompt == nil && !ops.stack.isEmpty { ops.undo(); return true }
            return false
        }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command, prompt == nil,
           !PreviewNav.isInsideTable(event.window?.firstResponder), handleCommandKey(event.keyCode) { return true }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let preview = PreviewController.shared
        switch event.keyCode {
        case 49:   // space: toggle
            if event.isARepeat { return true }
            if preview.isVisible { preview.close(); return true }
            let urls = selectedURLsInOrder
            guard !urls.isEmpty else { return false }
            preview.show(urls, host: event.window ?? NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }))
            return true
        case 53:   // esc: close
            guard preview.isVisible else { return false }
            preview.close()
            return true
        case 123, 124, 125, 126:   // arrows move the selection (Finder-style)
            guard PreviewNav.arrowsMoveFiles(previewVisible: preview.isVisible,
                                             focusInSidebarList: PreviewNav.isInsideTable(event.window?.firstResponder)) else { return false }
            let up = event.keyCode == 126, down = event.keyCode == 125
            let left = event.keyCode == 123, right = event.keyCode == 124
            // The list only moves vertically; the grid moves in both directions.
            if viewMode == .list && !(up || down) { return false }
            let visible = filteredFiles
            guard !visible.isEmpty else { return false }
            let delta = up ? -gridStride : down ? gridStride : left ? -1 : 1
            let picked = visible.indices.filter { selectedFileIDs.contains(visible[$0].id) }
            let next = PreviewNav.move(from: delta > 0 ? picked.max() : picked.min(), count: visible.count, delta: delta)
            guard visible.indices.contains(next) else { return true }
            selectedFileIDs = [visible[next].id]
            selectionAnchorID = visible[next].id
            scrollTarget = visible[next].id
            return true
        default:
            return false
        }
    }

    /// Finder's own keys, for the selected files.
    private func handleCommandKey(_ code: UInt16) -> Bool {
        let picked = filteredFiles.filter { selectedFileIDs.contains($0.id) }
        switch code {
        case 0:     // ⌘A
            selectedFileIDs = Set(filteredFiles.map { $0.id })
        case 3:     // ⌘F
            searchFocused = true
        case 8:     // ⌘C
            guard !picked.isEmpty else { return false }
            copyToPasteboard(picked)
            ops.show("已拷贝 \(picked.count) 项")
        case 51:    // ⌘⌫
            guard !picked.isEmpty else { return false }
            trashFiles(picked)
        case 125:   // ⌘↓
            guard picked.count == 1 else { return false }
            handleFileDoubleTap(file: picked[0])
        case 126:   // ⌘↑
            guard !searchingAll, let root = store.selectedFolder?.url, let cur = currentURL,
                  cur.standardizedFileURL.path != root.standardizedFileURL.path else { return false }
            open(cur.deletingLastPathComponent())
        default:
            return false
        }
        return true
    }

    // MARK: Selection (single / cmd-toggle / shift-range)

    private func selectFile(_ file: LocalFile, shift: Bool, command: Bool) {
        let visible = filteredFiles
        if shift, let anchorID = selectionAnchorID,
           let a = visible.firstIndex(where: { $0.id == anchorID }),
           let b = visible.firstIndex(where: { $0.id == file.id }) {
            // Range from the anchor to the clicked row; anchor stays put so a
            // follow-up shift-click can grow or shrink the same range.
            let range = min(a, b)...max(a, b)
            selectedFileIDs = Set(visible[range].map { $0.id })
        } else if command {
            if selectedFileIDs.contains(file.id) {
                selectedFileIDs.remove(file.id)
            } else {
                selectedFileIDs.insert(file.id)
            }
            selectionAnchorID = file.id
        } else {
            selectedFileIDs = [file.id]
            selectionAnchorID = file.id
        }
    }

    // What a drag starting on `file` should carry: the whole selection when the
    // row is part of a multi-selection, otherwise just that one file (in the
    // current display order so the drop lands them in a sensible sequence).
    private func dragURLs(for file: LocalFile) -> [URL] {
        if selectedFileIDs.contains(file.id) && selectedFileIDs.count > 1 {
            return filteredFiles.filter { selectedFileIDs.contains($0.id) }.map { $0.url }
        }
        return [file.url]
    }

    // MARK: Finder-style right-click actions

    // Right-clicking a row that's part of a multi-selection acts on the whole
    // selection (like Finder); otherwise it acts on just that one file. Built as
    // plain data so the AppKit interaction layer can show it as an NSMenu.
    private func menuItems(for file: LocalFile) -> [RowMenuItem] {
        let multi = selectedFileIDs.contains(file.id) && selectedFileIDs.count > 1
        let targets = multi ? filteredFiles.filter { selectedFileIDs.contains($0.id) } : [file]
        let urls = targets.map { $0.url }
        let n = multi ? "（\(targets.count) 项）" : ""
        var items: [RowMenuItem] = []
        if !multi { items.append(RowMenuItem(title: "打开") { handleFileDoubleTap(file: file) }) }
        items.append(RowMenuItem(title: "在访达中显示" + n) { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        if searchingAll && !multi {
            items.append(RowMenuItem(title: "打开所在位置") { reveal(file.url.deletingLastPathComponent(), select: file.url) })
        }
        items.append(.separator)
        items.append(RowMenuItem(title: "标签" + n, children: tagMenu(targets)))
        let places = movePlaces(urls)
        if !places.isEmpty { items.append(RowMenuItem(title: "移动到" + n, children: places)) }
        items.append(RowMenuItem(title: "放入暂存架" + n) { Shelf.shared.add(urls) })
        items.append(.separator)
        if !multi { items.append(RowMenuItem(title: "重命名…") { renameFile(file) }) }
        items.append(RowMenuItem(title: "拷贝" + n) { copyToPasteboard(targets) })
        items.append(RowMenuItem(title: "拷贝路径" + n) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urls.map { $0.path }.joined(separator: "\n"), forType: .string)
        })
        // An archive holds one folder's files; results from several folders can't share one.
        if Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count == 1 {
            items.append(RowMenuItem(title: "压缩" + n) { ops.zip(urls) { _ in } })
        }
        items.append(.separator)
        if let last = ops.stack.last { items.append(RowMenuItem(title: "撤销“\(last.title)”") { ops.undo() }) }
        items.append(RowMenuItem(title: "移到废纸篓" + n) { trashFiles(targets) })
        return items
    }

    private func tagMenu(_ targets: [LocalFile]) -> [RowMenuItem] {
        let urls = targets.map { $0.url }
        var items = FileTags.menuTags(favorites: FileTags.finderFavorites(), known: FileTags.known()).map { tag -> RowMenuItem in
            var item = RowMenuItem(title: tag.name) { ops.toggleTag(tag, on: urls) }
            item.image = tag.swatch
            item.checked = targets.allSatisfy { $0.tags.contains { $0.name == tag.name } }
            return item
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(RowMenuItem(title: "新建标签…") {
            prompt = NamePrompt(title: "新建标签", text: "") { name in
                ops.toggleTag(FileTag(name: name, color: FileTags.known()[name] ?? 0), on: urls)
            }
        })
        return items
    }

    /// Every other mounted folder: this workspace's first, then the rest.
    private func movePlaces(_ urls: [URL]) -> [RowMenuItem] {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        let here = Set((store.selectedWorkspace?.folders ?? []).map { $0.id })
        func usable(_ f: FolderItem) -> Bool {
            let path = f.url.standardizedFileURL.path
            // Not where it already is, and not into itself.
            return parents != [path] && !urls.contains { path == $0.standardizedFileURL.path || path.hasPrefix($0.standardizedFileURL.path + "/") }
        }
        let mounts = store.allMounts.filter(usable)
        func item(_ f: FolderItem) -> RowMenuItem {
            var m = RowMenuItem(title: f.displayName) { ops.move(urls, to: f.url) {} }
            m.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            return m
        }
        let mine = mounts.filter { here.contains($0.id) }.map(item), others = mounts.filter { !here.contains($0.id) }.map(item)
        return mine + (mine.isEmpty || others.isEmpty ? [] : [.separator]) + others
    }

    func renameFile(_ file: LocalFile) {
        prompt = NamePrompt(title: "重命名", text: file.url.lastPathComponent) { newName in
            guard newName != file.url.lastPathComponent, !newName.contains("/") else { return }
            if let dest = ops.rename(file.url, to: newName) {
                refreshFiles()
                if let f = files.first(where: { $0.url.lastPathComponent == dest.lastPathComponent }) {
                    selectedFileIDs = [f.id]
                    selectionAnchorID = f.id
                }
            }
        }
    }

    func copyToPasteboard(_ files: [LocalFile]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(files.map { $0.url as NSURL })
    }

    func trashFiles(_ files: [LocalFile]) {
        ops.trash(files.map { $0.url })
    }

    private func dropHandler(for file: LocalFile) -> (([URL], Bool) -> Void)? {
        guard file.isDirectory else { return nil }
        return { urls, move in FileDrop.perform(urls, into: file.url, move: move) }
    }

    func handleDrop(providers: [NSItemProvider], destFolder: FolderItem) -> Bool {
        let destURL = currentURL ?? destFolder.url
        loadFileURLs(providers) { urls in
            // A row dragged a little and let go in its own folder is not a copy request.
            let incoming = urls.filter { $0.deletingLastPathComponent().standardizedFileURL.path != destURL.standardizedFileURL.path }
            if !incoming.isEmpty { ops.copy(incoming, to: destURL) {} }
        }
        return true
    }
}

// MARK: - Resizable Header Divider

struct ResizableHeaderDivider: View {
    @Binding var width: CGFloat
    let minWidth: CGFloat
    // nil = not currently dragging. Captured once at drag start so the column
    // tracks from its real starting width rather than a fragile 0 sentinel.
    @State private var startWidth: CGFloat? = nil

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 14)
            // Generous transparent grab zone so the 1pt line is easy to catch.
            .padding(.horizontal, 7)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = startWidth ?? width
                        if startWidth == nil { startWidth = base }
                        // Drag right widens the column, drag left narrows it.
                        width = max(minWidth, base + value.translation.width)
                    }
                    .onEnded { _ in
                        startWidth = nil
                    }
            )
    }
}

// MARK: - Column Reorder Drop Delegate

// Live-reorders the column array as a dragged header passes over another header,
// then persists the new order when the drag is released.
struct ColumnDropDelegate: DropDelegate {
    let target: FileColumn
    @Binding var columns: [FileColumn]
    @Binding var dragging: FileColumn?
    let persist: () -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging = dragging, dragging != target,
              let from = columns.firstIndex(of: dragging),
              let to = columns.firstIndex(of: target) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            columns.move(fromOffsets: IndexSet(integer: from),
                         toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        persist()
        return true
    }
}

/// Sizing of the labelled tag buttons in the header row.
enum TagBar {
    static let fontSize: CGFloat = 11
    static let menuWidth: CGFloat = 30
    static let maxItem: CGFloat = 130

    static func textWidth(_ s: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }
    /// Sized for the bold (selected) form so selecting never shifts the neighbours.
    static func itemWidth(_ name: String) -> CGFloat {
        min(maxItem, max(28, textWidth(name, size: fontSize, weight: .semibold) + 8))
    }
    /// What the header has left for tags: the rest is the title (up to 150 of it), icons, the
    /// view switch and the search field at its narrowest.
    static func room(detailWidth: CGFloat, title: String) -> CGFloat {
        detailWidth - min(160, textWidth(title, size: 15, weight: .bold)) - 344
    }
    /// How many leading items fit, keeping space for the overflow menu when not all do.
    static func fitting(_ widths: [CGFloat], in room: CGFloat) -> Int {
        if widths.reduce(0, +) <= room { return widths.count }
        var used = menuWidth, n = 0
        for w in widths { used += w; if used > room { break }; n += 1 }
        return n
    }
}

// MARK: - Tag dots

struct TagDot: View {
    let color: Int
    var size: CGFloat = 9
    var body: some View {
        if let c = FileTag.nsColor(color) {
            Circle().fill(Color(nsColor: c)).frame(width: size, height: size)
        } else {
            Circle().stroke(Theme.textSecondary, lineWidth: 1).frame(width: size - 1, height: size - 1)
        }
    }
}

/// Up to three overlapping dots at the end of the name, like Finder.
struct TagDots: View {
    let tags: [FileTag]
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: -3) {
                ForEach(tags.suffix(3), id: \.name) { TagDot(color: $0.color) }
            }
            .accessibilityLabel(tags.map { $0.name }.joined(separator: "、"))
        }
    }
}

extension Text {
    func appendingName(_ name: String, spaced: Bool) -> Text {
        self + Text((spaced ? " " : "") + name).font(.system(size: 12)).foregroundColor(Theme.textPrimary)
    }
}

// MARK: - Name prompt

struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let commit: (String) -> Void
}

/// Asks for a name inside the panel. An NSAlert would need FolderTop to become the active app,
/// which rearranges Stage Manager.
struct NamePromptView: View {
    let prompt: NamePrompt
    let close: () -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(prompt: NamePrompt, close: @escaping () -> Void) {
        self.prompt = prompt
        self.close = close
        _text = State(initialValue: prompt.text)
    }

    private func commit() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        close()
        prompt.commit(name)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.25).contentShape(Rectangle()).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 12) {
                Text(prompt.title).font(.system(size: 13, weight: .bold)).foregroundColor(Theme.textPrimary)
                TextField("", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit(commit)
                HStack(spacing: 8) {
                    Spacer()
                    Button("取消", action: close)
                    Button("确定", action: commit).buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .frame(width: 340)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chrome))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        }
        .onExitCommand(perform: close)
        .onAppear {
            isPromptOpen = true
            folderTopWindow?.makeKey()
            DispatchQueue.main.async { focused = true }
        }
        .onDisappear {
            isPromptOpen = false
            hidePanelIfMouseLeft()
        }
    }
}

// MARK: - Shelf view

struct ShelfView: View {
    @ObservedObject var shelf = Shelf.shared
    @State private var isTargeted = false
    // A drag that starts and ends on the shelf must not take the file off it.
    @State private var droppedOnSelf = DropFlag()
    final class DropFlag { var hit = false }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .trailing) {
                HStack(spacing: 6) {
                    Image(systemName: shelf.items.isEmpty ? "tray" : "tray.full.fill")
                        .font(.system(size: 12))
                    Text("暂存架").font(.system(size: 12, weight: .medium))
                    if !shelf.items.isEmpty {
                        Text("\(shelf.items.count)").font(.system(size: 11)).foregroundColor(Theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundColor(Theme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(Rectangle())
                .overlay {
                    // Dragging the title drags everything.
                    if !shelf.items.isEmpty { interaction(for: shelf.items, tip: nil, open: nil) }
                }
                if !shelf.items.isEmpty {
                    Button(action: { shelf.clear() }) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .hoverTip("清空暂存架")
                    .padding(.trailing, 3)
                }
            }
            if !shelf.items.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(shelf.items, id: \.self) { url in
                            ShelfRow(url: url, onRemove: { shelf.remove([url]) }) {
                                interaction(for: [url], tip: url.lastPathComponent) { NSWorkspace.shared.open(url) }
                            }
                        }
                    }
                }
                .frame(height: CGFloat(min(shelf.items.count, 4)) * 28)
                .padding(.bottom, 4)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isTargeted ? Color.accentColor : Color.primary.opacity(0.18),
                              style: StrokeStyle(lineWidth: 1, dash: shelf.items.isEmpty ? [4, 3] : []))
        )
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
            droppedOnSelf.hit = true
            loadFileURLs(providers) { shelf.add($0) }
            return true
        }
    }

    private func interaction(for urls: [URL], tip: String?, open: (() -> Void)?) -> RowInteractionView {
        RowInteractionView(
            toolTip: tip,
            dragURLs: { droppedOnSelf.hit = false; return urls },
            onClick: { _, _ in },
            onDoubleClick: { open?() },
            onHover: { _ in },
            menuItems: {
                [RowMenuItem(title: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) },
                 RowMenuItem(title: urls.count > 1 ? "清空暂存架" : "移出暂存架") { shelf.remove(urls) }]
            },
            onDragEnded: { accepted in
                if accepted && !droppedOnSelf.hit { shelf.remove(urls) }
            }
        )
    }
}

struct ShelfRow<Interaction: View>: View {
    let url: URL
    let onRemove: () -> Void
    @ViewBuilder let interaction: () -> Interaction
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 6) {
                FileIconView(url: url)
                Text(url.lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 9)
            .padding(.trailing, isHovering ? 28 : 8)
            .frame(height: 28)
            .overlay(interaction())
            if isHovering {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill").font(.system(size: 11)).foregroundColor(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .hoverTip("移出暂存架")
            }
        }
        .background(isHovering ? Color.primary.opacity(0.07) : Color.clear)
        .onHover { isHovering = $0 }
    }
}

// MARK: - File Row View (List mode)

struct FileRowView: View {
    let file: LocalFile
    let location: String?   // shown for results from other folders
    let isSelected: Bool
    // Visible columns in display order (matches the header).
    let columns: [FileColumn]

    let nameWidth: CGFloat
    let typeWidth: CGFloat
    let modifiedWidth: CGFloat
    let createdWidth: CGFloat
    let sizeWidth: CGFloat

    let onClick: (Bool, Bool) -> Void   // (shiftDown, commandDown)
    let onDoubleClick: () -> Void
    let dragURLs: () -> [URL]
    let menuItems: () -> [RowMenuItem]
    let onDropFiles: (([URL], Bool) -> Void)?

    @State private var isHovering = false
    @State private var isDropTarget = false

    var body: some View {
        HStack(spacing: 0) {
            // Name Column (fixed width; widen it via the header divider and scroll
            // horizontally to reach the rest — full name shows on hover via .help).
            HStack(spacing: 8) {
                FileThumb(file: file, side: 20, imagesOnly: true)
                Text(file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textPrimary)
                    .layoutPriority(1)
                if let location = location {
                    Text(location)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
                Spacer(minLength: 0)
                TagDots(tags: file.tags)
            }
            .frame(width: nameWidth, alignment: .leading)
            Spacer().frame(width: 15)

            // Optional columns, rendered in the same order as the header.
            ForEach(columns) { col in
                columnCell(col)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .frame(width: columnWidth(col), alignment: .leading)
                Spacer().frame(width: 15)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected || isDropTarget ? Color.accentColor.opacity(0.30)
                                 : Color.primary.opacity(isHovering ? 0.06 : 0))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isDropTarget ? Color.accentColor : Color.clear, lineWidth: 2))
                .padding(.horizontal, 10)
        )
        .animation(Motion.quick, value: isHovering)
        // AppKit-backed interaction surface: click selection (with modifiers),
        // double-click to open, hover highlight, right-click menu, and a real
        // multi-item drag session so a whole selection drags out together.
        .overlay(
            RowInteractionView(
                toolTip: location.map { "\(file.name)\n\($0)" } ?? file.name,
                dragURLs: dragURLs,
                onClick: onClick,
                onDoubleClick: onDoubleClick,
                onHover: { isHovering = $0 },
                menuItems: menuItems,
                onDropFiles: onDropFiles,
                onDropTarget: { isDropTarget = $0 }
            )
        )
    }

    @ViewBuilder
    private func columnCell(_ col: FileColumn) -> some View {
        switch col {
        case .type:         Text(FileText.kind(file, width: typeWidth))
        case .dateModified: Text(FileText.date(file.dateModified, width: modifiedWidth))
        case .dateCreated:  Text(FileText.date(file.dateCreated, width: createdWidth))
        case .size:         Text(fileSizeString(file.size))
        }
    }

    private func columnWidth(_ col: FileColumn) -> CGFloat {
        switch col {
        case .type:         return typeWidth
        case .dateModified: return modifiedWidth
        case .dateCreated:  return createdWidth
        case .size:         return sizeWidth
        }
    }

    func fileSizeString(_ size: Int64) -> String { FileText.size(size) }
}

// MARK: - File Card View (Grid mode)

struct FileCardView: View {
    let file: LocalFile
    let location: String?   // shown for results from other folders
    let isSelected: Bool
    let onClick: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let dragURLs: () -> [URL]
    let menuItems: () -> [RowMenuItem]
    let onDropFiles: (([URL], Bool) -> Void)?
    @State private var isHovering = false
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 6) {
            FileThumb(file: file, side: GridMetrics.thumb)
                .scaleEffect(isHovering && !Motion.reduced ? 1.05 : 1)

            file.tags.suffix(3).reduce(Text("")) { text, tag in
                text + Text(Image(systemName: tag.color == 0 ? "circle" : "circle.fill"))
                    .font(.system(size: 8))
                    .foregroundColor(FileTag.nsColor(tag.color).map { Color(nsColor: $0) } ?? Theme.textSecondary)
            }
            .appendingName(file.name, spaced: !file.tags.isEmpty)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 32, alignment: .top)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected || isDropTarget ? Color.accentColor.opacity(0.26)
                                 : Color.primary.opacity(isHovering ? 0.05 : 0))
        )
        // An accent ring keeps the selected card readable on the dark background.
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected || isDropTarget ? Color.accentColor.opacity(isDropTarget ? 1 : 0.6) : Color.clear,
                              lineWidth: isDropTarget ? 2 : 1)
        )
        .animation(Motion.snappy, value: isHovering)
        .overlay(
            RowInteractionView(
                toolTip: location.map { "\(file.name)\n\($0)" } ?? file.name,
                dragURLs: dragURLs,
                onClick: onClick,
                onDoubleClick: onDoubleClick,
                onHover: { isHovering = $0 },
                menuItems: menuItems,
                onDropFiles: onDropFiles,
                onDropTarget: { isDropTarget = $0 }
            )
        )
    }
}

// MARK: - Row Interaction (AppKit drag/click/menu surface)

// A context-menu entry expressed as plain data; `title == nil` means a separator.
struct RowMenuItem {
    let title: String?
    let action: (() -> Void)?
    var image: NSImage? = nil
    var checked = false
    var children: [RowMenuItem]? = nil
    init(title: String?, action: (() -> Void)?) {
        self.title = title
        self.action = action
    }
    init(title: String, _ action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    init(title: String, children: [RowMenuItem]) {
        self.title = title
        self.action = nil
        self.children = children
    }
    static let separator = RowMenuItem(title: nil, action: nil)
}

// Transparent overlay that owns mouse interaction for a file row/card. SwiftUI's
// `.onDrag` can only ever vend a single item, so to drag a whole multi-selection
// out together we drop to AppKit and start a real NSDraggingSession with one
// dragging item per selected URL. This view also forwards click/double-click
// (with modifier flags), hover, and the right-click menu back to SwiftUI.
struct RowInteractionView: NSViewRepresentable {
    let toolTip: String?
    let dragURLs: () -> [URL]
    let onClick: (Bool, Bool) -> Void   // (shiftDown, commandDown)
    let onDoubleClick: () -> Void
    let onHover: (Bool) -> Void
    let menuItems: () -> [RowMenuItem]
    var onDragEnded: ((Bool) -> Void)? = nil   // true when the drop was accepted
    var onDropFiles: (([URL], Bool) -> Void)? = nil   // (files, move); nil = not a drop target
    var onDropTarget: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> RowInteractionNSView {
        let v = RowInteractionNSView()
        apply(to: v)
        return v
    }
    func updateNSView(_ nsView: RowInteractionNSView, context: Context) {
        apply(to: nsView)
    }
    private func apply(to v: RowInteractionNSView) {
        v.hoverText = toolTip
        v.dragURLs = dragURLs
        v.onClick = onClick
        v.onDoubleClick = onDoubleClick
        v.onHover = onHover
        v.menuItemsProvider = menuItems
        v.onDragEnded = onDragEnded
        v.onDropTarget = onDropTarget
        v.onDropFiles = onDropFiles
    }
}

final class RowInteractionNSView: NSView, NSDraggingSource {
    var dragURLs: (() -> [URL])?
    var onClick: ((Bool, Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var menuItemsProvider: (() -> [RowMenuItem])?
    var onDragEnded: ((Bool) -> Void)?
    var onDropTarget: ((Bool) -> Void)?
    /// Set on folders: files dropped on the row go into it.
    var onDropFiles: (([URL], Bool) -> Void)? {
        didSet {
            guard (onDropFiles == nil) != (oldValue == nil) else { return }
            if onDropFiles == nil { unregisterDraggedTypes() } else { registerForDraggedTypes([.fileURL]) }
        }
    }
    /// Full file name, shown in HoverTooltip after the mouse rests on the row for 1.5s.
    var hoverText: String?
    private var hoverTimer: Timer?

    private var mouseDownEvent: NSEvent?
    private var trackingArea: NSTrackingArea?

    // The host is a non-activating floating panel, so accept the very first click
    // even when the panel isn't key — otherwise the first click would be eaten.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Clicking a row makes the (becomesKeyOnlyIfNeeded) panel key without activating
    // the app, so the space bar reaches the Quick Look handler.
    override var needsPanelToBecomeKey: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
        hoverTimer?.invalidate()
        guard let text = hoverText, !text.isEmpty else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: HoverTooltip.delay, repeats: false) { [weak self] _ in
            guard let self = self, self.window?.isVisible == true else { return }
            HoverTooltip.shared.show(text, near: NSEvent.mouseLocation)
        }
    }
    override func mouseExited(with event: NSEvent) {
        onHover?(false)
        cancelHoverTooltip()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelHoverTooltip() }
        super.viewWillMove(toWindow: newWindow)
    }
    private func cancelHoverTooltip() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        HoverTooltip.shared.hide()
    }

    override func mouseDown(with event: NSEvent) {
        cancelHoverTooltip()
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        // Small threshold so a slightly-shaky click isn't read as a drag.
        guard (dx * dx + dy * dy) > 16 else { return }
        guard let urls = dragURLs?(), !urls.isEmpty else { mouseDownEvent = nil; return }
        mouseDownEvent = nil

        let origin = convert(down.locationInWindow, from: nil)
        var items: [NSDraggingItem] = []
        for (i, url) in urls.enumerated() {
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 32, height: 32)
            // Fan the icons out slightly so a multi-file drag reads as a stack.
            let frame = NSRect(x: origin.x - 16 + CGFloat(i) * 4,
                               y: origin.y - 16 - CGFloat(i) * 4,
                               width: 32, height: 32)
            item.setDraggingFrame(frame, contents: icon)
            items.append(item)
        }
        FileDrop.isOurDrag = true
        beginDraggingSession(with: items, event: down, source: self)
    }

    // MARK: Dropping on a folder

    private func dropURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDropTarget?(true)
        return draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { FileDrop.moves ? .move : .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { onDropTarget?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onDropTarget?(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = dropURLs(sender)
        guard !urls.isEmpty, let drop = onDropFiles else { return false }
        drop(urls, FileDrop.moves)
        return true
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownEvent != nil else { return }
        mouseDownEvent = nil
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            let flags = event.modifierFlags
            onClick?(flags.contains(.shift), flags.contains(.command))
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        FileDrop.isOurDrag = false
        onHover?(false)     // a drag swallows mouseExited
        onDragEnded?(operation != [])
    }

    // Right-click menu, built fresh from the current selection each time.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = menuItemsProvider?(), !items.isEmpty else { return nil }
        return buildMenu(items)
    }

    private func buildMenu(_ items: [RowMenuItem]) -> NSMenu {
        let menu = NSMenu()
        for it in items {
            guard let title = it.title else { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: title, action: #selector(handleMenu(_:)), keyEquivalent: "")
            mi.image = it.image
            mi.state = it.checked ? .on : .off
            if let children = it.children {
                mi.action = nil
                mi.submenu = buildMenu(children)
            } else {
                mi.target = self
                mi.representedObject = MenuActionBox(it.action)
            }
            menu.addItem(mi)
        }
        return menu
    }

    @objc private func handleMenu(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuActionBox)?.action?()
    }
}

// Wraps a closure so it can ride along in NSMenuItem.representedObject.
final class MenuActionBox {
    let action: (() -> Void)?
    init(_ action: (() -> Void)?) { self.action = action }
}

struct FileIconView: View {
    let url: URL
    var body: some View {
        Image(nsImage: IconCache.shared.icon(url))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 18, height: 18)
    }
}

// MARK: - Hover tooltip

/// Small floating label for the full file name. AppKit's own toolTip only appears in the
/// active app, and FolderTop is never active, so hovering a truncated name showed nothing.
final class HoverTooltip {
    static let shared = HoverTooltip()
    static let delay: TimeInterval = 1.5
    static let maxWidth: CGFloat = 560

    private let panel: NSPanel
    private let label: NSTextField

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .popUpMenu            // above the .floating FolderTop panel
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false

        label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.isSelectable = false

        let bg = NSVisualEffectView()
        bg.material = .toolTip
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.masksToBounds = true
        bg.addSubview(label)
        panel.contentView = bg
    }

    func show(_ text: String, near mouse: NSPoint) {
        label.stringValue = text
        label.preferredMaxLayoutWidth = Self.maxWidth
        let fit = label.sizeThatFits(NSSize(width: Self.maxWidth, height: .greatestFiniteMagnitude))
        let pad = NSSize(width: 8, height: 5)
        let size = NSSize(width: ceil(min(fit.width, Self.maxWidth)) + pad.width * 2,
                          height: ceil(fit.height) + pad.height * 2)
        label.frame = NSRect(x: pad.width, y: pad.height, width: size.width - pad.width * 2,
                             height: size.height - pad.height * 2)
        // Just below-right of the cursor, kept on the cursor's screen.
        var origin = NSPoint(x: mouse.x + 10, y: mouse.y - 22 - size.height)
        if let vf = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - size.width - 4)
            if origin.y < vf.minY + 4 { origin.y = mouse.y + 16 }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}

// MARK: - Panel size

/// The panel's size is remembered across launches (the user resizes it by dragging an edge).
enum PanelSize {
    static let key = "FolderTopPanelSize"
    static let defaultSize = NSSize(width: 960, height: 540)
    static let minSize = NSSize(width: 640, height: 360)

    static func load(_ d: UserDefaults = .standard) -> NSSize {
        if let raw = d.string(forKey: key) {
            let s = NSSizeFromString(raw)
            if s.width >= minSize.width && s.height >= minSize.height { return s }
        }
        return defaultSize
    }
    static func save(_ size: NSSize, _ d: UserDefaults = .standard) {
        d.set(NSStringFromSize(NSSize(width: size.width.rounded(), height: size.height.rounded())), forKey: key)
    }
    /// Shrink (never grow) to fit a screen's visible area, e.g. on the smaller laptop screen.
    static func fit(_ size: NSSize, in visible: NSRect) -> NSSize {
        NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }
}

// MARK: - App Window Delegate

class WindowDelegate: NSObject, NSWindowDelegate {
    var onFocusLost: (() -> Void)?
    /// Set while we resize the panel ourselves (placement/screen fit) so only the
    /// user's own resizes are remembered.
    var isProgrammaticResize = false

    func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticResize, let w = notification.object as? NSWindow else { return }
        PanelSize.save(w.frame.size)
    }
    
    func windowDidResignKey(_ notification: Notification) {
        PreviewController.shared.closeIfFocusLost()
        onFocusLost?()
    }
}

// MARK: - App Delegate & Launcher

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var window: FolderPanel?
    let windowDelegate = WindowDelegate()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var edgeTriggered = false
    private var dwellTimer: Timer?
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    private var shownByDrag = false
    private var isDraggingFiles: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != dragCountAtMouseDown && pb.types?.contains(.fileURL) == true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Create Status Item (Menu Bar Icon)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "FolderTop")
            button.action = #selector(statusItemClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        
        // Build Main Window
        createWindow()
        
        // Detect the mouse reaching the top-center edge of ANY screen via a global
        // event monitor (the same approach menu-bar tools like Ice use). This fires
        // regardless of which app is focused or whether it is fullscreen. A tracking
        // -area window cannot: a focused/fullscreen app (Chrome, Ghostty) starves the
        // background trigger window of mouseEntered events. Reading NSScreen live on
        // each move also makes multi-monitor and display changes self-correcting.
        startEdgeMonitor()

        // Hide dock icon
        NSApp.setActivationPolicy(.accessory)
    }
    
    func createWindow() {
        let window = FolderPanel(
            contentRect: NSRect(origin: .zero, size: PanelSize.load()),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Behave as a floating utility panel that never steals focus from the
        // foreground app or the menu bar. This is what lets menu-bar managers
        // like Ice keep revealing their hidden items while this panel is open:
        // hovering the menu bar no longer activates FolderShelf and interrupts Ice.
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true // only grabs key focus for the search field
        window.hidesOnDeactivate = false

        window.identifier = NSUserInterfaceItemIdentifier("FolderShelfWindow")
        // CRITICAL BUG FIX: Disable isMovableByWindowBackground so column dragging doesn't move the window!
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.level = .floating // Float above the active app; shown without activation
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        
        // Adaptive background that follows the system light/dark appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        
        // Hook focus lost callback to auto-hide
        windowDelegate.onFocusLost = { [weak self] in
            guard let self = self else { return }
            if self.window?.level != .floating {
                self.window?.orderOut(nil)
            }
        }
        window.delegate = windowDelegate
        
        window.contentView = PanelContent.make()
        
        // Align with the visible area of the primary screen (snugly under the status bar / menu bar)
        window.minSize = PanelSize.minSize
        if let screen = NSScreen.main {
            let visibleRect = screen.visibleFrame
            let size = PanelSize.fit(PanelSize.load(), in: visibleRect)
            let x = visibleRect.origin.x + (visibleRect.width - size.width) / 2
            let y = visibleRect.origin.y + visibleRect.height - size.height
            windowDelegate.isProgrammaticResize = true
            window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            windowDelegate.isProgrammaticResize = false
        }
        
        self.window = window
    }
    
    func startEdgeMonitor() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self = self else { return }
            switch event.type {
            case .leftMouseDown:
                self.dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            case .leftMouseDragged:
                // Files carried to the top edge open the panel too, so they can be dropped on
                // the shelf or into a folder. Moving a window there does not.
                if self.edgeTriggered || self.dwellTimer != nil || self.screenForTopCenter(at: NSEvent.mouseLocation) != nil {
                    if self.isDraggingFiles { self.checkTopEdge() }
                }
            case .leftMouseUp:
                if self.shownByDrag {
                    self.shownByDrag = false
                    hidePanelIfMouseLeft(after: 0.6)
                }
            default:
                self.checkTopEdge()
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.checkTopEdge()
            return event
        }
    }

    /// Returns the screen whose top-center hot zone currently contains `loc`, else nil.
    private func screenForTopCenter(at loc: NSPoint) -> NSScreen? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) else { return nil }
        let frame = screen.frame
        let topY = frame.origin.y + frame.height
        let centerX = frame.origin.x + frame.width / 2
        let atTop = loc.y >= topY - 4                 // within 4pt of the very top edge
        let inCenter = abs(loc.x - centerX) <= 130    // 260pt-wide hot zone at top center
        return (atTop && inCenter) ? screen : nil
    }

    private func checkTopEdge() {
        let loc = NSEvent.mouseLocation
        if screenForTopCenter(at: loc) != nil {
            // In the hot zone. Require a brief dwell so merely passing across the top
            // (e.g. on the way to the menu bar / Ice icons) does not pop the panel and
            // steal focus. Only fire if the cursor is STILL in the zone after the dwell.
            if !edgeTriggered && dwellTimer == nil {
                dwellTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: false) { [weak self] _ in
                    guard let self = self else { return }
                    self.dwellTimer = nil
                    if !self.edgeTriggered, let s = self.screenForTopCenter(at: NSEvent.mouseLocation) {
                        self.edgeTriggered = true
                        self.shownByDrag = NSEvent.pressedMouseButtons & 1 != 0
                        self.showWindowOnScreen(s)
                    }
                }
            }
        } else {
            // Left the hot zone: cancel a pending dwell, and re-arm once the cursor has
            // clearly dropped away from the top so the next dwell can trigger again.
            dwellTimer?.invalidate()
            dwellTimer = nil
            if let scr = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) {
                let topY = scr.frame.origin.y + scr.frame.height
                if loc.y < topY - 60 { edgeTriggered = false }
            }
        }
    }

    func showWindowOnScreen(_ screen: NSScreen) {
        guard let window = window else { return }

        // Keep the user's resized panel dimensions (the panel is .resizable);
        // only re-anchor it to the top-center of the target screen.
        // Use the remembered size, shrunk to fit if this screen is smaller.
        let visibleRect = screen.visibleFrame
        let size = PanelSize.fit(PanelSize.load(), in: visibleRect)
        let x = visibleRect.origin.x + (visibleRect.width - size.width) / 2
        let y = visibleRect.origin.y + visibleRect.height - size.height

        windowDelegate.isProgrammaticResize = true
        window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        windowDelegate.isProgrammaticResize = false
        window.level = .floating
        // Show the panel above the active app WITHOUT activating FolderShelf, so
        // the menu bar / Ice stay interactive and a fullscreen app is not kicked out.
        window.present()
        NotificationCenter.default.post(name: .folderTopPanelDidShow, object: nil)
    }
    
    @objc func statusItemClicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp, let item = statusItem else { return toggleWindow() }
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "打开面板", action: #selector(toggleWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 FolderTop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc func toggleWindow() {
        guard let window = window else { return }
        if window.isShown {
            window.orderOut(nil)
        } else {
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
                showWindowOnScreen(screen)
            }
        }
    }
}

@main
struct FolderShelfApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
