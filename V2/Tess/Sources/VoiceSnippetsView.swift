import SwiftUI

struct VoiceSnippetsView: View {
    let app: AppModel
    @State private var editor: VoiceSnippet?
    @State private var removing: VoiceSnippet?
    @State private var query = ""
    @State private var copied: UUID?
    @State private var copyFailed = false

    private var example: VoiceSnippet {
        VoiceSnippet(name: app.tr("验收模板", "weekly report"),
                     text: app.tr("测试环境：\n复现步骤：\n预期结果：\n实际结果：", "Completed\n\nIn progress\n\nNext steps"))
    }

    private var visible: [VoiceSnippet] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.snippets.filter {
            term.isEmpty || $0.name.localizedStandardContains(term) || $0.text.localizedStandardContains(term)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Text(app.tr("按 Fn 单独说出口令，展开一整段文字。也可以从菜单栏直接复制。",
                            "Use Fn and say just the command, or copy a snippet from the menu bar."))
                    .foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button { editor = VoiceSnippet() } label: {
                    Label(app.tr("新建片段", "New snippet"), systemImage: "plus")
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(app.snippets.count >= VoiceSnippet.limit)
            }
            if app.snippets.isEmpty {
                SettingsCard(title: app.tr("试试这条口令", "EXAMPLE COMMAND")) {
                    Label(example.command(chinese: app.preferences.language.usesChinese), systemImage: "waveform")
                        .font(.title3.weight(.semibold)).padding(.vertical, 10)
                    Text(example.text).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(SettingsTheme.background, in: RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Text(app.tr("保存后才会生效", "Active only after saving")).font(.caption).foregroundStyle(SettingsTheme.secondary)
                        Spacer()
                        Button(app.tr("使用此示例…", "Use example…")) { editor = example }.buttonStyle(SettingsButtonStyle())
                    }.padding(.top, 12)
                }
            } else {
                SnippetTrial(app: app)
                SettingsCard(title: app.tr("我的片段", "MY SNIPPETS") + "   \(app.snippets.count) / \(VoiceSnippet.limit)") {
                    if app.snippets.count > 4 || !query.isEmpty {
                        TextField(app.tr("搜索名称或正文", "Search names or text"), text: $query)
                            .textFieldStyle(.roundedBorder).padding(.vertical, 8)
                    }
                    if visible.isEmpty {
                        Text(app.tr("没有匹配的片段", "No matching snippets")).padding(.vertical, 10)
                    }
                    if copyFailed {
                        Text(app.tr("复制失败，请打开编辑窗口手动复制。", "Copy failed. Open the editor to copy manually."))
                            .foregroundStyle(SettingsTheme.warning)
                    }
                    ForEach(visible) { item in
                        Divider().opacity(0.6)
                        row(item)
                    }
                }
            }
            Label(app.tr("片段保存在本机，展开时不调用文字服务。清除暂存内容会保留片段。请勿保存密码或密钥。",
                         "Snippets stay on this Mac and expand without a text service. Clearing temporary items keeps snippets. Avoid storing passwords or keys."),
                  systemImage: "lock").font(.caption).foregroundStyle(SettingsTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $editor) { item in VoiceSnippetEditor(app: app, snippet: item) }
        .alert(app.tr("删除这个片段？", "Delete this snippet?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button(app.tr("删除", "Delete"), role: .destructive) {
                app.saveSnippets(app.snippets.filter { $0.id != item.id })
            }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(app.tr("从片段库移除「\(item.name)」。已展开的最近结果可在「权限与数据」中清除。",
                        "Remove “\(item.name)” from Snippets. Clear any recent expansion in Permissions & Data."))
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }

    private func row(_ item: VoiceSnippet) -> some View {
        HStack(spacing: 10) {
            Toggle(app.tr("语音启用 ", "Enable voice for ") + item.name, isOn: Binding(
                get: { item.enabled }, set: { enabled in
                    var items = app.snippets
                    guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                    items[index].enabled = enabled
                    app.saveSnippets(items)
                }
            )).toggleStyle(.switch).labelsHidden().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.command(chinese: app.preferences.language.usesChinese)).font(.headline)
                    .foregroundStyle(item.enabled ? SettingsTheme.foreground : SettingsTheme.muted)
                    .textSelection(.enabled)
                Text(!item.enabled ? app.tr("仅手动复制", "Copy only")
                     : item.previewFirst || app.preferences.alwaysPreview ? app.tr("先预览", "Preview first")
                     : app.tr("直接插入", "Direct insert"))
                    .font(.caption).foregroundStyle(SettingsTheme.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(copied == item.id ? app.tr("已复制", "Copied") : app.tr("复制", "Copy")) {
                guard !app.busy else { return }
                copyFailed = !app.delivery.copyText(item.text)
                copied = copyFailed ? nil : item.id
            }.disabled(app.busy)
            Button(app.tr("编辑", "Edit")) { editor = item }
            Button { removing = item } label: { Image(systemName: "trash").frame(width: 26, height: 30) }
                .buttonStyle(.borderless).accessibilityLabel(app.tr("删除 ", "Delete ") + item.name)
        }.buttonStyle(SettingsButtonStyle()).padding(.vertical, 12)
    }
}

private struct SnippetTrial: View {
    let app: AppModel
    @State private var voice: PanelDictation?
    @State private var transcript = ""
    @State private var error: String?

    var body: some View {
        SettingsCard(title: app.tr("试口令 · 仅本机预览", "TEST A COMMAND · LOCAL PREVIEW")) {
            HStack {
                TextField(app.tr("输入或试说完整口令", "Type or say the full command"), text: $transcript)
                    .textFieldStyle(.roundedBorder).disabled(voice != nil)
                    .onChange(of: transcript) { error = nil }
                if let voice {
                    PanelDictation.Spirit(dictation: voice)
                    if voice.phase == .recording {
                        Button(app.tr("结束试说", "Finish")) { voice.stop() }
                    } else {
                        Text(voice.phase == .preparing ? app.tr("准备中", "Preparing") : app.tr("识别中", "Transcribing"))
                            .font(.caption)
                    }
                    Button(app.tr("取消", "Cancel")) { cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button { start() } label: { Label(app.tr("试说", "Try speaking"), systemImage: "mic") }
                        .disabled(app.busy || app.activePanelDictation != nil)
                }
            }.buttonStyle(SettingsButtonStyle()).padding(.vertical, 10)
            if let error {
                Text(error).foregroundStyle(SettingsTheme.warning)
            } else if voice == nil, !transcript.isEmpty {
                if let match = VoiceSnippet.match(transcript, in: app.snippets) {
                    Label(match.name, systemImage: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
                    ScrollView {
                        Text(match.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 105).padding(10).background(SettingsTheme.background, in: RoundedRectangle(cornerRadius: 9))
                        .padding(.top, 6)
                } else {
                    Text(app.tr("未匹配已启用的片段，听写时将按普通语句处理。", "No active match. Dictation would treat this as a regular sentence."))
                        .font(.callout).foregroundStyle(SettingsTheme.secondary)
                }
            } else {
                Text(app.tr("这里不会粘贴、复制或覆盖最近结果。试说使用基础模型，不附加词库。",
                            "Testing won't paste, copy or change your latest result. Speech tests omit vocabulary hints."))
                    .font(.caption).foregroundStyle(SettingsTheme.secondary)
            }
        }
        .onDisappear { cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cancel() }
    }

    private func start() {
        let session = app.makePanelDictation()
        voice = session
        transcript = ""
        error = nil
        session.start(onText: { transcript = $0; voice = nil }, onError: { error = $0; voice = nil })
    }

    private func cancel() { voice?.cancel(); voice = nil }
}

struct VoiceSnippetEditor: View {
    let app: AppModel
    @State var snippet: VoiceSnippet
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusName: Bool

    private var isNew: Bool { !app.snippets.contains { $0.id == snippet.id } }

    private var validation: String? {
        if isNew && app.snippets.count >= VoiceSnippet.limit {
            return app.tr("片段已满，请先删除不用的片段。", "Snippet limit reached. Remove an unused snippet first.")
        }
        if !snippet.hasValidName {
            return app.tr("名称限 1–40 字，可用文字、数字、空格和连字符。", "Use 1–40 characters with letters, numbers, spaces or hyphens.")
        }
        if app.snippets.contains(where: { $0.id != snippet.id && $0.key == snippet.key }) {
            return app.tr("已有同名片段，请换个名称。", "This name is in use. Choose another.")
        }
        if !snippet.hasValidText { return app.tr("正文需包含 1–8,000 个字符。", "Enter 1–8,000 characters of text.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? app.tr("新建常用片段", "New snippet") : app.tr("编辑常用片段", "Edit snippet"))
                .font(.title2.weight(.semibold))
            TextField(app.tr("名称，例如「验收模板」", "Name, e.g. weekly report"), text: $snippet.name)
                .textFieldStyle(.roundedBorder).focused($focusName)
            Label(snippet.hasValidName ? snippet.command(chinese: app.preferences.language.usesChinese)
                  : app.tr("口令为「插入我的」加名称", "Say “Insert my” followed by the name"), systemImage: "waveform")
                .font(.headline).foregroundStyle(SettingsTheme.accent).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(app.tr("正文 · 保留空格与换行", "Text · Spaces and line breaks are preserved"))
                Spacer()
                Text("\(snippet.text.count) / 8,000").monospacedDigit()
            }.font(.caption).foregroundStyle(SettingsTheme.secondary)
            TextEditor(text: $snippet.text).font(.body).scrollContentBackground(.hidden)
                .padding(10).frame(height: 154).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(app.tr("片段正文", "Snippet text"))
            Toggle(app.tr("启用语音口令", "Enable voice command"), isOn: $snippet.enabled)
            Toggle(app.tr("插入前先预览", "Preview before inserting"), isOn: Binding(
                get: { snippet.previewFirst || app.preferences.alwaysPreview }, set: { snippet.previewFirst = $0 }
            ))
                .disabled(!snippet.enabled || app.preferences.alwaysPreview)
            Text(app.preferences.alwaysPreview
                 ? app.tr("已开启全局预览，所有片段都会先预览。", "Always preview is on for all snippets.")
                 : app.tr("语音识别可能忽略疑问语气。关闭预览后，匹配的片段会直接尝试粘贴，无法输入时可能复制到剪贴板。",
                          "Speech recognition can miss a questioning tone. With preview off, a match attempts to paste and may fall back to the clipboard."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if let message = validation ?? (saveFailed ? app.storageNotice : nil) {
                Text(message).font(.callout).foregroundStyle(SettingsTheme.warning).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(app.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(app.tr("保存到本机", "Save on this Mac")) {
                    snippet.name = snippet.name.trimmingCharacters(in: .whitespaces)
                    var items = app.snippets
                    if let i = items.firstIndex(where: { $0.id == snippet.id }) { items[i] = snippet }
                    else { items.append(snippet) }
                    if app.saveSnippets(items) { dismiss() } else { saveFailed = true }
                }.disabled(validation != nil).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 510).background(SettingsWindowBackdrop()).foregroundStyle(SettingsTheme.foreground)
            .onAppear { focusName = true }
    }
}
