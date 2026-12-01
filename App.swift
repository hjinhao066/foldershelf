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
}

/// True while the 添加本地文件夹 open panel is up: the panel must not auto-hide when the
/// mouse moves onto the dialog.
var isAddFolderDialogOpen = false

func isMouseInsideWindow() -> Bool {
    guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }),
          window.isVisible else { return false }
    return NSMouseInRect(NSEvent.mouseLocation, window.frame, false)
}

extension Notification.Name {
    /// Posted each time the panel is popped up; the storage bar refreshes on it (no polling).
    static let folderTopPanelDidShow = Notification.Name("FolderTopPanelDidShow")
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
            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
                Text(info.summary)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    GeometryReader { geo in
                        Capsule()
                            .fill(info.usedFraction >= 0.9 ? Color.orange : Color.accentColor)
                            .frame(width: geo.size.width * CGFloat(info.usedFraction))
                    }
                }
                .frame(height: 4)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            // Refresh only when the panel pops up, never on a timer.
            .onReceive(NotificationCenter.default.publisher(for: .folderTopPanelDidShow)) { _ in
                storage = StorageInfo.load()
            }
        }
    }
}

// MARK: - Quick Look (space bar)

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

    /// Columns of the adaptive icon grid (min item width 75, spacing 12, padding 16 each side).
    static func gridColumns(width: CGFloat) -> Int {
        max(1, Int((width - 32 + 12) / (75 + 12)))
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

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        HoverTooltip.shared.hide()
        // The extra async pass covers a close the Quick Look panel ignores mid-hide.
        PreviewController.shared.close()
        DispatchQueue.main.async { PreviewController.shared.close() }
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
    static let sidebarNS = ns(0xF6F7FA, 0x181B21)
    static let contentNS = ns(0xFFFFFF, 0x1F232B)
    static let chrome = Color(nsColor: chromeNS)
    static let sidebar = Color(nsColor: sidebarNS)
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
    
    func removeWorkspace(_ ws: Workspace) {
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
    
    func removeFolder(_ folder: FolderItem) {
        guard let index = workspaces.firstIndex(where: { $0.id == selectedWorkspaceID }) else { return }
        workspaces[index].folders.removeAll(where: { $0.id == folder.id })
        if selectedFolderID == folder.id {
            selectedFolderID = workspaces[index].folders.first?.id
        }
        save()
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
    @State private var showAddWorkspaceSheet = false
    @State private var newWorkspaceName = ""
    @State private var isPinned = false
    
    var body: some View {
        VStack(spacing: 0) {
            // Top Workspace Menu Bar (Horizontal,一字排开, 贴紧顶端)
            HStack(spacing: 12) {
                // Workspace Label
                HStack(spacing: 6) {
                    Image(systemName: "briefcase.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 13))
                    Text("工作区:")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Theme.textSecondary)
                }
                
                // Horizontal Workspace tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.workspaces) { ws in
                            WorkspaceTabView(name: ws.name,
                                             isSelected: store.selectedWorkspaceID == ws.id) {
                                store.selectWorkspace(ws.id)
                            }
                            .contextMenu {
                                if store.workspaces.count > 1 {
                                    Button("删除工作区", role: .destructive) {
                                        store.removeWorkspace(ws)
                                    }
                                }
                            }
                        }
                    }
                }

                // Add Workspace Button
                Button(action: { showAddWorkspaceSheet = true }) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .iconHover()
                .help("新建工作区")
                
                Spacer()
                
                // Pin toggle button
                Button(action: {
                    isPinned.toggle()
                    // Pin only governs auto-hide (see .onHover below); the panel always
                    // floats so it never slips behind the active app when unpinned.
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }) {
                        window.level = .floating
                    }
                }) {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .foregroundColor(isPinned ? .orange : .secondary)
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .iconHover()
                .help(isPinned ? "窗口置顶已开启" : "开启窗口置顶")

                // Close button
                Button(action: {
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }) {
                        window.orderOut(nil)
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Theme.textSecondary)
                        .font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .iconHover()
            }
            .padding(.top, 4) // Snug against absolute top of the screen
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .background(WindowDragHandler())
            
            HairlineH()
            
            // Bottom Content
            HStack(spacing: 0) {
                // Left Sidebar (Folders list)
                SidebarView(store: store)
                    .frame(width: 180)
                    .background(Theme.sidebar)
                
                HairlineV()
                
                // Right Detail (File Browser)
                DetailView(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HairlineH()
            StorageBarView()
        }
        .background(Theme.chrome)
        .onHover { isHovering in
            // Hide automatically when the mouse exits the window, unless pinned
            if !isHovering && !isPinned && !isAddFolderDialogOpen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    if !isMouseInsideWindow() && !isAddFolderDialogOpen {
                        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "FolderShelfWindow" }) {
                            window.orderOut(nil)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showAddWorkspaceSheet) {
            VStack(spacing: 16) {
                Text("新建工作区 (Workspace)")
                    .font(.headline)
                TextField("工作区名称", text: $newWorkspaceName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("取消") {
                        showAddWorkspaceSheet = false
                    }
                    Button("创建") {
                        if !newWorkspaceName.isEmpty {
                            store.addWorkspace(name: newWorkspaceName)
                            newWorkspaceName = ""
                        }
                        showAddWorkspaceSheet = false
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    // System accent instead of hardcoded blue, so it matches
                    // the user's macOS accent color setting.
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(6)
                }
            }
            .padding()
            .frame(width: 260, height: 140)
        }
    }
}

// MARK: - Workspace Tab

struct WorkspaceTabView: View {
    let name: String
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Text(name)
            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            .foregroundColor(isSelected ? .white : Theme.textSecondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? Color.accentColor
                          : (isHovering ? Color.primary.opacity(0.12) : Color.primary.opacity(0.06)))
            )
            .contentShape(Capsule(style: .continuous))
            .animation(.easeOut(duration: 0.15), value: isHovering)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: onSelect)
    }
}

// MARK: - Sidebar View

struct SidebarFolderRow: View {
    let folder: FolderItem
    let isSelected: Bool
    let onRemove: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "folder.fill")
                .foregroundColor(isSelected ? .white : Theme.folderBlue)
                .font(.system(size: 13))
            Text(folder.displayName)
                .foregroundColor(isSelected ? .white : Theme.textPrimary)
                .fontWeight(isSelected ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 13))
            Spacer()

            // Reveal the remove button only on hover — calmer rows, and no
            // accidental clicks while scanning the list.
            if isHovering {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundColor(Theme.textSecondary)
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("移除该挂载目录")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        // Own selection fill: the native sidebar highlight turns grey whenever the
        // panel is not key, which is nearly always for this non-activating panel.
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor
                                 : (isHovering ? Color.primary.opacity(0.08) : Color.clear))
        )
        .padding(.horizontal, -12)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

struct SidebarView: View {
    @ObservedObject var store: AppStore
    @State private var isAddHovering = false

    var body: some View {
        VStack(spacing: 8) {
            Text("挂载目录")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            
            // Bind selection to the store so a single click selects a folder.
            // The List's own selection handling does NOT swallow the row-reorder
            // drag the way a manual .onTapGesture on the row content did, which is
            // what previously blocked .onMove from ever starting a drag.
            List(selection: $store.selectedFolderID) {
                if let folders = store.selectedWorkspace?.folders, !folders.isEmpty {
                    ForEach(folders) { folder in
                        SidebarFolderRow(folder: folder, isSelected: store.selectedFolderID == folder.id) { store.removeFolder(folder) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                        // Native sidebar selection now draws the highlight; keep the
                        // row background clear so we don't double-paint the selection.
                        .listRowBackground(Color.clear)
                        .tag(folder.id)
                    }
                    .onMove(perform: store.reorderFolders)
                } else {
                    Text("暂无挂载文件夹")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 6)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
            .hideListBackground()
            
            Spacer()

            // Add Folder Button
            Button(action: addFolderDialog) {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                    Text("添加本地文件夹")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isAddHovering ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .animation(.easeOut(duration: 0.12), value: isAddHovering)
            .onHover { isAddHovering = $0 }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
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
    // Multi-selection: cmd-click toggles a row, shift-click selects a range from
    // the anchor, a plain click selects just one. Anchor is the last plain/cmd click.
    @State private var selectedFileIDs: Set<URL> = []
    @State private var selectionAnchorID: URL? = nil
    // Set by keyboard navigation so the list/grid scrolls the new selection into view.
    @State private var scrollTarget: URL? = nil
    @State private var gridColumnCount = 1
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
        return files.sorted { (f1, f2) -> Bool in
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
    
    var filteredFiles: [LocalFile] {
        let sorted = sortedFiles
        if searchText.isEmpty {
            return sorted
        } else {
            return sorted.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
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
                    HStack(spacing: 6) {
                        Button(action: {
                            if !atRoot {
                                currentURL = current.deletingLastPathComponent()
                                refreshFiles()
                            }
                        }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(!atRoot ? Theme.textPrimary : Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .iconHover()
                        .disabled(atRoot)
                        .help("返回上一级")
                        
                        Text(current.lastPathComponent)
                            .font(.system(size: 14, weight: .bold))
                        
                        Button(action: {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: current.path)
                        }) {
                            Image(systemName: "arrow.right.macwindow")
                                .foregroundColor(Theme.textSecondary)
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .iconHover()
                        .help("在访达中打开当前目录")
                    }
                } else {
                    Text("文件浏览器")
                        .font(.system(size: 13, weight: .bold))
                }
                
                Spacer()
                
                // View Mode Toggle
                if store.selectedFolder != nil {
                    Picker("", selection: $viewMode) {
                        Image(systemName: "list.bullet").tag(ViewMode.list)
                        Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 65)
                    .font(.system(size: 11))
                    .padding(.trailing, 4)
                }
                
                // Search Bar
                if store.selectedFolder != nil {
                    TextField("搜索当前目录...", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                        .font(.system(size: 11))
                }
            }
            .padding(.top, 10)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            
            Divider()
            
            // Files browser area
            if let folder = store.selectedFolder {
                if viewMode == .list {
                    listTableView(folder: folder)
                } else if filteredFiles.isEmpty {
                    emptyFilesView(folder: folder)
                } else {
                    gridFilesView(folder: folder)
                }
            } else {
                VStack {
                    Spacer()
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 40))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.bottom, 8)
                    Text("请在左侧选择或添加一个“挂载目录”")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.content)
        .onChange(of: store.selectedFolderID) { _ in
            currentURL = store.selectedFolder?.url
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
            refreshFiles()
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
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(Theme.textSecondary)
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
                            Text(searchText.isEmpty ? "当前文件夹为空，或无法访问" : "没有找到匹配的文件")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 40)
                        } else {
                            ForEach(filteredFiles) { file in
                                FileRowView(
                                    file: file,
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
                                    menuItems: { menuItems(for: file) }
                                )
                            }
                        }
                    } header: {
                        listHeader(nameW: nameW)
                    }
                }
                .frame(width: totalW, alignment: .leading)
                .padding(.vertical, 4)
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
            Image(systemName: "folder.badge.minus")
                .font(.system(size: 36))
                .foregroundColor(Theme.textSecondary)
                .padding(.bottom, 8)
            Text(searchText.isEmpty ? "当前文件夹为空，或无法访问" : "没有找到匹配的文件")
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 75), spacing: 12)], spacing: 16) {
                ForEach(filteredFiles) { file in
                    FileCardView(
                        file: file,
                        isSelected: selectedFileIDs.contains(file.id),
                        onClick: { shift, cmd in selectFile(file, shift: shift, command: cmd) },
                        onDoubleClick: { handleFileDoubleTap(file: file) },
                        dragURLs: { dragURLs(for: file) },
                        menuItems: { menuItems(for: file) }
                    )
                }
            }
            .padding(16)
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
        
        let fm = FileManager.default
        do {
            let urls = try fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey, .localizedNameKey], options: [.skipsHiddenFiles])
            files = urls.map { LocalFile(url: $0) }
        } catch {
            print("Failed to read directory \(folderURL.path): \(error)")
            files = []
        }
    }
    
    func handleFileDoubleTap(file: LocalFile) {
        if file.isDirectory {
            currentURL = file.url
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
        if selectedFileIDs.contains(file.id) && selectedFileIDs.count > 1 {
            let targets = filteredFiles.filter { selectedFileIDs.contains($0.id) }
            return [
                RowMenuItem(title: "在访达中显示（\(targets.count) 项）") {
                    NSWorkspace.shared.activateFileViewerSelecting(targets.map { $0.url })
                },
                RowMenuItem(title: "拷贝（\(targets.count) 项）") { copyToPasteboard(targets) },
                .separator,
                RowMenuItem(title: "移到废纸篓（\(targets.count) 项）") { trashFiles(targets) },
            ]
        } else {
            return [
                RowMenuItem(title: "打开") { handleFileDoubleTap(file: file) },
                RowMenuItem(title: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) },
                .separator,
                RowMenuItem(title: "重命名…") { renameFile(file) },
                RowMenuItem(title: "拷贝") { copyToPasteboard([file]) },
                .separator,
                RowMenuItem(title: "移到废纸篓") { trashFiles([file]) },
            ]
        }
    }

    func renameFile(_ file: LocalFile) {
        let alert = NSAlert()
        alert.messageText = "重命名"
        alert.informativeText = "为“\(file.name)”输入新名称："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = file.url.lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newName.isEmpty, newName != file.url.lastPathComponent else { return }
            let dest = file.url.deletingLastPathComponent().appendingPathComponent(newName)
            do {
                try FileManager.default.moveItem(at: file.url, to: dest)
                refreshFiles()
            } catch {
                NSSound.beep()
                print("Rename failed: \(error)")
            }
        }
    }

    func copyToPasteboard(_ files: [LocalFile]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(files.map { $0.url as NSURL })
    }

    func trashFiles(_ files: [LocalFile]) {
        for file in files {
            do {
                try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
                selectedFileIDs.remove(file.id)
                if selectionAnchorID == file.id { selectionAnchorID = nil }
            } catch {
                NSSound.beep()
                print("Trash failed: \(error)")
            }
        }
        refreshFiles()
    }
    
    func handleDrop(providers: [NSItemProvider], destFolder: FolderItem) -> Bool {
        let destURL = currentURL ?? destFolder.url
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                if let sourceURL = url {
                    let dest = destURL.appendingPathComponent(sourceURL.lastPathComponent)
                    DispatchQueue.main.async {
                        do {
                            try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
                            
                            if FileManager.default.fileExists(atPath: dest.path) {
                                let ext = sourceURL.pathExtension
                                let base = sourceURL.deletingPathExtension().lastPathComponent
                                // No trailing dot for extension-less files/folders.
                                let newName = ext.isEmpty ? "\(base)_副本" : "\(base)_副本.\(ext)"
                                let newDest = destURL.appendingPathComponent(newName)
                                try FileManager.default.copyItem(at: sourceURL, to: newDest)
                            } else {
                                try FileManager.default.copyItem(at: sourceURL, to: dest)
                            }
                            refreshFiles()
                        } catch {
                            print("File drop copy error: \(error)")
                        }
                    }
                }
            }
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

// MARK: - File Row View (List mode)

struct FileRowView: View {
    let file: LocalFile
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

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            // Name Column (fixed width; widen it via the header divider and scroll
            // horizontally to reach the rest — full name shows on hover via .help).
            HStack(spacing: 8) {
                FileIconView(url: file.url)
                Text(file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textPrimary)
                    .help(file.name)
                Spacer(minLength: 0)
            }
            .frame(width: nameWidth, alignment: .leading)
            Spacer().frame(width: 15)

            // Optional columns, rendered in the same order as the header.
            ForEach(columns) { col in
                columnCell(col)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .frame(width: columnWidth(col), alignment: .leading)
                Spacer().frame(width: 15)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.32)
                                 : (isHovering ? Color.primary.opacity(0.07) : Color.clear))
        )
        .animation(.easeOut(duration: 0.12), value: isHovering)
        // AppKit-backed interaction surface: click selection (with modifiers),
        // double-click to open, hover highlight, right-click menu, and a real
        // multi-item drag session so a whole selection drags out together.
        .overlay(
            RowInteractionView(
                toolTip: file.name,
                dragURLs: dragURLs,
                onClick: onClick,
                onDoubleClick: onDoubleClick,
                onHover: { isHovering = $0 },
                menuItems: menuItems
            )
        )
    }

    @ViewBuilder
    private func columnCell(_ col: FileColumn) -> some View {
        switch col {
        case .type:         Text(file.typeDescription)
        case .dateModified: Text(fileDateString(file.dateModified))
        case .dateCreated:  Text(fileDateString(file.dateCreated))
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

    func fileSizeString(_ size: Int64) -> String {
        if size == 0 { return "--" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }
    
    func fileDateString(_ date: Date) -> String {
        if date == Date.distantPast { return "--" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - File Card View (Grid mode)

struct FileCardView: View {
    let file: LocalFile
    let isSelected: Bool
    let onClick: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let dragURLs: () -> [URL]
    let menuItems: () -> [RowMenuItem]
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 40, height: 40)
            
            Text(file.name)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .font(.system(size: 11))
                .foregroundColor(Theme.textPrimary)
                .frame(height: 32, alignment: .top)
        }
        .frame(width: 75, height: 90)
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.28)
                                 : (isHovering ? Color.primary.opacity(0.07) : Color.clear))
        )
        // A hairline accent ring makes the selected card readable even when
        // the fill blends into the dark background.
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .overlay(
            RowInteractionView(
                toolTip: file.name,
                dragURLs: dragURLs,
                onClick: onClick,
                onDoubleClick: onDoubleClick,
                onHover: { isHovering = $0 },
                menuItems: menuItems
            )
        )
    }
}

// MARK: - Row Interaction (AppKit drag/click/menu surface)

// A context-menu entry expressed as plain data; `title == nil` means a separator.
struct RowMenuItem {
    let title: String?
    let action: (() -> Void)?
    init(title: String?, action: (() -> Void)?) {
        self.title = title
        self.action = action
    }
    init(title: String, _ action: @escaping () -> Void) {
        self.title = title
        self.action = action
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
    }
}

final class RowInteractionNSView: NSView, NSDraggingSource {
    var dragURLs: (() -> [URL])?
    var onClick: ((Bool, Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var menuItemsProvider: (() -> [RowMenuItem])?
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
        beginDraggingSession(with: items, event: down, source: self)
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

    // Right-click menu, built fresh from the current selection each time.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = menuItemsProvider?(), !items.isEmpty else { return nil }
        let menu = NSMenu()
        for it in items {
            if it.title == nil {
                menu.addItem(.separator())
            } else {
                let mi = NSMenuItem(title: it.title!, action: #selector(handleMenu(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = MenuActionBox(it.action)
                menu.addItem(mi)
            }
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
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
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
    static let minSize = NSSize(width: 560, height: 360)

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
    var window: NSWindow?
    let windowDelegate = WindowDelegate()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var edgeTriggered = false
    private var dwellTimer: Timer?
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Create Status Item (Menu Bar Icon)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "folder.fill.badge.gearshape", accessibilityDescription: "FolderTop")
            button.action = #selector(toggleWindow)
            button.target = self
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
        window.backgroundColor = Theme.chromeNS
        window.isOpaque = true
        window.hasShadow = true
        
        // Hook focus lost callback to auto-hide
        windowDelegate.onFocusLost = { [weak self] in
            guard let self = self else { return }
            if self.window?.level != .floating {
                self.window?.orderOut(nil)
            }
        }
        window.delegate = windowDelegate
        
        let hostingView = NSHostingView(rootView: MainView())
        window.contentView = hostingView
        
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
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.checkTopEdge()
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
        window.orderFrontRegardless()
        NotificationCenter.default.post(name: .folderTopPanelDidShow, object: nil)
    }
    
    @objc func toggleWindow() {
        guard let window = window else { return }
        if window.isVisible {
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
