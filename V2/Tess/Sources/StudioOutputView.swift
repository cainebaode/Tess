import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct StudioOutputView: View {
    let app: AppModel

    var body: some View {
        if let document = app.studio.selected {
            StudioDraftPane(app: app, document: document)
                .id(document.id)
        }
    }
}

private struct StudioDraftPane: View {
    let app: AppModel
    let document: StudioDocument
    private enum Action: Identifiable {
        case history
        case refine(StudioDocument, StudioComposition, APIConfiguration?)
        case publish(StudioDocument, StudioComposition)
        var id: Int {
            switch self {
            case .history: 0
            case .refine: 1
            case .publish: 2
            }
        }
    }
    @State private var action: Action?
    @State private var confirmCopy = false
    @State private var receipt: String?
    @FocusState private var editing: Bool

    var body: some View {
        let draft = StudioComposition(document)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(app.tr("成稿", "Draft")).font(.system(size: 20, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    action = .history
                } label: {
                    Label(app.tr("版本", "Versions"), systemImage: "clock.arrow.circlepath")
                }.buttonStyle(SettingsButtonStyle())
            }
            Picker(app.tr("成稿格式", "Format"), selection: Binding(
                get: { draft.format },
                set: { changeFormat(draft, to: $0) }
            )) {
                Text(app.tr("文稿", "Prose")).tag(StudioComposition.Format.plain)
                Text(app.tr("清单", "Tasks")).tag(StudioComposition.Format.tasks)
                Text(app.tr("反馈", "Feedback")).tag(StudioComposition.Format.feedback)
                Text("Markdown").tag(StudioComposition.Format.markdown)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
                .help(app.tr("按勾选的素材重排。切换前自动保存手稿。", "Rebuild from checked materials. Edits are saved as a version first."))
            HStack(spacing: 6) {
                Image(systemName: draft.edited ? "pencil" : "arrow.triangle.2.circlepath")
                Text(draft.edited ? app.tr("独立编辑", "Independent draft")
                     : app.tr("跟随勾选的素材", "Follows checked materials"))
                Spacer(minLength: 2)
                if draft.edited {
                    Button(app.tr("重新组合", "Rebuild")) { changeFormat(draft, to: draft.format) }
                        .buttonStyle(.link)
                        .help(app.tr("保存当前手稿并恢复自动组合", "Save this draft as a version and rebuild from materials"))
                } else {
                    Text(app.tr("在下方直接编辑", "Edit below")).foregroundStyle(SettingsTheme.muted)
                }
            }.font(.callout).foregroundStyle(SettingsTheme.secondary)
            if draft.needsReview { reviewNotice(app) }
            editor(draft)
            HStack(spacing: 8) {
                Button { action = .refine(document, draft, app.configurations.current) } label: {
                    Label(app.tr("AI 整理", "Refine"), systemImage: "sparkles")
                }.disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer(minLength: 0)
                Button { action = .publish(document, draft) } label: {
                    Label(app.tr("导出", "Export"), systemImage: "square.and.arrow.up")
                }.disabled(draft.imageIDs.isEmpty && draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button {
                    if draft.needsReview { confirmCopy = true } else { copy(draft) }
                } label: {
                    Label(app.tr("复制", "Copy"), systemImage: "doc.on.doc")
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(app.busy || draft.text.isEmpty)
                    .help(app.tr("仅复制当前成稿文字", "Copy draft text only"))
            }.buttonStyle(SettingsButtonStyle())
        }
        .padding(18)
        .background(SettingsTheme.background)
        .foregroundStyle(SettingsTheme.foreground)
        .tint(SettingsTheme.accent)
        .sheet(item: $action) { choice in
            switch choice {
            case .history: StudioHistoryView(app: app, id: document.id)
            case let .refine(original, draft, service): StudioRefineView(app: app, document: original, draft: draft, configuration: service)
            case let .publish(original, draft): StudioPublishView(app: app, document: original, draft: draft)
            }
        }
        .confirmationDialog(app.tr("手稿可能包含已取消勾选的文字。仍复制当前手稿？", "The draft may contain unchecked material. Copy this text anyway?"),
                            isPresented: $confirmCopy, titleVisibility: .visible) {
            Button(app.tr("复制手稿", "Copy draft")) { copy(draft) }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        }
        .task(id: receipt) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            receipt = nil
        }
    }

    private func editor(_ draft: StudioComposition) -> some View {
        VStack(spacing: 0) {
            TextEditor(text: Binding(get: { draft.text }, set: { text in
                guard let current = app.studio.selected, current.id == document.id else { return }
                let latest = StudioComposition(current)
                guard latest.text != text else { return }
                let label = latest.edited ? nil : app.tr("编辑前", "Before editing")
                app.studio.update { latest.replace(&$0, text: text, label: label) }
                receipt = nil
            }))
            .font(.system(size: 16, design: draft.format == .markdown ? .monospaced : .default))
            .lineSpacing(5).scrollContentBackground(.hidden).focused($editing)
            .padding(.horizontal, 13).padding(.top, 16)
            .accessibilityLabel(app.tr("成稿正文", "Draft text"))
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty && !editing {
                    Text(!draft.imageIDs.isEmpty ? app.tr("在这里补充说明，导出时可附上勾选的图片。", "Add a description here. You can include the selected images when exporting.")
                         : draft.edited ? app.tr("在这里继续写…", "Keep writing…")
                         : app.tr("勾选素材，按顺序自动成稿。\n也可以从这里开始写。", "Check materials to build your draft in order, or start typing here."))
                        .font(.system(size: 15)).lineSpacing(5).foregroundStyle(SettingsTheme.muted)
                        .padding(18).allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                if let receipt {
                    Text(receipt).lineLimit(1)
                } else {
                    Text(app.tr("\(draft.text.count) 字", draft.text.count == 1 ? "1 char" : "\(draft.text.count) chars")).monospacedDigit()
                }
                Spacer()
                if !draft.imageIDs.isEmpty {
                    Label(app.tr("附图 \(draft.imageIDs.count)", draft.imageIDs.count == 1 ? "1 image" : "\(draft.imageIDs.count) images"), systemImage: "photo")
                }
            }.font(.caption).foregroundStyle(SettingsTheme.muted).padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(editing ? SettingsTheme.accent : SettingsTheme.border,
                                                             lineWidth: editing ? 1.4 : 1).allowsHitTesting(false)
        }
    }

    private func copy(_ draft: StudioComposition) {
        guard !app.busy, app.studio.selected == document else { return }
        receipt = app.delivery.copyText(draft.text) ? app.tr("已复制成稿文字", "Draft text copied") : app.tr("复制失败", "Copy failed")
    }

    private func changeFormat(_ draft: StudioComposition, to format: StudioComposition.Format) {
        guard app.studio.selected == document else { return }
        editing = false
        if app.studio.update({ draft.compose(&$0, format: format, label: app.tr("重新组合前", "Before rebuilding")) }) {
            receipt = draft.edited && !draft.text.isEmpty ? app.tr("原稿已存入版本", "Previous draft saved in Versions") : nil
        }
    }
}

@MainActor private func reviewNotice(_ app: AppModel) -> some View {
    Label(app.tr("手稿与当前素材不同，可能含已取消勾选的文字。请先核对。", "This draft may include unchecked material. Review it before use."),
          systemImage: "exclamationmark.triangle")
        .font(.callout).foregroundStyle(SettingsTheme.warning)
        .fixedSize(horizontal: false, vertical: true)
}

private struct StudioHistoryView: View {
    let app: AppModel
    let id: UUID
    @State private var selection: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let document = app.studio.selected, document.id == id {
            let draft = StudioComposition(document)
            let versions = document.revisions
            let current = versions.first { $0.id == selection } ?? versions.first
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(app.tr("成稿版本", "Draft versions")).font(.title2.weight(.semibold))
                    Spacer()
                    Button(app.tr("保存当前版本", "Save version")) {
                        guard app.studio.selected == document else { return }
                        app.studio.update { draft.snapshot(&$0, label: app.tr("手动保存", "Saved manually")) }
                        selection = app.studio.selected?.revisions.first?.id
                    }.disabled(draft.text.isEmpty || versions.first?.text == draft.text)
                }
                Text(app.tr("保留最近 \(StudioComposition.versionLimit) 个文字版本。恢复前自动备份当前稿，素材与附图保持不变。",
                            "Keeps the latest \(StudioComposition.versionLimit) text versions. Restoring saves the current draft and keeps your materials and images."))
                    .foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
                if let error = app.studio.error { Text(error).foregroundStyle(SettingsTheme.warning).lineLimit(2) }
                if let current {
                    HStack(spacing: 12) {
                        List(versions, selection: $selection) { version in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(version.label).font(.headline)
                                Text(version.date, format: .dateTime.month().day().hour().minute().second()).font(.caption)
                                Text(version.text).lineLimit(1)
                            }.padding(.vertical, 4)
                        }.frame(width: 195).scrollContentBackground(.hidden)
                            .background(SettingsTheme.sidebar, in: RoundedRectangle(cornerRadius: 12))
                            .onAppear { selection = current.id }
                        draftPreview(current.text)
                    }
                } else {
                    ContentUnavailableView(app.tr("还没有已保存的版本", "No saved versions"), systemImage: "clock.arrow.circlepath")
                }
                HStack {
                    Button(app.tr("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(app.tr("恢复此版本", "Restore version")) {
                        guard let current, app.studio.selected == document else { return }
                        if app.studio.update({ draft.replace(&$0, text: current.text, label: app.tr("恢复前", "Before restoring"), restored: true) }) {
                            dismiss()
                        }
                    }.buttonStyle(.borderedProminent).disabled(current == nil || current?.text == draft.text)
                }
            }.padding(22).frame(width: 655, height: 460).background(SettingsTheme.background)
        }
    }
}

@MainActor private func draftPreview(_ text: String) -> some View {
    ScrollView {
        Text(verbatim: text).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 12))
    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(SettingsTheme.border).allowsHitTesting(false) }
}

private struct StudioRefineView: View {
    let app: AppModel
    let document: StudioDocument
    let draft: StudioComposition
    let configuration: APIConfiguration?
    @Environment(\.dismiss) private var dismiss
    @State private var request = ""
    @State private var proposal: String?
    @State private var warning = false
    @State private var error: String?
    @State private var job: Task<Void, Never>?

    private var allowed: Bool {
        guard let current = app.configurations.current, let configuration else { return false }
        return current.id == configuration.id && current.testStatus == .passed && current.endpoint == configuration.endpoint
            && current.protocolKind == configuration.protocolKind && current.allowsUnauthenticatedLocal == configuration.allowsUnauthenticatedLocal
            && current.modelID == configuration.modelID && current.workspaceID == configuration.workspaceID
            && current.credentialID == configuration.credentialID && current.testedAt == configuration.testedAt
            && app.studio.selected == document
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(app.tr("AI 整理成稿", "Refine draft")).font(.title2.weight(.semibold))
            if let configuration, configuration.testStatus == .passed {
                let receiver = configuration.receiver + (configuration.endpoint?.port.map { ":\($0)" } ?? "")
                Label("\(receiver)  ·  \(configuration.name)  ·  \(configuration.modelID)", systemImage: "arrow.up.forward.app")
                    .font(.headline).lineLimit(2).textSelection(.enabled)
                    .help(configuration.endpoint?.absoluteString ?? receiver)
                if draft.needsReview { reviewNotice(app) }
                if let proposal {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading) {
                            Text(app.tr("原稿", "Original")).font(.headline)
                            draftPreview(draft.text)
                        }
                        VStack(alignment: .leading) {
                            Text(app.tr("建议稿", "Suggestion")).font(.headline)
                            draftPreview(proposal)
                        }
                    }
                    Text(warning ? app.tr("数字、条件、术语或篇幅可能已变化。请对照原稿核实。", "Check numbers, conditions, terms and length against the original.")
                         : app.tr("采用前请核对内容。原稿会保留在版本中。", "Review the suggestion. Your original will remain in Versions."))
                        .foregroundStyle(warning ? SettingsTheme.warning : SettingsTheme.secondary)
                } else {
                    Text(app.tr("发送下方成稿和整理要求，不附图片、录音或版本记录。", "Only the draft below and your instructions are sent. No images, audio or version history."))
                        .foregroundStyle(SettingsTheme.secondary)
                    draftPreview(draft.text)
                    HStack(spacing: 8) {
                        Text(app.tr("整理要求", "Instructions")).font(.headline)
                        Spacer()
                        Button(app.tr("精简", "Shorten")) {
                            request = app.tr("删去重复内容，保留事实、数字和限制条件，写成简洁自然的短文。", "Remove repetition. Keep facts, numbers and constraints. Write concise prose.")
                        }
                        Button(app.tr("周报", "Weekly report")) {
                            request = app.tr("按本周进展、遇到的问题、下一步安排整理成周报。略去没有材料的部分。", "Write a weekly report covering progress, issues and next steps. Omit sections with no supporting material.")
                        }
                        Button(app.tr("行动清单", "Action items")) {
                            request = app.tr("将明确要做的事列成待办清单，保留已提到的负责人和期限。", "List confirmed action items as a checklist, retaining any stated owners and deadlines.")
                        }
                    }.buttonStyle(SettingsButtonStyle()).disabled(job != nil)
                    TextField(app.tr("例如，改成简短的项目周报，保留日期和金额", "E.g. write a brief weekly report, keeping dates and amounts"), text: $request, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...4).disabled(job != nil)
                    if draft.text.count > StudioComposition.serviceLimit || request.count > StudioComposition.instructionLimit {
                        Text(app.tr("成稿最多 16,000 字，要求最多 2,000 字。请缩短后重试。", "Limit the draft to 16,000 characters and instructions to 2,000."))
                            .foregroundStyle(SettingsTheme.warning)
                    }
                }
                if !allowed {
                    Text(app.tr("稿件或服务已变化，请重新打开并核对。", "The draft or service changed. Reopen this view to review it again."))
                        .foregroundStyle(SettingsTheme.warning)
                } else if let error {
                    Text(error).foregroundStyle(SettingsTheme.warning).lineLimit(2)
                }
                HStack(spacing: 12) {
                    Button(app.tr("取消", "Cancel")) { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if job != nil {
                        ProgressView().controlSize(.small)
                        Text(app.tr("正在整理…", "Refining…"))
                    } else if let proposal {
                        Button(app.tr("修改要求", "Edit instructions")) { self.proposal = nil }
                        Button(app.tr("采用建议", "Apply suggestion")) {
                            guard allowed else { return }
                            if app.studio.update({ draft.replace(&$0, text: proposal, label: app.tr("AI 整理前", "Before AI refinement")) }) {
                                dismiss()
                            } else { error = app.studio.error }
                        }.disabled(!allowed || draft.text == proposal).buttonStyle(.borderedProminent)
                    } else {
                        Button(app.tr("确认发送文字", "Send text")) { send(configuration) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!allowed || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                      || request.count > StudioComposition.instructionLimit || draft.text.count > StudioComposition.serviceLimit)
                    }
                }
            } else {
                ContentUnavailableView(app.tr("文字服务尚未就绪", "Text service unavailable"), systemImage: "network",
                                       description: Text(app.tr("请先配置并测试文字服务。组合、编辑及导出可直接在本机使用。",
                                                                "Configure and test a text service first. Local editing and export are available now.")))
                HStack {
                    Button(app.tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(app.tr("打开文字模型设置", "Open text settings")) { dismiss(); app.showSettings(.text) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(22).frame(width: 680, height: 505)
        .background(SettingsTheme.background)
        .onDisappear { cancel() }
        .onChange(of: allowed) { _, allowed in if !allowed { cancel() } }
    }

    private func cancel() {
        job?.cancel()
        job = nil
    }

    private func send(_ configuration: APIConfiguration) {
        guard allowed, job == nil else { return }
        error = nil
        let goal = request
        job = Task { @MainActor in
            defer { if !Task.isCancelled { job = nil } }
            do {
                guard allowed, !Task.isCancelled else { return }
                let key = try app.configurations.apiKey(for: configuration)
                guard allowed, !Task.isCancelled else { return }
                let result = try await draft.refine(using: app.textService, configuration: configuration, key: key, request: goal)
                guard allowed, !Task.isCancelled else { return }
                warning = !TextService.safetyWarnings(original: draft.text, candidate: result, mode: .list).isEmpty
                proposal = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = app.tr("整理未完成，原稿未变。请检查文字服务后重试。", "Could not refine this draft. Check the service and retry. Your draft is unchanged.")
            }
        }
    }
}

private struct StudioPublishView: View {
    let app: AppModel
    let document: StudioDocument
    let draft: StudioComposition
    @Environment(\.dismiss) private var dismiss
    @State private var pdf = false
    @State private var attachImages = true
    @State private var presentation: StudioPublication?
    @State private var pdfBytes: Data?
    @State private var error: String?
    @State private var saved: URL?

    private var stale: Bool { app.studio.selected != document }
    private var images: [UUID] { attachImages ? draft.imageIDs : [] }
    private var empty: Bool { images.isEmpty && draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(app.tr("导出预览", "Export preview")).font(.title2.weight(.semibold))
                Spacer()
                Picker(app.tr("文件类型", "File type"), selection: $pdf) {
                    Text("Markdown").tag(false)
                    Text("PDF").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                    .disabled(saved != nil)
            }
            if draft.needsReview { reviewNotice(app) }
            if !draft.imageIDs.isEmpty {
                Toggle(app.tr("附上勾选的 \(draft.imageIDs.count) 张图片", draft.imageIDs.count == 1
                              ? "Include the checked image" : "Include \(draft.imageIDs.count) checked images"), isOn: $attachImages)
                    .disabled(saved != nil || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(pdf ? app.tr("按正文和附图的顺序排版，保留原始文字。", "Text appears first, followed by images in order.")
                 : app.tr("目录包含 draft.md 与下方附图。外部图片和 HTML 标签按文字处理。", "The folder contains draft.md and the images below. External images and HTML are treated as text."))
                .font(.callout).foregroundStyle(SettingsTheme.secondary)
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            if stale {
                Text(app.tr("文稿已变化，请重新预览。", "The draft changed. Reopen this preview.")).foregroundStyle(SettingsTheme.warning)
            } else if let error {
                Text(error).foregroundStyle(SettingsTheme.warning)
            }
            HStack {
                Button(saved == nil ? app.tr("取消", "Cancel") : app.tr("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let saved {
                    Text(saved.lastPathComponent).lineLimit(1).foregroundStyle(SettingsTheme.secondary)
                    Button(app.tr("在访达中显示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                } else {
                    Button(pdf ? app.tr("保存 PDF…", "Save PDF…") : app.tr("导出图文目录…", "Export folder…")) { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(stale || empty || presentation == nil || (pdf && pdfBytes == nil))
                }
            }
        }
        .padding(22).frame(width: 630, height: 525)
        .background(SettingsTheme.background)
        .task(id: [attachImages, pdf]) { await prepare() }
    }

    @ViewBuilder private var preview: some View {
        if pdf, let pdfBytes {
            StudioPDFPreview(data: pdfBytes)
        } else if !pdf, let presentation {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: presentation.markdown).font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(presentation.images.indices, id: \.self) { index in
                        if let image = NSImage(data: presentation.images[index]) {
                            Text(presentation.fileName(index)).font(.caption)
                            Image(nsImage: image).resizable().scaledToFit()
                        }
                    }
                }.padding(16)
            }
        } else if error == nil {
            ProgressView(app.tr("正在准备预览…", "Preparing preview…"))
        } else {
            Image(systemName: "exclamationmark.triangle").font(.title)
        }
    }

    private func prepare() async {
        presentation = nil
        pdfBytes = nil
        error = nil
        guard !empty else { return }
        let urls = images.map(app.studio.imageURL)
        let body = draft.text
        let renderPDF = pdf
        let job = Task.detached(priority: .userInitiated) {
            let publication = try StudioPublication(text: body, urls: urls)
            return (publication, renderPDF ? try publication.pdf() : nil)
        }
        do {
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            presentation = result.0
            pdfBytes = result.1
        } catch {
            guard !Task.isCancelled else { return }
            self.error = app.tr("预览失败，请检查附图或取消附图后重试。", "Preview failed. Check your images or try without them.")
        }
    }

    private func save() {
        guard !stale, let presentation, presentation.images.count == images.count else { return }
        do {
            if pdf {
                guard let pdfBytes else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.pdf]
                panel.nameFieldStringValue = "Tess.pdf"
                guard panel.runModal() == .OK, let url = panel.url, !stale else { return }
                try pdfBytes.write(to: url, options: .atomic)
                saved = url
            } else {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                panel.prompt = app.tr("导出到此处", "Export here")
                guard panel.runModal() == .OK, let url = panel.url, !stale else { return }
                saved = try presentation.exportMarkdown(to: url)
            }
            error = nil
        } catch {
            self.error = app.tr("未能写入，请检查存储空间与目录权限。", "Could not write the export. Check disk space and folder permissions.")
        }
    }
}

private struct StudioPDFPreview: NSViewRepresentable {
    let data: Data
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
