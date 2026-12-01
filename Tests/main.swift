// Unit tests for the pure logic in App.swift. Run: Tests/run_tests.sh
import AppKit
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("PASS \(msg)") } else { print("FAIL \(msg)"); failures += 1 }
}

// App.swift's @main entry is renamed at build time (see run_tests.sh); this is the process entry.
@_cdecl("main")
func testMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    // StorageInfo
    let gb: Int64 = 1_000_000_000
    let s = StorageInfo(name: "Macintosh HD", available: 182 * gb, total: 1000 * gb)
    check(s.summary == "Macintosh HD 剩 182 GB / 共 1 TB", "summary text: \(s.summary)")
    check(abs(s.usedFraction - 0.818) < 1e-9, "usedFraction 0.818")
    check(StorageInfo(name: "x", available: 0, total: 0).usedFraction == 0, "zero total -> 0")
    check(StorageInfo(name: "x", available: 5, total: 4).usedFraction == 0, "available>total clamps to 0")
    check(StorageInfo(name: "x", available: -5, total: 4).usedFraction == 1, "negative available clamps to 1")
    if let live = StorageInfo.load() {
        check(live.total > 0 && live.available >= 0 && live.available <= live.total, "live startup disk: \(live.summary)")
    } else {
        check(false, "StorageInfo.load() returned nil for /")
    }
    check(StorageInfo.load(at: URL(fileURLWithPath: "/definitely/not/here")) == nil, "missing path -> nil")

    // PreviewNav
    check(PreviewNav.step(from: 2, count: 5, forward: true) == 3, "step forward")
    check(PreviewNav.step(from: 2, count: 5, forward: false) == 1, "step back")
    check(PreviewNav.step(from: 4, count: 5, forward: true) == 4, "clamp at end")
    check(PreviewNav.step(from: 0, count: 5, forward: false) == 0, "clamp at start")
    check(PreviewNav.step(from: nil, count: 5, forward: true) == 0, "nil forward -> first")
    check(PreviewNav.step(from: nil, count: 5, forward: false) == 4, "nil back -> last")
    check(PreviewNav.step(from: nil, count: 0, forward: true) == 0, "empty list")
    check(PreviewNav.move(from: 5, count: 20, delta: 4) == 9, "grid down by 4 columns")
    check(PreviewNav.move(from: 2, count: 20, delta: -4) == 0, "grid up clamps at first")
    check(PreviewNav.move(from: 18, count: 20, delta: 4) == 19, "grid down clamps at last")
    check(PreviewNav.move(from: nil, count: 20, delta: 4) == 0, "no selection, down -> first")
    check(PreviewNav.move(from: nil, count: 20, delta: -1) == 19, "no selection, up -> last")
    check(PreviewNav.gridColumns(width: 480) == 5, "gridColumns 480pt -> 5")
    check(PreviewNav.gridColumns(width: 10) == 1, "gridColumns narrow -> 1")
    check(!PreviewNav.arrowsMoveFiles(previewVisible: false, focusInSidebarList: true), "sidebar focus, no preview -> arrows left to sidebar")
    check(PreviewNav.arrowsMoveFiles(previewVisible: false, focusInSidebarList: false), "file area focus -> arrows move files")
    check(PreviewNav.arrowsMoveFiles(previewVisible: true, focusInSidebarList: true), "preview open -> arrows step files")
    let table = NSTableView(), inner = NSView()
    table.addSubview(inner)
    check(PreviewNav.isInsideTable(inner), "view inside NSTableView detected")
    check(!PreviewNav.isInsideTable(NSView()), "plain view is not a table")
    check(!PreviewNav.isInsideTable(nil), "nil responder is not a table")

    // AppStore selection memory (isolated defaults suite, never the real app's prefs)
    let suite = "foldertop.tests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    let dl = FolderItem(path: "/tmp/dl", displayName: "Downloads")
    let cv = FolderItem(path: "/tmp/cv", displayName: "简历通稿")
    let study = Workspace(name: "学习 (Study)", folders: [dl, cv])
    let work = Workspace(name: "工作 (Work)", folders: [FolderItem(path: "/tmp/w", displayName: "w")])
    d.set(try! JSONEncoder().encode([work, study]), forKey: "FolderShelfWorkspaces")
    var st = AppStore(defaults: d)
    check(st.selectedWorkspaceID == study.id, "nothing remembered -> opens 学习 even if not first")
    check(st.selectedFolderID == dl.id, "nothing remembered -> first folder (Downloads)")
    st.selectedFolderID = cv.id
    st.selectWorkspace(work.id)
    check(st.selectedFolderID == work.folders[0].id, "switching workspace opens its first folder")
    st.selectWorkspace(study.id)
    check(st.selectedFolderID == cv.id, "switching back reopens last folder in that workspace")
    st.selectWorkspace(work.id)
    st = AppStore(defaults: d)
    check(st.selectedWorkspaceID == work.id, "relaunch reopens last workspace (tab click alone persisted)")
    st.selectWorkspace(study.id)
    st = AppStore(defaults: d)
    check(st.selectedFolderID == cv.id, "relaunch reopens last folder")
    d.set(UUID().uuidString, forKey: AppStore.selectedWorkspaceKey)
    st = AppStore(defaults: d)
    check(st.selectedWorkspaceID == study.id, "stale workspace id -> falls back to 学习")
    // Per-folder sort (st is in 学习 with Downloads + 简历通稿)
    d.set("dateCreated", forKey: "FolderShelfSortField")
    d.set(false, forKey: "FolderShelfSortAscending")
    let newest = FolderSort(field: .dateCreated, ascending: false)
    let byName = FolderSort(field: .name, ascending: true)
    st.selectedFolderID = cv.id
    check(st.currentSort == newest, "never-sorted folder uses the old global sort")
    st.currentSort = byName
    st.selectedFolderID = dl.id
    check(st.currentSort == newest, "sorting one folder leaves the others alone")
    st.currentSort.field = .size
    st.selectedFolderID = cv.id
    check(st.currentSort == byName, "switching back restores that folder's sort")
    check(d.string(forKey: "FolderShelfSortField") == "dateCreated", "old global sort is never overwritten")
    st = AppStore(defaults: d)
    st.selectedFolderID = cv.id
    check(st.currentSort == byName, "relaunch keeps folder sort")
    st.selectedFolderID = dl.id
    check(st.currentSort == FolderSort(field: .size, ascending: false), "relaunch keeps the other folder's sort")
    st.removeFolder(dl)
    st.addFolder(path: "/tmp/dl", displayName: "Downloads")
    check(st.currentSort.field == .size, "remove + re-add keeps folder sort")
    // Per-folder column widths
    let dl2 = st.selectedFolderID
    check(st.currentWidths == ColumnWidths(), "never-resized folder uses default widths")
    st.selectedFolderID = cv.id
    st.currentWidths = ColumnWidths(name: 600, type: 55)
    st.selectedFolderID = dl2
    check(st.currentWidths == ColumnWidths(), "resizing one folder leaves the others alone")
    st = AppStore(defaults: d)
    st.selectedFolderID = cv.id
    check(st.currentWidths == ColumnWidths(name: 600, type: 55), "relaunch keeps folder widths")
    check(st.currentSort == byName, "widths and sort don't overwrite each other")
    st.selectedFolderID = nil
    st.currentSort = byName
    check(st.currentSort == newest && st.folderSorts.count == 2, "no folder selected -> default, nothing stored")

    // PanelSize
    check(PanelSize.load(d) == PanelSize.defaultSize, "no saved size -> default \(PanelSize.defaultSize)")
    PanelSize.save(NSSize(width: 1200.4, height: 610.6), d)
    check(PanelSize.load(d) == NSSize(width: 1200, height: 611), "saved size round-trips (rounded)")
    PanelSize.save(NSSize(width: 100, height: 100), d)
    check(PanelSize.load(d) == PanelSize.defaultSize, "too-small saved size ignored")
    let laptop = NSRect(x: 0, y: 0, width: 1000, height: 500)
    check(PanelSize.fit(NSSize(width: 1200, height: 611), in: laptop) == NSSize(width: 1000, height: 500), "fit shrinks to small screen")
    check(PanelSize.fit(NSSize(width: 800, height: 400), in: laptop) == NSSize(width: 800, height: 400), "fit never grows")
    // Tag bar layout
    check(TagBar.fitting([50, 50, 50], in: 150) == 3, "all tags fit: no menu")
    check(TagBar.fitting([50, 50, 50], in: 149) == 2, "overflow keeps room for the menu")
    check(TagBar.fitting([50], in: -20) == 0, "no room: everything in the menu")
    let userTags = ["coffee chat", "598", "下载专用", "resume & CL", "Gray", "Offer-ms"].map(TagBar.itemWidth)
    check(TagBar.fitting(userTags, in: TagBar.room(detailWidth: 779, title: "Downloads")) == 6, "six real tags fit the default 960pt panel")

    // Mounts and locations
    st.select(workspace: study.id, folder: cv.id)
    check(st.allMounts.map { $0.path } == ["/tmp/cv", "/tmp/dl", "/tmp/w"], "allMounts: this workspace first, no duplicates: \(st.allMounts.map { $0.path })")
    check(st.mount(containing: URL(fileURLWithPath: "/tmp/w/sub"))?.workspace.id == work.id, "mount found in another workspace")
    check(st.mount(containing: URL(fileURLWithPath: "/tmp/cvx")) == nil, "sibling with same prefix is not inside")
    check(st.location(of: URL(fileURLWithPath: "/tmp/dl/a/b.txt")) == "Downloads › a", "location label")

    // Scratch folder for everything that touches disk
    let fm = FileManager.default
    let box = fm.temporaryDirectory.appendingPathComponent("foldertop-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
    try! fm.createDirectory(at: box, withIntermediateDirectories: true)
    func file(_ p: String, _ text: String = "x") -> URL {
        let u = box.appendingPathComponent(p)
        try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.data(using: .utf8)!.write(to: u)
        return u
    }
    func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

    // Tags (a URL caches its resource values, so ask through a fresh one)
    func again(_ u: URL) -> URL { URL(fileURLWithPath: u.path) }
    let tf = file("tags/t.txt")
    check(FileTags.read(tf).isEmpty, "no tags")
    let cc = FileTag(name: "coffee chat", color: 1), red = FileTag(name: "下载专用", color: 6)
    try! FileTags.write([cc, red], to: tf)
    check(FileTags.read(tf) == [cc, red], "tags keep names and colours")
    check((try! tf.resourceValues(forKeys: [.tagNamesKey])).tagNames == ["coffee chat", "下载专用"], "system reads the same tags")
    try! FileTags.write([cc], to: tf)
    check((try! again(tf).resourceValues(forKeys: [.labelNumberKey])).labelNumber == 1, "legacy label follows the last colour")
    try! FileTags.write([], to: tf)
    check((try! again(tf).resourceValues(forKeys: [.tagNamesKey])).tagNames ?? [] == [], "tags removed for the system too")
    check(((try! again(tf).resourceValues(forKeys: [.labelNumberKey])).labelNumber ?? 0) == 0, "no leftover label")
    check(LocalFile(url: tf).tags.isEmpty, "LocalFile carries tags")
    let known = ["下载专用": 6, "598": 5, "Offer-ms": 2, "resume & CL": 4, "coffee chat": 1]
    let favs = ["", "下载专用", "598", "Offer-ms", "resume & CL", "540", "coffee chat"]
    check(FileTags.inferColors(favs, known: known) == ["540": 3], "only colour left between neighbours: purple")
    check(FileTags.inferColors(["a", "b"], known: [:]).isEmpty, "unknown colours are not guessed")
    check(FileTags.menuTags(favorites: favs, known: known).first == red, "menu starts with Finder's favourites")
    FileTags.learn([FileTag(name: "n", color: 0)], d); FileTags.learn([FileTag(name: "n", color: 3)], d); FileTags.learn([FileTag(name: "n", color: 0)], d)
    check(FileTags.known(d)["n"] == 3, "a learned colour is not lost")

    // Index
    _ = file("ix/Downloads/Report Final.pdf"); _ = file("ix/Downloads/sub/my report.txt"); _ = file("ix/Downloads/亚马逊 BI 求职.txt")
    _ = file("ix/Downloads/node_modules/report.js"); _ = file("ix/Downloads/.hidden/report.txt"); _ = file("ix/Downloads/X.app/report"); _ = file("ix/other/cafe\u{301}.txt")
    let r1 = box.appendingPathComponent("ix/Downloads").path, r2 = box.appendingPathComponent("ix/other").path
    check(FileIndex.distinctRoots([r1, r1 + "/sub", r2, r1]) == [r1, r2], "nested and repeated roots collapse")
    check(FileIndex.distinctRoots([r1, r1 + "/node_modules/x"]).count == 2, "a root inside a skipped folder stays")
    let ix = FileIndex(roots: [r1, r2]); var steps = 0
    ix.build(step: 1, progress: { steps += 1 })
    check(steps > 1, "partial results while indexing")
    check(ix.search("REPORT").map { ($0.path as NSString).lastPathComponent } == ["Report Final.pdf", "my report.txt"], "case-insensitive, prefix first, skipped folders left out")
    check(ix.search("bi 亚马逊").count == 1, "every word must match, any order")
    check(ix.search("bi 亚马逊").first?.path == r1 + "/亚马逊 BI 求职.txt", "full path rebuilt")
    check(ix.search("caf\u{e9}").count == 1, "composed query finds decomposed name")
    check(ix.search("sub").first?.isDirectory == true, "folders are found")
    check(ix.search("   ").isEmpty && ix.search("zzz").isEmpty, "empty and missing queries")

    // Operations + undo (done callbacks land on the main queue)
    let ops = FileOps()
    func wait(_ body: (@escaping () -> Void) -> Void) {
        var done = false
        body { done = true }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    let a = file("ops/a.txt", "A"), dirB = box.appendingPathComponent("ops/B")
    check(ops.newFolder(named: "B", in: box.appendingPathComponent("ops")) != nil && exists(dirB), "new folder")
    let bTxt = ops.rename(a, to: "b.txt")!
    check(exists(bTxt) && !exists(a), "rename")
    _ = file("ops/B/b.txt", "other")
    wait { ops.move([bTxt], to: dirB, done: $0) }
    check(exists(dirB.appendingPathComponent("b_副本.txt")) && !exists(bTxt), "move never overwrites")
    check((try? String(contentsOf: dirB.appendingPathComponent("b.txt"), encoding: .utf8)) == "other", "existing file untouched")
    ops.undo()
    check(exists(bTxt), "undo move")
    ops.undo()
    check(exists(a) && !exists(bTxt), "undo rename")
    ops.trash([a])
    check(!exists(a), "trash")
    ops.undo()
    check((try? String(contentsOf: a, encoding: .utf8)) == "A", "undo trash brings the file back")
    ops.trash([a]); _ = file("ops/a.txt", "new one"); ops.undo()
    check((try? String(contentsOf: a, encoding: .utf8)) == "new one" && exists(box.appendingPathComponent("ops/a_副本.txt")), "undo trash does not overwrite a newer file")
    wait { ops.copy([a], to: dirB, done: $0) }
    check(exists(dirB.appendingPathComponent("a.txt")) && exists(a), "copy")
    ops.undo()
    check(!exists(dirB.appendingPathComponent("a.txt")) && exists(a), "undo copy")
    check(FileOps.uniqueURL("noext", in: dirB).lastPathComponent == "noext", "free name kept")
    var zipped: URL?
    wait { done in ops.zip([a, dirB]) { zipped = $0; done() } }
    check(zipped?.lastPathComponent == "归档.zip" && zipped.map(exists) == true, "zip several")
    wait { done in ops.zip([dirB]) { zipped = $0; done() } }
    check(zipped?.lastPathComponent == "B.zip", "zip one")
    ops.undo()
    check(zipped.map(exists) == false, "undo zip")
    ops.toggleTag(red, on: [a]); ops.toggleTag(cc, on: [a, dirB])
    check(FileTags.read(a) == [red, cc] && FileTags.read(dirB) == [cc], "tag several")
    ops.toggleTag(cc, on: [a, dirB])
    check(FileTags.read(a) == [red] && FileTags.read(dirB).isEmpty, "second toggle removes")
    ops.undo()
    check(FileTags.read(a) == [red, cc] && FileTags.read(dirB) == [cc], "undo tags")
    check(ops.rename(a, to: "B") == nil && exists(a) && exists(dirB), "rename onto an existing name is refused")
    check(tagCounts([LocalFile(url: a), LocalFile(url: dirB)]).first?.tag == cc, "filter dots: most used first")

    // Shelf
    let shelf = Shelf(defaults: d)
    shelf.add([a, dirB, a])
    check(shelf.items == [a, dirB], "shelf has no duplicates")
    check(Shelf(defaults: d).items.map { $0.path } == [a.path, dirB.path], "shelf survives relaunch")
    shelf.remove([dirB]); check(exists(dirB) && shelf.items == [a], "taking off the shelf leaves the file")
    shelf.add([box.appendingPathComponent("gone")]); shelf.prune()
    check(shelf.items == [a], "vanished files drop off")
    try? fm.trashItem(at: box, resultingItemURL: nil)
    d.removePersistentDomain(forName: suite)

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    return failures == 0 ? 0 : 1

}
