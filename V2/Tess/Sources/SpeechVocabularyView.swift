import SwiftUI

struct SpeechVocabularyView: View {
    var app: AppModel

    var body: some View {
        VStack(spacing: 18) {
            SettingsCard(title: app.tr("项目词库", "PROJECT VOCABULARY")) {
                projectPicker
                VocabularyFields(app: app, projectID: app.vocabularyProjects.selectedID)
                    .id(app.vocabularyProjects.selectedID)
            }
            SpeechLearningSettings(app: app)
            correctionSettings
        }
    }

    @State private var naming = false
    @State private var name = ""
    @State private var deleting: VocabularyProject?

    private var projectPicker: some View {
        let library = app.vocabularyProjects
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker(app.tr("当前词库", "Active vocabulary"), selection: Binding(
                    get: { app.vocabularyProjects.selectedID }, set: { id in
                        var next = app.vocabularyProjects
                        next.selectedID = id
                        app.saveProjects(next)
                    }
                )) {
                    Text(app.tr("默认词库", "Default vocabulary")).tag(nil as UUID?)
                    ForEach(library.projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }.labelsHidden().lineLimit(1)
                Button(app.tr("新建词库…", "New vocabulary…")) { name = ""; naming = true }
                    .buttonStyle(SettingsButtonStyle()).disabled(naming)
                if let project = library.selected {
                    Button(role: .destructive) { deleting = project } label: {
                        Image(systemName: "trash").frame(width: 30, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.borderless).help(app.tr("删除当前词库", "Delete active vocabulary"))
                        .accessibilityLabel(app.tr("删除当前词库", "Delete active vocabulary"))
                }
            }
            if naming {
                let project = VocabularyProject(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                vocabulary: SpeechVocabulary())
                let next = VocabularyProjects(projects: library.projects + [project], selectedID: project.id)
                HStack {
                    TextField(app.tr("新项目名称", "Project name"), text: $name).textFieldStyle(.roundedBorder)
                    Button(app.tr("取消", "Cancel")) { naming = false }.buttonStyle(SettingsButtonStyle())
                    Button(app.tr("创建并切换", "Create & switch")) {
                        if library == app.vocabularyProjects, app.saveProjects(next) { naming = false }
                    }.buttonStyle(.borderedProminent).disabled(!next.isValid)
                }
                if !name.isEmpty && !next.isValid {
                    Text(app.tr("请使用不重复的名称，限 1–40 字。", "Use a unique name of 1–40 characters."))
                        .font(.caption).foregroundStyle(SettingsTheme.warning)
                }
            }
            Text(app.tr("下次录音只用当前词库。每个项目单独启用，纠正记忆由所有项目共用。",
                        "Only this vocabulary applies to the next recording. Each has its own switch. Learned corrections are shared."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .confirmationDialog(app.tr("删除「\(deleting?.name ?? "")」及其中的所有词条和场景？",
                                   "Delete “\(deleting?.name ?? "")” and all its words and scene hints?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { project in
            Button(app.tr("删除词库", "Delete vocabulary"), role: .destructive) {
                var next = app.vocabularyProjects
                guard next.selected == project else { return }
                next.projects.removeAll { $0.id == project.id }
                next.selectedID = nil
                app.saveProjects(next)
            }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        }
    }
}

private struct VocabularyFields: View {
    var app: AppModel
    let projectID: UUID?
    @State private var importing = false
    @State private var editingWord: SpeechWord?
    @State private var query = ""
    @State private var removed: (word: SpeechWord, index: Int)?
    @State private var restoreFailed = false

    private var visibleWords: [SpeechWord] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return vocabulary.words.filter { word in
            search.isEmpty || ([word.spelling, word.meaning] + word.aliases).contains { $0.localizedStandardContains(search) }
        }
    }

    private func remove(_ word: SpeechWord) {
        var next = vocabulary
        guard isCurrent, let index = next.words.firstIndex(of: word) else { return }
        next.words.remove(at: index)
        if app.saveVocabulary(next) { removed = (word, index); restoreFailed = false }
    }

    private func undoRemoval() {
        guard isCurrent, let removed else { return }
        var next = vocabulary
        next.words.insert(removed.word, at: min(removed.index, next.words.count))
        if app.saveVocabulary(next) { self.removed = nil; restoreFailed = false; query = "" }
        else { restoreFailed = true }
    }
    private var isCurrent: Bool { projectID == app.vocabularyProjects.selectedID }
    private var vocabulary: SpeechVocabulary { app.currentVocabulary }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(app.tr("使用常用词与场景提示", "Use vocabulary and scene hints"), isOn: Binding(
                get: { vocabulary.enabled }, set: { value in
                    guard isCurrent else { return }
                    var next = vocabulary; next.enabled = value; _ = app.saveVocabulary(next)
                }
            )).toggleStyle(.switch).padding(.vertical, 12)
            Text(app.tr("本地 Qwen 会参考标准写法和场景，也可能影响其他词。误写只作校正候选。",
                        "Local Qwen uses spellings and scene hints, which can also affect other words. Variants only suggest corrections."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if app.asr.selectedModel == .whisper {
                Text(app.tr("Whisper 暂不使用词汇提示；下方的文字校正仍可使用。", "Whisper does not use vocabulary hints. Text correction below is still available."))
                    .font(.caption).foregroundStyle(SettingsTheme.warning)
            }
            TextField(app.tr("可选场景，例如：正在讨论产品需求（最多 240 字）", "Optional scene, e.g. discussing product requirements (240 characters)"), text: Binding(
                get: { vocabulary.scene }, set: { value in
                    guard isCurrent else { return }
                    var next = vocabulary; next.scene = String(value.prefix(240)); _ = app.saveVocabulary(next)
                }
            )).textFieldStyle(.roundedBorder).padding(.vertical, 10)
            HStack {
                Button(app.tr("添加常用词…", "Add word…")) { editingWord = SpeechWord() }
                    .buttonStyle(SettingsButtonStyle()).disabled(vocabulary.words.count >= SpeechVocabulary.wordLimit)
                Button(app.tr("批量导入…", "Import words…")) { importing = true }
                    .buttonStyle(SettingsButtonStyle())
                Spacer()
                Text("\(vocabulary.words.count) / \(SpeechVocabulary.wordLimit)").font(.caption).foregroundStyle(SettingsTheme.muted)
            }.padding(.bottom, 10)
            if vocabulary.words.count >= 6 || !query.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField(app.tr("搜索常用词、释义或误写", "Search words, meanings or variants"), text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).accessibilityLabel(app.tr("清空搜索", "Clear search"))
                    }
                }.padding(9).background(SettingsTheme.background, in: RoundedRectangle(cornerRadius: 9)).padding(.bottom, 8)
                if visibleWords.isEmpty {
                    Text(app.tr("没有匹配的词条，可清空搜索或添加常用词。", "No matches. Clear the search or add a word."))
                        .foregroundStyle(SettingsTheme.secondary).padding(.vertical, 6)
                }
            }
            if let removed {
                HStack {
                    Text(restoreFailed ? app.tr("无法恢复，请检查重复词或词库容量。", "Check for duplicate words or a full vocabulary.")
                         : app.tr("已删除 ", "Removed ") + removed.word.spelling).lineLimit(1)
                    Spacer()
                    Button(app.tr("撤销", "Undo")) { undoRemoval() }.buttonStyle(SettingsButtonStyle())
                }.font(.callout).padding(.vertical, 6)
            }
            ForEach(visibleWords) { word in
                HStack(spacing: 10) {
                    Toggle(word.spelling, isOn: Binding(get: { word.enabled }, set: { enabled in
                        guard isCurrent, vocabulary.words.contains(word) else { return }
                        var next = word; next.enabled = enabled; _ = app.saveWord(next)
                    })).toggleStyle(.checkbox).frame(width: 130, alignment: .leading)
                    Text(word.meaning).font(.caption).foregroundStyle(SettingsTheme.secondary)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button(app.tr("编辑", "Edit")) { editingWord = word }
                        .buttonStyle(SettingsButtonStyle())
                    Button { remove(word) } label: {
                        Image(systemName: "trash").frame(width: 30, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.borderless).help(app.tr("删除词条", "Delete word"))
                        .accessibilityLabel(app.tr("删除 ", "Delete ") + word.spelling)
                }.padding(.vertical, 6)
            }
            Text(app.tr("示例：PRD · 产品需求文档 · 常见误写 PLD、P R D。提示最多 2,000 字，优先使用列表前面的词条。",
                        "Example: PRD · Product requirements document · Mistaken spellings PLD, P R D. Hints use up to 2,000 characters, in list order."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).padding(.bottom, 8)
        }
        .sheet(item: $editingWord) { word in SpeechWordEditor(app: app, word: word) }
        .sheet(isPresented: $importing) {
            VocabularyImportView(app: app, projectID: projectID) { query = ""; removed = nil }
        }
    }
}

private extension SpeechVocabularyView {
    var correctionSettings: some View {
        SettingsCard(title: app.tr("结束后的上下文校正", "CONTEXT CORRECTION AFTER RECORDING")) {
            Text(app.tr("默认关闭。开启后，转写文本、相关词条与场景会发送给你配置的文字服务；音频仍留在本机。校正与所选模板合并为一次请求，等待最多 8 秒，失败时使用原文。",
                        "Off by default. Sends the transcript, relevant words and scene to your text service; audio stays local. Correction and your template share one request, with an 8-second limit and original-text fallback."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
            ForEach(TextMode.allCases) { mode in
                Toggle(mode == .raw ? app.tr("Fn 基础听写", "Fn dictation") : app.tr(mode.title, mode.englishTitle), isOn: Binding(
                    get: { app.preferences.correctsContext(for: mode) }, set: { enabled in
                        var modes = app.preferences.contextCorrectionModes ?? []
                        modes.removeAll { $0 == mode }
                        if enabled { modes.append(mode) }
                        app.preferences.contextCorrectionModes = modes; app.savePreferences()
                    }
                )).toggleStyle(.switch).padding(.vertical, 5)
            }
            if app.configurations.current?.testStatus != .passed {
                Button(app.tr("配置并测试文字服务", "Configure and test a text service")) { app.showSettings(.text) }
                    .buttonStyle(SettingsButtonStyle()).padding(.vertical, 10)
            }
        }
    }
}

private struct VocabularyImportView: View {
    let app: AppModel
    let projectID: UUID?
    let didImport: () -> Void
    @State private var source = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private func label(_ status: VocabularyImport.Status) -> String {
        switch status {
        case .ready: app.tr("可导入", "Ready")
        case .duplicate: app.tr("写法重复", "Duplicate")
        case .conflict: app.tr("误写冲突", "Variant conflict")
        case .invalid: app.tr("格式或长度不符", "Invalid format or length")
        case .full: app.tr("已达 50 词上限", "50-word limit")
        }
    }

    var body: some View {
        let vocabulary = app.currentVocabulary
        let project = app.vocabularyProjects.selected?.name ?? app.tr("默认词库", "Default vocabulary")
        let oversized = source.count > 64_000
        let preview = VocabularyImport(oversized ? "" : source, into: vocabulary)
        let additions = preview.additions
        return VStack(alignment: .leading, spacing: 12) {
            Text(app.tr("导入到「\(project)」", "Import into “\(project)”"))
                .font(.title2.weight(.semibold)).lineLimit(1)
            Text(app.tr("每行一个词，也可从表格粘贴三列，用 Tab 分隔。释义和误写可留空，多个误写用逗号分隔。",
                        "Paste one word per line or three tab-separated columns. Meaning and variants are optional. Separate variants with commas."))
                .fixedSize(horizontal: false, vertical: true)
            Text(app.tr("标准写法  ⇥  释义  ⇥  误写\nPRD  ⇥  产品需求文档  ⇥  PLD, P R D",
                        "Spelling  ⇥  Meaning  ⇥  Variants\nPRD  ⇥  Product requirements  ⇥  PLD, P R D"))
                .font(.system(.caption, design: .monospaced)).foregroundStyle(SettingsTheme.secondary)
            TextEditor(text: $source).font(.body).scrollContentBackground(.hidden)
                .accessibilityLabel(app.tr("待导入词条", "Words to import"))
                .padding(8).frame(height: 118).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 10))
                .onChange(of: source) { error = nil }
            HStack {
                Text(app.tr("导入预览", "Preview")).font(.headline)
                if !vocabulary.enabled {
                    Text(app.tr("导入后需启用词库", "Enable vocabulary after import"))
                        .font(.caption).foregroundStyle(SettingsTheme.warning)
                }
                Spacer()
                let skipped = preview.rows.count - additions.count
                Text(app.tr("将跳过 \(skipped) 行", "\(skipped) skipped"))
                Text("\(vocabulary.words.count + additions.count) / \(SpeechVocabulary.wordLimit)").monospacedDigit()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(preview.rows) { row in
                        HStack(spacing: 10) {
                            Text("\(row.id)").monospacedDigit().foregroundStyle(SettingsTheme.secondary)
                            let values = [row.word.spelling, row.word.meaning, row.word.aliases.joined(separator: ", ")]
                            let summary = values.filter { !$0.isEmpty }.joined(separator: "  ·  ")
                            Text(summary).lineLimit(2).help(summary).frame(maxWidth: .infinity, alignment: .leading)
                            Text(label(row.status)).fixedSize()
                                .foregroundStyle(row.status == .ready ? SettingsTheme.accent : SettingsTheme.warning)
                        }
                    }
                }.padding(10)
            }.frame(height: 155).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 10))
            Text(oversized ? app.tr("请分批粘贴，每次最多 64,000 字。", "Paste up to 64,000 characters at a time.")
                 : error ?? app.tr("按行导入，保留已有词条。标准写法最多 64 字，释义 160 字，误写最多 8 个、每个 80 字。",
                                   "Existing words are kept. Each row allows 64 characters for spelling, 160 for meaning and 8 variants of 80 characters each."))
                .font(.caption).foregroundStyle(oversized || error != nil ? SettingsTheme.warning : SettingsTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(app.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(app.tr("导入 \(additions.count) 条", "Import \(additions.count)")) {
                    guard app.vocabularyProjects.selectedID == projectID, app.currentVocabulary == vocabulary else {
                        error = app.tr("词库已变化，请重新预览。", "Vocabulary changed. Review the preview again.")
                        return
                    }
                    var next = vocabulary
                    next.words += additions
                    guard app.saveVocabulary(next) else {
                        error = app.storageNotice ?? app.tr("导入未保存，请重试。", "Could not save. Try again.")
                        return
                    }
                    didImport()
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(additions.isEmpty)
            }
        }.padding(22).frame(width: 560)
            .background(SettingsWindowBackdrop()).foregroundStyle(SettingsTheme.foreground)
    }
}

struct SpeechWordEditor: View {
    var app: AppModel
    @State var word: SpeechWord
    @State private var projectID: UUID?
    @State private var original: SpeechWord?
    @State private var aliases: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, word: SpeechWord) {
        self.app = app
        _word = State(initialValue: word)
        _projectID = State(initialValue: app.vocabularyProjects.selectedID)
        _original = State(initialValue: app.currentVocabulary.words.first { $0.id == word.id })
        _aliases = State(initialValue: word.aliases.joined(separator: ", "))
    }

    private var stale: Bool {
        app.vocabularyProjects.selectedID != projectID || app.currentVocabulary.words.first { $0.id == word.id } != original
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(app.tr("常用词", "Personal word") + " · " + (app.vocabularyProjects.selected?.name ?? app.tr("默认词库", "Default vocabulary")))
                .font(.title2.weight(.semibold)).lineLimit(1)
            TextField(app.tr("标准写法（例如 PRD）", "Standard spelling (e.g. PRD)"), text: $word.spelling)
            TextField(app.tr("释义或使用场景（可选）", "Meaning or context (optional)"), text: $word.meaning)
            TextField(app.tr("常见误写，用逗号分隔（可选）", "Mistaken spellings, comma-separated (optional)"), text: $aliases)
            Text(app.tr("保存前确认写法与释义。仅在你启用词库后使用；误写不是无条件替换规则。",
                        "Confirm the spelling and meaning. Used only when vocabulary is enabled; mistaken spellings are not unconditional replacement rules."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if stale {
                Text(app.tr("词库已切换或词条已更改，请重新打开编辑。", "The active vocabulary or word has changed. Reopen the editor."))
                    .font(.caption).foregroundStyle(SettingsTheme.warning)
            } else if let error { Text(error).font(.caption).foregroundStyle(SettingsTheme.warning) }
            HStack {
                Button(app.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(app.tr("保存", "Save")) {
                    guard !stale else { return }
                    word.spelling = word.spelling.trimmingCharacters(in: .whitespacesAndNewlines)
                    word.meaning = word.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
                    word.aliases = aliases.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if app.saveWord(word) { dismiss() }
                    else { error = app.storageNotice ?? app.tr("写法需唯一且不超过 64 字，释义最多 160 字；最多 8 个误写，每个不超过 80 字。", "Use a unique spelling up to 64 characters, meaning up to 160, and up to 8 mistaken spellings of 80 characters each.") }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(stale)
            }.buttonStyle(SettingsButtonStyle())
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 500)
            .background(SettingsWindowBackdrop()).foregroundStyle(SettingsTheme.foreground)
    }
}
