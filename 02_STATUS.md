# Project Status

Last Updated: 2026-12-01

## Current State

- 2026-12-05 (r18)：**搜索框粘贴完整路径直接跳到文件**。粘贴（一次进来≥2个字符）的 `/绝对路径`、`~/…`、`file://…` 若存在：文件→打开所在文件夹并选中滚到它，文件夹→直接打开；不在任何挂载目录下的交给访达定位。手打的路径按回车才跳（免得打到 `/Users` 就提前跳走）；路径不存在时空状态提示「找不到这个路径」。支持首尾引号、空白、终端拖入的 `\ ` 转义。逻辑在 `Features.swift` 的 `PathJump`，接线在 `DetailView.jumpToPath`。另：本机 Command Line Tools 缺 SwiftUI 宏插件导致 swiftc 编不过，`build.sh` 改为装了 Xcode 时自动用 Xcode 工具链。单测全过、已装到 /Applications；真机粘贴待用户确认。回滚：`~/reports/foldertop-20261205/backup/FolderTop.app`。
- 2026-12-01 (r17, v0.4.0)：**整体换新：毛玻璃面板、弹出动效、缩略图、拖放整理、路径栏、应用图标**。新文件 `Polish.swift`、`AppIcon.icns`、`Tools/make_icon.swift`。① 面板=透明窗+`GlassView`(behind-window，只圆底角)，内容区为圆角卡片；`FolderPanel.present()/orderOut()` 带动画，隐藏中 `isShown=false`，再次弹出会取消隐藏。② 玻璃底色不透明度 0.64：浅色叠纯黑背景实测底色 (207,208,211)，次要文字约 5:1。③ 缩略图跳过 `SF_DATALESS`（不触发云盘下载）和纯文本。④ `VisibleRows` 缓存排序结果，Downloads 2000+ 文件点选由约 88ms 降到约 10ms。⑤ 内部拖动=移动，外部拖入或 ⌥=拷贝；移除挂载/删除工作区可撤销。⑥ 最小宽度 560→640（标题栏放不下）。⑦ 面板和内容卡片不能用 `.clipShape`：会让不在滚动区里的 onDrop（暂存架）收不到真拖放，改用圆角底色；真鼠标复测暂存架、文件夹行、侧栏均能接住。回滚：`~/reports/foldertop-20261130/backup-r16/`（含 app 和 defaults）。
- 2026-11-30 (r16)：**标签色点下直接写名字**（点在上、名在下，标题栏高度不变），悬停提示瞬间出并带数量；放不下的收进标签菜单，标题优先于搜索框。回滚：`~/reports/foldertop-20261130/backup-r15/`。
- 2026-11-30 (r15, v0.3.0)：**访达标签、跨目录搜索、右键扩展、撤销、暂存架**。逻辑在新文件 `Features.swift`，界面在 `App.swift`；用 `./build.sh` 构建。① 标签直接读写 xattr（系统 tagNames 接口会把颜色清零）并同步 FinderInfo 旧标签位。② 索引 `FileIndex`：单块字节缓冲，85 万文件约 51 MB、首建 7 秒，边建边出结果，面板收起 5 分钟后释放；不触发云盘下载。③ `FileOps` 统一文件操作和撤销，不覆盖同名。④ 改名/新建改用面板内输入框，不再用 NSAlert（会激活应用）。⑤ 定时刷新改到后台线程，面板隐藏时不跑。⑥ 在自己目录里误拖不再生成副本；“在访达中打开”图标原来用了不存在的符号，已换。未自动模拟：真实鼠标拖拽（拖到顶部弹面板、拖进拖出暂存架）。回滚：`~/reports/foldertop-20261130/backup-r14/`。
- 2026-11-30 (r14)：**每个挂载目录各记各的排序和列宽**。原来排序全局一份，列宽只在内存里（重启就丢）。现按目录路径存 `FolderShelfSortByFolder` / `FolderShelfColumnWidthsByFolder`（同一文件夹挂在多个工作区共用一份，子文件夹跟随挂载目录）；没设过的目录沿用旧全局排序（只读不再写）。单测 52 条过；屏幕外界面实测：点表头排序→切换→切回→重开、列宽设置→切换→切回→重开均正确，真实鼠标拖分隔线的手势未能自动模拟（该控件代码未改）。回滚：`~/reports/foldertop-20261130/backup/`。
- 2026-11-23 (r13)：**撤回 r12 的激活**。用户实测 r12 仍闪：台前调度下每多一次激活（FolderTop 自己、Obsidian Opener 小程序）都会把当前舞台挤到右侧条。真正修法在打开方：Obsidian Opener 改为 LSUIElement（永不上前台），Obsidian 插件 opener-tabs 1.0.3 收到文件后自己把窗口拉到最前。FolderTop 回到普通 `NSWorkspace.open`。回滚同 r12 备份。
- 2026-11-23 (r12)：**双击文件后打开它的应用到前台**。FolderTop 是从不激活的 nonactivating 面板，macOS 14+ 只有前台应用能把焦点交出去，原来 `NSWorkspace.open` 只把文件送过去、目标应用留在后台（台前调度下只在右侧条里闪一下；冷启动那次因为是新启动才到前台）。改为 `openBringingToFront`：双击那一刻 `NSApp.activate()`（同 r10 添加文件夹的做法），`yieldActivation` 给打开该文件的应用，再用 `activates=true` 打开。脚本侧 Obsidian Opener 也会再 `open -a Obsidian`。单测全过、已装到 /Applications；真鼠标双击待用户确认。回滚：`~/reports/foldertop-20261123/backup/FolderTop.app`。
- 2026-11-21 (r11)：**悬停 1.5 秒显示完整文件名 + 面板加宽并记住尺寸 + 去掉短列表顶部空白**。① 系统 toolTip 只在激活的应用里出现，FolderTop 永不激活所以悬停没反应；新增 `HoverTooltip`（自绘浮层，level=.popUpMenu，不吃鼠标），列表行和网格卡片悬停 1.5 秒出完整名，移开/点击/面板收起即消失。② 默认尺寸 660×440 → 960×540；拖边改大小后存 `FolderTopPanelSize`，下次照用；换到小屏只缩不放（`PanelSize.fit`），程序自己调尺寸不覆盖记录。③ 列表是横竖双向 ScrollView，内容不满一屏时 SwiftUI 会垂直居中，文件少的文件夹顶上空一大块；内容加 `minHeight: 视口高, alignment: .topLeading` 贴顶。离屏测量：400pt 视口里内容顶部 修复前 180 → 修复后 0。实机确认 960×540 五列全显示。悬停浮层未做真鼠标实测（用户正在用电脑）。单测 +5（PanelSize）。回滚：`~/reports/foldertop-20261121/backup/FolderTop-r10`。
- 2026-11-21 (r10)：**记住上次位置 + 添加文件夹一次就弹**。① 工作区/挂载目录选择改为一变就存盘（`selectedWorkspaceID/selectedFolderID` didSet），每个工作区记住上次打开的目录（`FolderShelfLastFolderByWorkspace`）；没有记录时默认进「学习」第一个目录（Downloads）。原来只有加/删时才存，所以一直卡在很久前加文件夹时的「工作」。② 「添加本地文件夹」第一下不出：FolderTop 是从不激活的 accessory 应用，NSOpenPanel 弹在前台应用和 .floating 面板后面，鼠标移过去面板又自动收起，第二下点击才把对话框带到前面。改为：弹框前激活、对话框 level=.modalPanel、居中到面板所在屏幕、弹框期间不自动收起、关掉后把焦点还给原应用。实测一次点击即出（层级 8 > 面板 3）。③ 学习工作区加挂「简历通稿」（排第二）。单测 +7（AppStore 选择记忆，用独立 defaults suite）。回滚：`~/reports/foldertop-20261121/backup/FolderTop.app` 与同目录 plist 备份。
- 2026-10-27 (r9 收尾)：**空格预览关闭提速 + 方向键导航**。实测（诊断日志）第二下空格→预览隐藏仅约 2ms；根因是共享 QLPreviewPanel 在应用非激活时会无视 close()/orderOut()，原先要等面板收起才消失；现 close() 先 alpha=0+点击穿透（无动画、不闪）再 orderOut，show() 还原。方向键现在平时也可移动选中（列表上下、网格四向，按整行跳），并自动滚动到选中项。诊断日志已删。待用户实机再试一次确认。
- 2026-10-27 (r9 验收返工)：① 补空格预览截图 `/Users/jinhao/reports/foldertop-20261025/shots/04-quicklook-over-panel.png`（QL 层级 4 > 面板层级 3，预览盖在面板上），关闭时间线 `shots/06-close-timeline.png`、`07-close-variants.png`。② 方向键不再抢侧栏：焦点在侧栏 List(NSTableView) 且预览未开时放行给侧栏（`PreviewNav.arrowsMoveFiles/isInsideTable`，单测 6 条）。③ 此前「约2ms」只是按键到代码把 alpha 设 0 的耗时，屏幕上实际：第二下空格后 0ms 帧已消失，但 16ms 那一帧曾两次观察到半透明残影，33ms 起全无；原因未查明（三种关闭写法都复现，疑为窗口合成），仍待用户实机确认。回滚：旧版 `~/reports/foldertop-20261025/backup/FolderTop.app`，或 `git revert` 本提交与 ea51f13。
- 2026-10-25 (r9)：**空格预览 + 底部存储条 + 配色重设计**。① 选中文件后按**空格**用 Quick Look（QLPreviewPanel）预览，再按空格或 Esc 关闭；预览打开时 ↑↓←→ 切换选中项、预览跟着换；面板收起/失焦时预览一起关。预览窗口层级比面板高一级（盖在上面）；`PreviewController`(数据源/代理) + `PreviewKeyCatcher`(本地按键监听) + `FolderPanel`(NSPanel 子类，`canBecomeKey=true`，orderOut 时关预览)；`RowInteractionNSView.needsPanelToBecomeKey=true` 让点行时面板成 key 而不激活应用；预览窗口自己有焦点时按键走 `previewPanel(_:handle:)`。② 面板最底部**启动盘剩余空间条**：「Macintosh HD 剩 X / 共 Y」+ 细进度条（已用比例，≥90% 变橙），用 `volumeAvailableCapacityForImportantUsage`，只在面板弹出（`folderTopPanelDidShow` 通知）时刷新，不轮询。③ **配色重设计**：新增 `Theme`（顶栏/侧栏/内容三层底色、高对比文字三级、细分隔线，深浅色自适应）；工作区选中标签与侧栏选中行改为强调色实心+白字（原生侧栏选中在非 key 面板里是灰的，改为自绘并隐藏列表自带底）。单测：`Tests/run_tests.sh`（StorageInfo/PreviewNav）。回滚：旧版 app 备份在 ~/reports/foldertop-20261025/backup/FolderTop.app。
- 2026-06-24 (r8)：**默认排序改修改日期 + 多选**。① 新装/下载首启的默认排序由「创建日期」改为**「修改日期、最新在上」**，且**「文件夹始终置顶」默认关**（不再按种类把文件夹顶到最前），即纯按修改时间排序；用户仍可右键表头自由改（设置照常持久化）。注意：本机 UserDefaults 早已是 dateModified/降序/foldersOnTop=0，所以本机看不到变化，只有全新安装才生效。② **文件多选 + 多文件拖拽**：单击选一个、**⌘+单击**切换勾选、**Shift+单击**从锚点选连续一段（列表与网格都支持）；选中多个后**整组一起拖出**到访达/其它 App。右键多选项时「在访达中显示／拷贝／移到废纸篓」对整组生效。关键实现：SwiftUI 的 `.onDrag` 一次只能给一个 item，多文件拖拽拖不动——故把行/卡片的全部鼠标交互（点选/双击/悬停/右键菜单/拖拽）下沉到一个透明的 AppKit 覆盖层 `RowInteractionView`(`NSViewRepresentable`)+`RowInteractionNSView`，`mouseDragged` 里用 `beginDraggingSession` 给每个选中 URL 建一个 `NSDraggingItem`，实现真正的多项拖拽；`acceptsFirstMouse=true` 适配 nonactivating 面板。数据层：`selectedFileID:URL?`→`selectedFileIDs:Set<URL>`+`selectionAnchorID`；右键菜单改为数据驱动 `[RowMenuItem]` 由 AppKit 渲染 NSMenu。已编译通过、替换 bundle、重启验证无崩溃。
- 2026-06-14 (r7)：**排序 + 列可定制（Finder 化）**。① 排序设置（字段/升降序）现持久化，默认按**创建日期**；新增**「文件夹始终置顶」**开关（右键表头菜单），关掉即可让所有文件按单一键纯排序（如严格按创建时间），不再被强制把文件夹顶到最前。② 右键表头新增「排序方式」子菜单，可直接选 名称/种类/修改日期/创建日期/大小（即使该列未显示也能选）。③ **列可拖动调换顺序**（名称列固定第一，其余 种类/修改/创建/大小 可拖拽重排，顺序持久化）；创建日期列默认改为显示。代码：新增 `FileColumn` 枚举 + `ColumnDropDelegate`，表头与行均按 `visibleColumns` 顺序渲染。已 typecheck 通过、重建替换 bundle、重启验证运行。
- 2026-06-12 (r6)：应用改名 FolderShelf → **FolderTop**（现为 `/Applications/FolderTop.app`，CFBundleName/CFBundleExecutable 已改；CFBundleIdentifier 保持 `com.jinhao.FolderShelf` 不变，保住 UserDefaults 里的工作区数据）。修复浅色模式 bug：3 处写死的深灰背景 `Color(red: 0.16, ...)` 改为 `NSColor.windowBackgroundColor`，配色随系统明暗模式自适应。旧 `/Applications/FolderShelf.app` 已删除。
- 两个历史 bug（侧栏拖拽排序、子文件夹显示名）已修复并 live（2026-06-07 rounds 1-4）。
- 2026-06-09 v0.2.0：又修 4 个 bug（删工作区后选中悬空、启动不选目录右侧空白、弹出重置面板尺寸、无扩展名副本命名带尾点），并完成 7 项 UI 精修（胶囊工作区标签、统一图标按钮 hover、侧栏删除钮 hover 浮现、添加按钮强调态、行/卡片缓动动画+选中描边、弹窗跟随系统强调色、视图模式持久化）。
- 已纳入 git 版本控制并发布 GitHub：https://github.com/hjinhao066/foldershelf （public，main 分支，Release v0.2.0）。
- `/Applications/FolderShelf.app` 已替换为 v0.2.0 构建并重启验证运行正常。
- root `App.swift` = `final/App.swift` = `working/claude_code/App.swift`（三份同步）。
- 构建方式：`./build.sh`（旧方式：`swiftc -parse-as-library -O App.swift Features.swift -o <bin>`） → 替换 bundle 内 `Contents/MacOS/FolderTop` → `codesign --force --sign -` → `open /Applications/FolderTop.app`。

## History

| Date | Agent | Work |
|------|-------|------|
| 2026-06-07 | Antigravity | 搭建 cowork workspace，准备 briefs |
| 2026-06-07 | Claude Code (r1) | 修侧栏拖拽排序（List selection 替代 onTapGesture）|
| 2026-06-07 | Claude Code (r2) | 合并上线；修返回钮越过挂载根；Finder 化（文件夹置顶/选中/右键菜单）|
| 2026-06-07 | Claude Code (r3) | 找到子文件夹名真因（列宽挤压非数据问题）并修复 |
| 2026-06-07 | Claude Code (r4) | 列表横向滚动 + 名称列可拖拽调宽 |
| 2026-06-09 | Claude Code (r5) | v0.2.0：4 bug 修复 + 7 项 UI 精修 + git/GitHub 版本控制 + Release |
| 2026-06-12 | Claude Code (r6) | 改名 FolderTop + 修浅色模式配色（背景改 windowBackgroundColor 自适应）|
| 2026-06-14 | Claude Code (r7) | 排序持久化+默认创建日期+「文件夹始终置顶」开关+排序方式菜单；列可拖动重排（FileColumn/ColumnDropDelegate）|
| 2026-06-24 | Claude Code (r8) | 默认排序改修改日期（文件夹置顶默认关）+ 文件多选（⌘点选/Shift连选，批量在访达显示/拷贝/废纸篓）|
| 2026-10-25 | Claude Code (r9) | 空格 Quick Look 预览（方向键切换）+ 底部启动盘存储条 + Theme 配色重设计 |

## Active Workstreams

- 无（v0.2.0 已收工）。后续候选：通用键盘方向键导航（目前仅预览打开时生效）、新建文件夹按钮、前进/后退历史。
