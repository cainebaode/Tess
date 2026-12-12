import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct StudioView: View {
    let app: AppModel
    private var store: StudioStore { app.studio }
    @State private var search = ""
    @State private var hideLibrary = false
    @State private var focus = false
    @State private var editor: StudioEdit?
    @State private var removing: StudioBlock?
    @State private var deleting: StudioDocument?
    @State private var discard = false
    @State private var message: String?
    @FocusState private var naming: Bool

    var body: some View {
        GeometryReader { bounds in
            let library = !hideLibrary && !focus && bounds.size.width >= 975
            HStack(spacing: 0) {
                if library { sidebar.frame(width: 210) }
                VStack(spacing: 0) {
                    header(library: library, wide: bounds.size.width >= 975)
                    Divider()
                    notice
                    if let document = store.selected {
                        HStack(spacing: 0) {
                            if !focus {
                                materials(document)
                                    .frame(width: max(350, (bounds.size.width - (library ? 210 : 0)) * 0.46))
                                Divider()
                            }
                            StudioOutputView(app: app).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else { welcome }
                }
            }
        }
        .background(SettingsTheme.background)
        .foregroundStyle(SettingsTheme.foreground)
        .tint(SettingsTheme.accent)
        .ignoresSafeArea()
        .onChange(of: store.selectedID) { _, _ in
            naming = false
            message = nil
            if store.selected == nil { focus = false }
        }
        .sheet(item: $editor) { item in StudioMaterialEditor(app: app, edit: item) }
        .alert(app.tr("删除整份文稿？", "Delete document?"), isPresented: shown($deleting), presenting: deleting) { doc in
            Button(app.tr("删除", "Delete"), role: .destructive) { store.delete(doc.id) }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        } message: { doc in
            Text(app.tr("将永久删除「\(name(doc))」的素材、附件、成稿和全部版本。", "All materials, attachments, drafts and versions of “\(name(doc))” will be permanently deleted."))
        }
        .alert(app.tr("移除这条素材？", "Remove material?"), isPresented: shown($removing), presenting: removing) { block in
            Button(app.tr("移除", "Remove"), role: .destructive) { store.update { $0.blocks.removeAll { $0 == block } } }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(app.tr("附图也将删除。手稿和历史版本中的文字会保留。若只想从成稿里排除，请取消勾选。", "Attached images will be deleted. Edited drafts and saved text versions are kept. To exclude this material instead, uncheck it."))
        }
        .alert(app.tr("放弃这段口述？", "Discard this recording?"), isPresented: $discard) {
            Button(app.tr("放弃", "Discard"), role: .destructive) { app.unsavedTake = nil }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        }
    }

    private func shown<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func name(_ doc: StudioDocument) -> String {
        let title = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        if let line = doc.blocks.first(where: { !$0.text.isEmpty })?.text.split(whereSeparator: \.isNewline).first {
            return String(line.prefix(32))
        }
        return app.tr("未命名文稿", "Untitled")
    }

    private var sorted: [StudioDocument] {
        store.documents.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    private func create() {
        if store.create() {
            search = ""
            focus = false
            Task { @MainActor in naming = true }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                TessAvatar(size: 32)
                TessWordmark(size: 26)
                Spacer()
                Button { create() } label: { Image(systemName: "square.and.pencil").font(.title3) }
                    .buttonStyle(.plain).keyboardShortcut("n")
                    .help(app.tr("新建文稿  ⌘N", "New document  ⌘N"))
            }.padding(.top, 40)
            HStack {
                Image(systemName: "magnifyingglass")
                TextField(app.tr("搜索文稿和素材", "Search documents"), text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.foregroundStyle(SettingsTheme.secondary)
                .padding(9).background(SettingsTheme.card.opacity(0.84), in: RoundedRectangle(cornerRadius: 10))
            let matches = sorted.filter { doc in
                search.isEmpty || doc.title.localizedCaseInsensitiveContains(search)
                    || doc.output.localizedCaseInsensitiveContains(search)
                    || doc.blocks.contains { $0.text.localizedCaseInsensitiveContains(search) }
            }
            HStack {
                Text(search.isEmpty ? app.tr("我的文稿", "Documents") : app.tr("搜索结果", "Matches"))
                Spacer()
                Text("\(matches.count)").monospacedDigit()
            }.font(.callout.weight(.medium)).foregroundStyle(SettingsTheme.muted)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(matches) { doc in
                        let active = store.selectedID == doc.id
                        Button { store.select(doc.id) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 5) {
                                    if doc.pinned { Image(systemName: "pin.fill").font(.caption) }
                                    Text(name(doc)).lineLimit(1).font(.body.weight(.semibold))
                                }
                                HStack {
                                    Text(doc.updatedAt, format: .dateTime.month().day())
                                    Spacer()
                                    Text(app.tr("\(doc.blocks.count) 条", "\(doc.blocks.count) items"))
                                }.font(.caption).opacity(0.82)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(SettingsNavigationStyle(isSelected: active))
                            .contextMenu {
                                Button(doc.pinned ? app.tr("取消置顶", "Unpin") : app.tr("置顶", "Pin")) {
                                    store.select(doc.id)
                                    if store.selectedID == doc.id { store.update { $0.pinned.toggle() } }
                                }
                                Button(app.tr("删除文稿…", "Delete document…"), role: .destructive) { deleting = doc }
                            }
                    }
                    if matches.isEmpty {
                        Text(search.isEmpty ? app.tr("在右侧开始第一份文稿", "Start a document on the right") : app.tr("没有匹配的文稿", "No matches"))
                            .foregroundStyle(SettingsTheme.muted).font(.callout).padding(.top, 6)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 13) {
                Button { app.showResult() } label: {
                    Label(app.tr("最近结果", "Latest result"), systemImage: "clock.arrow.circlepath")
                }.disabled(app.busy)
                Button { app.openSettings?() } label: {
                    Label(app.tr("Tess 设置", "Tess Settings"), systemImage: "gearshape")
                }
            }.buttonStyle(.plain).foregroundStyle(SettingsTheme.secondary)
        }.padding(.horizontal, 14).padding(.bottom, 19).background { SettingsSidebarBackdrop() }
    }

    private func header(library: Bool, wide: Bool) -> some View {
        HStack(spacing: 13) {
            if !library {
                Menu {
                    Button(app.tr("新建文稿", "New document")) { create() }.keyboardShortcut("n")
                    Divider()
                    ForEach(sorted) { doc in Button(name(doc)) { store.select(doc.id) } }
                } label: { Image(systemName: "folder") }.menuStyle(.borderlessButton).fixedSize()
                Button { app.showResult() } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel(app.tr("最近结果", "Latest result"))
                    .help(app.tr("打开最近结果", "Open latest result")).disabled(app.busy)
                Button { app.openSettings?() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(app.tr("设置", "Settings"))
                    .help(app.tr("打开设置", "Open Settings"))
            }
            if wide && !focus {
                Button { hideLibrary.toggle() } label: { Image(systemName: "sidebar.left") }
                    .help(app.tr("显示或隐藏文稿列表", "Toggle document list"))
            }
            if let doc = store.selected {
                TextField(name(doc), text: Binding(get: { doc.title }, set: { text in
                    if store.selectedID == doc.id { store.update { $0.title = text } }
                })).textFieldStyle(.plain).focused($naming).font(.system(size: 17, weight: .semibold))
                    .onSubmit { naming = false; store.flush() }.id(doc.id)
                Spacer(minLength: 0)
                Label(store.hasPendingChanges ? app.tr("待保存", "Unsaved") : app.tr("已存本机", "Saved locally"),
                      systemImage: store.hasPendingChanges ? "clock" : "checkmark.circle")
                    .font(.callout).foregroundStyle(SettingsTheme.muted).fixedSize()
                Button { focus.toggle() } label: {
                    Image(systemName: focus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.help(app.tr("专注成稿或返回素材", "Focus draft or show materials"))
                Menu {
                    Button(app.tr("重命名", "Rename")) { naming = true }
                    Button(doc.pinned ? app.tr("取消置顶", "Unpin") : app.tr("置顶", "Pin")) { store.update { $0.pinned.toggle() } }
                    Button(app.tr("打开示例文稿", "Open example")) { example() }
                    Divider()
                    Button(app.tr("删除文稿…", "Delete document…"), role: .destructive) { deleting = doc }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            } else {
                Text(app.tr("工作台", "Studio")).font(.headline)
                Spacer()
                Text("V2.3").font(.caption.bold()).foregroundStyle(SettingsTheme.muted)
            }
        }.buttonStyle(.plain).padding(.leading, library ? 18 : 90).padding(.trailing, 18).frame(height: 58)
    }

    @ViewBuilder private var notice: some View {
        if app.canRetryStudioTake {
            HStack {
                Text(app.tr("上一段口述识别失败，录音只在内存中保留 10 分钟。", "Last transcription failed. Audio stays in memory for ten minutes."))
                Spacer()
                Button(app.tr("重试识别", "Retry")) { app.retryTranscription() }
            }.padding(10).background(SettingsTheme.warning.opacity(0.1))
        }
        if let take = app.unsavedTake {
            HStack {
                Text(app.tr("这段口述尚未保存", "Unsaved dictation")).bold()
                Text(take).lineLimit(1).textSelection(.enabled).help(take)
                Spacer()
                Button(app.tr("加入当前文稿", "Add here")) { if store.append(kind: .voice, text: take) { app.unsavedTake = nil } }
                Button(app.tr("复制", "Copy")) { copy(take) }
                Button(app.tr("放弃…", "Discard…")) { discard = true }
            }.padding(10).background(SettingsTheme.warning.opacity(0.1))
        }
        if let info = store.error ?? message {
            HStack {
                Text(info).lineLimit(2).help(info).textSelection(.enabled)
                Spacer()
                if store.hasPendingChanges { Button(app.tr("重试保存", "Retry save")) { store.flush() } }
                else { Button { store.error = nil; message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain) }
            }.padding(10).foregroundStyle(store.error == nil ? SettingsTheme.accent : SettingsTheme.warning)
        }
    }


    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(app.tr("从零散想法到一份文稿", "From notes to a draft"))
                        .font(.system(size: 29, weight: .bold, design: .rounded))
                    Text(app.tr("分段说，随手截。选出要用的内容，\n整理成清单、反馈或图文文档。", "Collect voice notes and screenshots.\nTurn them into tasks, feedback or a document."))
                        .font(.system(size: 15)).lineSpacing(5).lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(.white.opacity(0.86))
                }
                Spacer(minLength: 0)
                TessMascot(height: 134).shadow(color: .black.opacity(0.22), radius: 14, y: 10)
            }.foregroundStyle(.white).padding(28)
                .background {
                    LinearGradient(colors: [Color(red: 0.06, green: 0.23, blue: 0.18), Color(red: 0.18, green: 0.42, blue: 0.30)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    ForEach(0..<4) { i in
                        Circle().stroke(Color.white.opacity(0.09), lineWidth: 1.5)
                            .frame(width: 155 + 60 * CGFloat(i)).offset(x: 204, y: 42)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 22))
            HStack(spacing: 12) {
                startCard("waveform", voiceLabel, shortcut(.studioVoice)) { app.toggleStudioVoice() }
                    .disabled(app.busy && !app.recordingToStudio)
                startCard("viewfinder", app.tr("选区截图", "Screenshot"), shortcut(.screenshot)) { app.takeScreenshot() }
                    .disabled(app.busy)
                startCard("square.and.pencil", app.tr("新建文稿", "New document"), "⌘N") { create() }
            }
            HStack {
                Button { example() } label: {
                    Label(app.tr("打开示例文稿", "Open example"), systemImage: "doc.richtext")
                }.buttonStyle(.link)
                Spacer()
                Button(app.tr("导入图片或文字…", "Import images or text…")) { importFiles() }
                    .buttonStyle(.link)
            }
            Label(app.tr("主动加入的内容保存在这台 Mac 上，直到你删除文稿。普通听写不会自动收进来。",
                         "Studio documents stay on this Mac until deleted. Regular dictation remains separate."),
                  systemImage: "lock").font(.callout).foregroundStyle(SettingsTheme.muted)
        }.frame(maxWidth: 646).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcut(_ action: ShortcutAction) -> String {
        app.preferences.activeBindings[action]?.label ?? app.tr("未绑定", "Unbound")
    }

    private func startCard(_ icon: String, _ title: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Image(systemName: icon).font(.title2.weight(.medium)).foregroundStyle(SettingsTheme.accent)
                    Spacer()
                    Text(key).font(.callout.weight(.medium)).foregroundStyle(SettingsTheme.muted)
                }
                Text(title).font(.system(size: 15, weight: .semibold))
            }.padding(17).frame(maxWidth: .infinity).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(SettingsTheme.border))
        }.buttonStyle(.plain)
    }

    private func example() {
        guard store.create(title: app.tr("示例 · 首页改版反馈", "Example · Homepage review")) else { return }
        focus = false
        search = ""
        store.update {
            $0.format = "feedback"
            $0.blocks = [
                StudioBlock(kind: .voice, text: app.tr("首屏的「开始试用」被大图挤到了下方。请把按钮移到标题下，打开页面就能点到。",
                                                       "The hero image pushes the trial button below the fold. Move it under the headline so it is immediately visible.")),
                StudioBlock(kind: .text, text: app.tr("对比页只写了月费，切换到年付后也请显示全年总价。", "Show the yearly total when visitors select annual billing.")),
                StudioBlock(kind: .table, text: app.tr("页面\t负责人\t复核时间\n首页\t设计\t周三\n对比页\t产品\t周四", "Page\tOwner\tReview\nHome\tDesign\tWed\nPlans\tProduct\tThu")),
                StudioBlock(kind: .text, text: app.tr("内部备注 · 周五再讨论插画风格，不放入本次反馈。", "Internal note · Revisit illustrations on Friday, outside this review."), included: false)
            ]
        }
    }

    private var voiceLabel: String {
        if app.recordingToStudio {
            if app.isRecording { return app.tr("停止并加入", "Stop & add") }
            return app.phase == .loading ? app.tr("取消准备", "Cancel") : app.tr("识别中…", "Transcribing…")
        }
        return app.tr("开始口述", "Dictate")
    }

    private func materials(_ doc: StudioDocument) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.tr("素材", "Materials")).font(.system(size: 20, weight: .semibold))
                Text("\(doc.blocks.filter(\.included).count)/\(doc.blocks.count)")
                    .monospacedDigit().foregroundStyle(SettingsTheme.muted)
                Spacer()
                Menu {
                    Button(app.tr("全部勾选", "Select all")) { setIncluded(true) }
                    Button(app.tr("取消全部勾选", "Deselect all")) { setIncluded(false) }
                } label: { Image(systemName: "checklist") }.menuStyle(.borderlessButton).fixedSize()
                    .help(app.tr("选择参与成稿的素材", "Choose materials to include")).disabled(doc.blocks.isEmpty)
            }.frame(height: 30)
            HStack(spacing: 8) {
                Button { app.toggleStudioVoice() } label: {
                    Label(voiceLabel, systemImage: app.recordingToStudio ? "stop.fill" : "waveform")
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .tint(app.recordingToStudio ? SettingsTheme.warning : SettingsTheme.accent)
                    .disabled(app.busy && !(app.recordingToStudio && (app.isRecording || app.phase == .loading)))
                    .help(app.tr("口述到这份文稿  ", "Dictate to this document  ") + shortcut(.studioVoice))
                Button { app.takeScreenshot() } label: {
                    Label(app.tr("截图", "Capture"), systemImage: "viewfinder")
                }.disabled(app.busy)
                Button { edit(nil) } label: {
                    Label(app.tr("文字", "Text"), systemImage: "text.badge.plus")
                }
                Spacer(minLength: 0)
                Menu {
                    Button(app.tr("粘贴文字或图片", "Paste text or image")) { paste() }
                    Button(app.tr("导入图片或文字…", "Import images or text…")) { importFiles() }
                    if let text = app.result?.output, !text.isEmpty {
                        Button(app.tr("加入最近结果的文字", "Add latest result text")) { store.append(kind: .text, text: text) }
                    }
                    let snippets = app.snippets.filter(\.enabled)
                    if !snippets.isEmpty {
                        Menu(app.tr("从常用片段加入", "Add snippet")) {
                            ForEach(snippets) { value in
                                Button(value.name) { store.append(kind: .snippet, text: value.text) }
                            }
                        }
                    }
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                    .menuStyle(.borderlessButton).fixedSize().help(app.tr("粘贴、导入、加入片段", "Paste, import or add snippet"))
            }.buttonStyle(SettingsButtonStyle())
            if app.recordingToStudio {
                HStack {
                    Text(app.liveTranscript.isEmpty ? app.hudSnapshot.title : app.liveTranscript)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button(app.tr("取消", "Cancel")) { app.cancel() }
                }.foregroundStyle(SettingsTheme.accent)
            }
            if doc.blocks.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "square.stack.3d.up").font(.largeTitle).foregroundStyle(SettingsTheme.accent)
                    Text(app.tr("先加一条素材", "Add your first material")).font(.headline)
                    Text(app.tr("每次口述会增加一段。截图后选择「加入工作台」，也可以直接导入文件。",
                                "Each recording becomes a separate note. Choose Add to Studio after capturing, or import a file."))
                        .multilineTextAlignment(.center).foregroundStyle(SettingsTheme.secondary).lineSpacing(4)
                    Button(app.tr("导入图片或文字…", "Import images or text…")) { importFiles() }.buttonStyle(.link)
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(doc.blocks.enumerated()), id: \.element.id) { index, block in
                                card(block, index: index, count: doc.blocks.count).id(block.id)
                            }
                        }
                    }
                    .onChange(of: doc.blocks.count) { old, new in
                        if new > old, let last = doc.blocks.last { reader.scrollTo(last.id, anchor: .bottom) }
                    }
                    .onAppear { if let last = doc.blocks.last, doc.blocks.count > 5 { reader.scrollTo(last.id, anchor: .bottom) } }
                }.id(doc.id)
            }
            Label(app.tr("勾选要用的素材 · 双击编辑", "Check to include · Double-click to edit"), systemImage: "checkmark.square")
                .foregroundStyle(SettingsTheme.muted).font(.callout)
        }.padding(18).background(SettingsTheme.sidebar.opacity(0.28))
    }

    private func setIncluded(_ value: Bool) {
        store.update { doc in for i in doc.blocks.indices { doc.blocks[i].included = value } }
    }

    private func edit(_ block: StudioBlock?) {
        editor = StudioEdit(document: store.selectedID, block: block)
    }

    private func move(_ id: UUID, _ offset: Int) {
        store.update { doc in
            guard let i = doc.blocks.firstIndex(where: { $0.id == id }), doc.blocks.indices.contains(i + offset) else { return }
            doc.blocks.swapAt(i, i + offset)
        }
    }

    private func card(_ block: StudioBlock, index: Int, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { block.included }, set: { value in
                    store.update { doc in
                        if let i = doc.blocks.firstIndex(where: { $0.id == block.id }) { doc.blocks[i].included = value }
                    }
                })) { Text(app.tr("参与成稿", "Include in draft")) }.labelsHidden().toggleStyle(.checkbox)
                Label(block.kind.title(app), systemImage: block.kind.icon)
                    .font(.callout.weight(.medium)).foregroundStyle(block.included ? SettingsTheme.accent : SettingsTheme.muted)
                Spacer()
                Button { move(block.id, -1) } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0).help(app.tr("上移", "Move up"))
                Button { move(block.id, 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(index + 1 == count).help(app.tr("下移", "Move down"))
                Button { edit(block) } label: { Image(systemName: "pencil") }.help(app.tr("查看与编辑", "View and edit"))
                Menu {
                    Button(app.tr("查看与编辑", "View and edit")) { edit(block) }
                    if !block.text.isEmpty {
                        Button(block.kind == .table ? app.tr("复制到电子表格", "Copy for spreadsheet") : app.tr("复制文字", "Copy text")) {
                            copy(block.kind == .table ? ScreenshotTable.safeTSV(block.text) : block.text)
                        }
                    }
                    if block.kind == .voice {
                        Button(app.tr("重新口述并替换这一段", "Re-dictate and replace note")) {
                            app.toggleStudioVoice(replacing: block)
                        }.disabled(app.busy)
                    }
                    Divider()
                    Button(app.tr("移除素材…", "Remove material…"), role: .destructive) { removing = block }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
            }.buttonStyle(.plain).foregroundStyle(SettingsTheme.secondary)
            if let id = block.imageID {
                StudioAttachment(url: store.imageURL(id), large: false)
                    .onTapGesture { edit(block) }
            }
            if block.kind == .table {
                tablePreview(block.text).onTapGesture(count: 2) { edit(block) }
            } else if !block.text.isEmpty {
                Text(verbatim: block.text)
                    .font(.system(size: 14))
                    .lineSpacing(3).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(block.included ? SettingsTheme.foreground : SettingsTheme.muted)
                    .onTapGesture(count: 2) { edit(block) }
            }
        }.padding(13).background(SettingsTheme.card.opacity(block.included ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(SettingsTheme.border))
    }


    private func tablePreview(_ text: String) -> some View {
        let rows = text.split(maxSplits: 5, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
                ForEach(Array(rows.prefix(5).enumerated()), id: \.offset) { index, row in
                    GridRow {
                        let cells = row.split(separator: "\t", maxSplits: 26, omittingEmptySubsequences: false)
                        ForEach(Array(cells.prefix(26).enumerated()), id: \.offset) { _, cell in
                            Text(verbatim: String(cell.prefix(80))).lineLimit(1).monospacedDigit()
                                .font(.callout.weight(index == 0 ? .semibold : .regular))
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .frame(minWidth: 70, maxWidth: 200, alignment: .leading)
                                .background(index == 0 ? SettingsTheme.sidebar : SettingsTheme.background)
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 6))
        }.overlay(alignment: .bottomTrailing) {
            if rows.count > 5 { Image(systemName: "ellipsis").padding(4).background(SettingsTheme.card) }
        }
    }

    private func copy(_ text: String) {
        message = app.delivery.copyText(text) ? app.tr("文字已复制", "Text copied") : app.tr("复制失败，请重试。", "Could not copy. Try again.")
    }

    private func paste() {
        let board = NSPasteboard.general
        if let text = board.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.append(kind: .text, text: text)
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff),
                  data.count <= 64 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = studioImage(source) {
            store.append(kind: .image, text: "", image: image)
        } else { message = app.tr("请先复制文字或图片。", "Copy text or an image first.") }
    }

    private func importFiles() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .plainText, .tabSeparatedText,
                                      UTType(filenameExtension: "md") ?? .plainText]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.resolvesAliases = false
        picker.message = app.tr("选择图片或 UTF-8 文本。图片最长边将缩至 5,600 像素。", "Choose images or UTF-8 text. Images are limited to 5,600 pixels per side.")
        let original = store.selectedID
        guard picker.runModal() == .OK, original == store.selectedID else { return }
        var failed = 0
        for url in picker.urls {
            let success = autoreleasepool { () -> Bool in
                guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 64 * 1024 * 1024 else { return false }
                if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = studioImage(source) {
                    return store.append(kind: .image, text: "", image: image)
                }
                guard size <= 2 * 1024 * 1024, let content = try? String(contentsOf: url, encoding: .utf8),
                      !content.contains("\0"), !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                return store.append(kind: url.pathExtension.lowercased() == "tsv" ? .table : .text, text: content)
            }
            if !success { failed += 1 }
        }
        if failed != 0 { message = app.tr("有 \(failed) 个文件未导入，请检查格式与大小。", "\(failed) file(s) skipped. Check format and size.") }
    }
}

private func studioImage(_ source: CGImageSource, maxSide: Int = 5600) -> CGImage? {
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxSide]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

private struct StudioAttachment: View {
    let url: URL
    let large: Bool
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(SettingsTheme.warning) }
            else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: large ? 340 : 136)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: url) {
            let size = large ? 2400 : 760
            let result = await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                return studioImage(source, maxSide: size)
            }.value
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}

private extension StudioBlock.Kind {
    var icon: String {
        switch self {
        case .voice: "waveform"
        case .image: "photo"
        case .feedback: "bubble.left"
        case .table: "tablecells"
        case .snippet: "text.quote"
        case .text: "text.alignleft"
        }
    }
    @MainActor func title(_ app: AppModel) -> String {
        switch self {
        case .voice: app.tr("口述", "Voice")
        case .image: app.tr("图片", "Image")
        case .feedback: app.tr("反馈", "Feedback")
        case .table: app.tr("表格", "Table")
        case .snippet: app.tr("常用片段", "Snippet")
        case .text: app.tr("文字", "Text")
        }
    }
}

private struct StudioEdit: Identifiable {
    var id = UUID()
    let document: UUID?
    let block: StudioBlock?
}

private struct StudioMaterialEditor: View {
    let app: AppModel
    let edit: StudioEdit
    @State private var text: String
    @State private var error: String?
    @State private var reading = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool

    init(app: AppModel, edit: StudioEdit) {
        self.app = app
        self.edit = edit
        _text = State(initialValue: edit.block?.text ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(edit.block?.kind.title(app) ?? app.tr("添加文字", "Add text")).font(.title2.bold())
                Spacer()
                if edit.block?.imageID != nil {
                    Button(app.tr("追加图片中的文字", "Append image text")) { reading = true }.disabled(reading)
                }
            }
            if let image = edit.block?.imageID {
                StudioAttachment(url: app.studio.imageURL(image), large: true)
                    .frame(height: 252)
                Text(app.tr("图片说明会参与成稿。提取文字在本机完成。", "Captions are included in the draft. Text recognition is local."))
                    .foregroundStyle(SettingsTheme.secondary)
            }
            TextEditor(text: $text).font(edit.block?.kind == .table ? .system(size: 14, design: .monospaced) : .system(size: 16))
                .scrollContentBackground(.hidden).padding(10).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 12))
                .focused($editing).frame(minHeight: 155)
            if let error { Text(error).foregroundStyle(SettingsTheme.warning).lineLimit(2) }
            HStack {
                if reading { ProgressView().controlSize(.small) }
                Spacer()
                Button(app.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.block == nil ? app.tr("加入文稿", "Add") : app.tr("保存", "Save")) { save() }
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(reading || (edit.block?.imageID == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(22).frame(width: 610, height: edit.block?.imageID == nil ? 362 : 588)
            .background(SettingsTheme.background).onAppear { editing = true }
            .onChange(of: text) { _, value in app.studioEditorDirty = value != (edit.block?.text ?? "") }
            .onDisappear { app.studioEditorDirty = false }
            .task(id: reading) {
                guard reading, let image = edit.block?.imageID else { return }
                defer { reading = false }
                error = nil
                do {
                    guard let src = CGImageSourceCreateWithURL(app.studio.imageURL(image) as CFURL, nil),
                          let cg = studioImage(src) else { throw CocoaError(.fileReadUnknown) }
                    let recognized = try await ScreenshotTextRecognizer.recognize(cg)
                    try Task.checkCancellation()
                    text += (text.isEmpty ? "" : "\n") + recognized
                } catch { if !Task.isCancelled { self.error = app.tr("未能提取文字，请检查图片。", "Could not read text from this image.") } }
            }
    }

    private func save() {
        let store = app.studio
        guard store.selectedID == edit.document else {
            error = app.tr("当前文稿已切换，请先复制文字。", "Document changed. Copy your text first.")
            return
        }
        if let block = edit.block {
            guard let i = store.selected?.blocks.firstIndex(of: block) else {
                error = app.tr("素材已更改，请先复制文字再重新打开。", "Material changed. Copy your text and reopen it.")
                return
            }
            if store.update({ $0.blocks[i].text = text }) { dismiss() } else { error = store.error }
        } else if store.append(kind: .text, text: text) { dismiss() }
        else { error = store.error }
    }
}
