import SwiftUI

struct ResultView: View {
  @Bindable var app: AppModel
  private enum Review: Hashable { case output, original, compare }
  private enum Decision { case clear, restore, process }
  @State private var review: Review = .output
  @State private var decision: Decision?
  @State private var rememberingWord: SpeechWord?
  @State private var newSnippet: VoiceSnippet?
  @State private var copyReceipt: UUID?
  @FocusState private var editingDraft: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if !app.preferences.completedOnboarding {
      OnboardingView(app: app)
    } else {
      GeometryReader { proxy in
        VStack(alignment: .leading, spacing: 16) {
          header
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              LocalStorageNotice(app: app)
              if app.showingManualInput {
                manualInput(height: max(175, proxy.size.height - 350))
              } else if app.isImageOnlyResult {
                screenshotCard
              } else if let item = app.result {
                result(item, height: max(160, proxy.size.height - (item.imageName == nil ? 350 : 505)))
              } else {
                emptyResult
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
              .padding(.vertical, 3)
          }
          .id(app.result?.id)
          .id(app.showingManualInput)
          .scrollBounceBehavior(.basedOnSize)
          footer
        }
        .frame(maxWidth: 1000).padding(.horizontal, 28).padding(.bottom, 22).padding(.top, 26)
        .frame(maxWidth: .infinity)
      }
      .background(SettingsWindowBackdrop().ignoresSafeArea())
      .foregroundStyle(SettingsTheme.foreground)
      .tint(SettingsTheme.accent)
      .onChange(of: app.result?.id) { _, _ in
        review = .output
        decision = nil
        copyReceipt = nil
      }
      .onChange(of: app.result?.output) { _, _ in copyReceipt = nil }
      .onChange(of: app.showingManualInput) { _, _ in copyReceipt = nil; decision = nil }
      .onChange(of: review) { _, _ in copyReceipt = nil }
      .onChange(of: app.busy) { _, busy in if busy { decision = nil; copyReceipt = nil } }
      .task(id: copyReceipt) {
        guard let token = copyReceipt else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        if token == copyReceipt { copyReceipt = nil }
      }
      .sheet(item: $rememberingWord) { word in SpeechWordEditor(app: app, word: word) }
      .sheet(item: $newSnippet) { snippet in VoiceSnippetEditor(app: app, snippet: snippet) }
      .confirmationDialog(decisionTitle, isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
                          titleVisibility: .visible, presenting: decision) { choice in
        Button(decisionLabel(choice), role: .destructive) {
          guard !app.busy else { return }
          switch choice {
          case .clear: app.clearTemporaryContent()
          case .restore: review = .output; app.useOriginal()
          case .process: review = .output; app.reprocess()
          }
        }
        Button(app.tr("取消", "Cancel"), role: .cancel) {}
      }
    }
  }

  private var decisionTitle: String {
    switch decision {
    case .clear: app.tr("清除本机暂存的结果、草稿和截图？此操作无法撤销。", "Clear temporary results, drafts and screenshots on this Mac? This cannot be undone.")
    case .restore: app.tr("用原文替换当前结果？现有修改将丢失。", "Replace the current result with the original? Your edits will be lost.")
    case .process: app.tr("重新处理将从原文开始，替换当前结果和修改。", "Reprocess the original and replace the current result, including your edits?")
    case nil: ""
    }
  }

  private func decisionLabel(_ choice: Decision) -> String {
    switch choice {
    case .clear: app.tr("清除暂存内容", "Clear temporary content")
    case .restore: app.tr("恢复原文", "Restore original")
    case .process: app.tr("重新处理", "Reprocess")
    }
  }

  private var header: some View {
    HStack(spacing: 12) {
      Button { app.showStudio() } label: {
        Label(app.tr("返回工作台", "Back to Studio"), systemImage: "chevron.left")
      }
      Divider().frame(height: 28)
      VStack(alignment: .leading, spacing: 4) {
        Text(app.showingManualInput ? app.tr("文字草稿", "Text draft") : app.tr("最近结果", "Latest result"))
          .font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
        if app.showingManualInput {
          Text(app.tr("草稿在本机暂存 24 小时", "Drafts stay on this Mac for 24 hours"))
            .font(.caption).foregroundStyle(SettingsTheme.secondary)
        } else if let item = app.result {
          HStack(spacing: 6) {
            Text(item.createdAt, style: .time).monospacedDigit()
            Text("·").accessibilityHidden(true)
            Text(app.tr("本机暂存 24 小时", "Kept locally for 24 hours"))
          }.font(.caption).foregroundStyle(SettingsTheme.secondary)
        } else {
          Text(app.tr("查看、修改或复制上一次结果", "Review, edit or copy the latest result"))
            .font(.caption).foregroundStyle(SettingsTheme.secondary)
        }
      }
      Spacer(minLength: 4)
      if app.showingManualInput {
        Button { app.closeManualInput() } label: {
          Label(app.tr("返回结果", "Back to result"), systemImage: "chevron.left")
        }.disabled(app.busy)
      } else {
        Button { app.startRecording() } label: { Label(app.tr("听写", "Dictate"), systemImage: "mic") }.disabled(app.busy)
        Button { app.takeScreenshot() } label: { Label(app.tr("截图", "Capture"), systemImage: "viewfinder") }.disabled(app.busy)
        Button { app.newText() } label: {
          Label(!app.manualText.isEmpty ? app.tr("继续草稿", "Resume draft") : app.tr("粘贴文字", "Paste text"), systemImage: "doc.on.clipboard")
        }.disabled(app.busy)
      }
      Button { app.openSettings?() } label: {
        Label(app.tr("设置", "Settings"), systemImage: "gearshape").labelStyle(.iconOnly)
      }.help(app.tr("设置", "Settings"))
    }.buttonStyle(SettingsButtonStyle())
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !app.status.isEmpty, !app.showingManualInput || app.busy || app.storageNotice != nil {
        HStack(spacing: 8) {
          if app.busy { ProgressView().controlSize(.small) }
          else { Image(systemName: "info.circle").accessibilityHidden(true) }
          Text(app.status).textSelection(.enabled).lineLimit(3).help(app.status)
        }.font(.callout).foregroundStyle(SettingsTheme.secondary)
      }
      if app.canRetryTranscription && !app.canRetryStudioTake {
        Button(app.tr("重试识别（录音仅在内存保留 10 分钟）", "Retry transcription (audio kept in memory for 10 minutes)")) { app.retryTranscription() }
          .buttonStyle(SettingsButtonStyle())
      }
      if app.result != nil || app.busy || !app.manualText.isEmpty || app.showingManualInput {
        Divider()
        HStack(spacing: 10) {
          if app.busy {
            Button(app.tr("取消", "Cancel")) { app.cancel() }.keyboardShortcut(.cancelAction)
          } else {
            Button { decision = .clear } label: {
              Label(app.tr("清除…", "Clear…"), systemImage: "trash")
            }.help(app.tr("清除暂存的结果、草稿和截图", "Clear temporary results, drafts and screenshots"))
          }
          Spacer()
          if app.showingManualInput {
            Button(app.tr("加入工作台", "Add to Studio")) {
              if !app.addToStudio(kind: .text, text: app.manualText) { app.showStudio() }
            }.disabled(app.busy || app.manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              .help(app.tr("在本机文稿中长期保留这段文字", "Keep this text in a local document"))
            Button(app.tr("预览结果", "Preview result")) { app.processManual() }
              .keyboardShortcut(.return, modifiers: .command)
              .buttonStyle(.borderedProminent).controlSize(.large)
              .disabled(app.manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || exceedsLimit || app.busy)
              .help(app.tr("预览结果  ⌘↩", "Preview result  ⌘↩"))
          } else if let item = app.result {
            resultActions(item)
          }
        }.buttonStyle(SettingsButtonStyle())
      }
    }
  }

  private var emptyResult: some View {
    VStack(spacing: 16) {
      TessMascot(height: 138)
      Text(app.tr("从一句话开始", "Start with a thought")).font(.system(size: 25, weight: .semibold))
      Text(app.tr("听写或粘贴文字后，可以在这里对照原文、修改和复制。\n最近一次结果在本机最多保留 24 小时。",
                  "Dictate or paste text to review, edit and copy it here.\nThe latest result stays on this Mac for up to 24 hours."))
        .multilineTextAlignment(.center).lineSpacing(4).foregroundStyle(SettingsTheme.secondary)
      SettingsCard(title: app.tr("基础听写", "DICTATION")) {
        if !app.asr.isReady(app.asr.selectedModel) {
          SettingsRow(title: app.tr("语音模型尚未就绪", "A speech model is needed"), description: app.tr("截图和粘贴文字仍可使用。", "Screenshots and pasted text remain available.")) {
            Button(app.tr("下载模型", "Get a model")) { app.showSettings(.speech) }.buttonStyle(SettingsButtonStyle())
          }
        } else {
          let key = app.preferences.bindings[.record]
          SettingsRow(title: app.tr("先点一下目标输入框", "Click the destination field first"),
                      description: key?.isFn == true && !app.hotkeys.fnEnabled
                      ? app.tr("Fn 尚未启用，请检查快捷键设置。", "Enable Fn in Shortcuts first.")
                      : key.map { key in
                        app.preferences.holdToRecord
                        ? app.tr("按住 \(key.label) 说话，松开结束。", "Hold \(key.label) to speak, then release.")
                        : app.tr("按一次 \(key.label) 开始，再按一次结束。", "Press \(key.label) to start, then press again to stop.")
                      } ?? app.tr("从菜单栏开始录音", "Start dictation from the menu bar")) {
            Button(app.tr("查看快捷键", "View shortcuts")) { app.showSettings(.general) }.buttonStyle(SettingsButtonStyle())
          }
        }
      }.padding(.top, 8)
    }.frame(maxWidth: .infinity).padding(.top, 12)
  }

  private var needsService: Bool {
    app.preferences.textMode != .raw || app.preferences.correctsContext(for: app.preferences.textMode)
  }

  private var exceedsLimit: Bool {
    needsService && app.manualText.trimmingCharacters(in: .whitespacesAndNewlines).count > 8_000
  }

  private func manualInput(height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(app.tr("按 ⌘V 粘贴或直接输入。Tess 不会在后台读取剪贴板。", "Paste with ⌘V or type here. Tess never reads the clipboard in the background."))
        .foregroundStyle(SettingsTheme.secondary)
      TextEditor(text: Binding(get: { app.manualText }, set: { app.editManualText($0) }))
        .font(.system(size: 16)).lineSpacing(4).scrollContentBackground(.hidden)
        .focused($editingDraft)
        .padding(14).frame(height: height)
        .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(editingDraft ? SettingsTheme.accent : SettingsTheme.border, lineWidth: editingDraft ? 1.5 : 1) }
        .disabled(app.busy)
        .accessibilityLabel(app.tr("待整理文字", "Text to edit"))
        .task { await Task.yield(); editingDraft = true }
      HStack {
        modePicker
        Spacer()
        Text(needsService ? "\(app.manualText.count) / 8,000" : lengthLabel(app.manualText))
          .monospacedDigit().foregroundStyle(exceedsLimit ? SettingsTheme.warning : SettingsTheme.secondary)
      }
      if exceedsLimit {
        Label(app.tr("文字服务每次最多处理 8,000 个字符。请分段处理，草稿仍完整保留。", "The text service accepts up to 8,000 characters. Split the text to continue. Your draft is intact."),
              systemImage: "exclamationmark.triangle").foregroundStyle(SettingsTheme.warning).font(.callout)
      }
      textServiceHint
    }
  }

  private func result(_ item: SavedResult, height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 13) {
      if item.imageName != nil {
        screenshotCard
        if item.original.isEmpty {
          Button(app.tr("添加语音说明", "Add voice note")) { app.startRecording(attachingToScreenshot: true) }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
        }
      }
      HStack {
        Picker(app.tr("显示内容", "Displayed text"), selection: $review) {
          Text(app.tr("结果", "Result")).tag(Review.output)
          Text(app.tr("原文", "Original")).tag(Review.original)
          Text(app.tr("对照", "Compare")).tag(Review.compare)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
        Spacer()
        if review == .compare {
          Text(item.original == item.output ? app.tr("两版相同", "Identical") : app.tr("可直接修改右侧结果", "Edit the result on the right"))
        } else {
          Text(lengthLabel(review == .original ? item.original : item.output)).monospacedDigit()
        }
      }.font(.callout).foregroundStyle(SettingsTheme.secondary)
      HStack(spacing: 12) {
        if review != .output {
          textPane(original: true, item: item)
        }
        if review != .original {
          textPane(original: false, item: item)
        }
      }.frame(height: height)
      HStack(spacing: 10) {
        if item.origin == "snippet" {
          Label(app.tr("本机片段 · 原文保留口令", "Local snippet · Original shows the command"),
                systemImage: "text.badge.plus").font(.callout).foregroundStyle(SettingsTheme.secondary)
        } else if app.configurations.current?.testStatus == .passed {
          modePicker
        } else {
          textServiceHint
        }
        if item.origin != "snippet", needsService, app.configurations.current?.testStatus == .passed {
          Button {
            if item.output != item.original { decision = .process }
            else { review = .output; app.reprocess() }
          } label: { Label(app.tr("重新处理", "Reprocess"), systemImage: "arrow.clockwise") }
            .buttonStyle(SettingsButtonStyle()).disabled(app.busy || item.original.isEmpty)
            .help(app.tr("用所选模式重新处理原文", "Apply the selected mode to the original"))
        }
        Spacer(minLength: 4)
        Menu(app.tr("保存为…", "Save as…")) {
          let text = review == .original ? item.original : item.output
          Button(review == .original ? app.tr("原文加入工作台", "Add original to Studio")
                                    : app.tr("结果文字加入工作台", "Add result text to Studio")) {
            if !app.addToStudio(kind: .text, text: text) { app.showStudio() }
          }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button(review == .original ? app.tr("原文存为常用片段…", "Save original as snippet…")
                                    : app.tr("结果存为常用片段…", "Save result as snippet…")) {
            newSnippet = VoiceSnippet(text: text)
          }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          if item.origin != "snippet" { rememberWord }
        }.fixedSize().disabled(app.busy)
        if !item.original.isEmpty, item.original != item.output || app.isTextProcessing {
          Button(app.tr("使用原文", "Use original")) {
            if app.isTextProcessing { review = .output; app.useOriginal() }
            else { decision = .restore }
          }.buttonStyle(SettingsButtonStyle()).disabled(app.busy && !app.isTextProcessing)
        }
      }
      if item.origin != "snippet", app.configurations.current?.testStatus == .passed { textServiceHint }
      if let message = app.result?.message, !message.isEmpty, message != app.status {
        Text(message).font(.caption).foregroundStyle(SettingsTheme.warning).textSelection(.enabled)
      }
      if let candidate = app.result?.candidate {
        DisclosureGroup(app.tr("检查未通过的候选结果（未自动使用）", "Candidate held for review")) {
          ScrollView { Text(candidate).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 120)
        }.font(.caption)
      }
      if let correction = app.result?.correction {
        if !correction.edits.isEmpty {
          DisclosureGroup(app.tr("术语修改记录", "Term changes")) {
            ForEach(Array(correction.edits.enumerated()), id: \.offset) { _, edit in
              Text("\(edit.source) → \(edit.replacement) · \(edit.basis == .user ? app.tr("用户确认", "Confirmed") : edit.basis == .spokenCorrection ? app.tr("口述修正", "Spoken correction") : app.tr("词库与语境", "Vocabulary and context"))")
                .font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
          }.font(.caption)
        }
        ForEach(Array(correction.suggestions.enumerated()), id: \.offset) { _, suggestion in
          HStack {
            Text("\(suggestion.source) → \(suggestion.replacement)").textSelection(.enabled)
            Spacer()
            Button(app.tr("采用候选", "Apply suggestion")) { app.applySuggestion(suggestion) }
              .disabled(app.busy || ContextCorrection.occurrences(of: suggestion.source, in: app.result?.output ?? "").count != 1)
          }.font(.caption).buttonStyle(SettingsButtonStyle())
        }
        if !correction.suggestions.isEmpty {
          Text(app.tr("候选尚未自动使用；采用后请重新复制。若原片段不唯一或已被模板改写，请对照原文手动编辑。",
                      "Suggestions are not applied automatically. Copy again after accepting. If the source is repeated or reworded, review the original and edit manually."))
            .font(.caption).foregroundStyle(SettingsTheme.secondary)
        }
      }
      if item.origin != "snippet" { SpeechLearningResult(app: app) }
    }
  }

  private var rememberWord: some View {
    Button(app.tr("记为常用词…", "Remember a word…")) {
      var word = SpeechWord()
      if let current = app.result {
        let changes = SpeechDiff.differences(from: current.original, to: current.output)
        if changes.count == 1, let change = changes.first {
          word.spelling = change.spelling; word.aliases = [change.mistaken]
        }
      }
      rememberingWord = word
    }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
  }

  @ViewBuilder private var screenshotCard: some View {
    if let url = app.imageURL, let image = NSImage(contentsOf: url) {
        let imageOnly = app.isImageOnlyResult
        let layout = imageOnly ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
          Image(nsImage: image).resizable().scaledToFit()
            .frame(width: imageOnly ? nil : 170, height: imageOnly ? nil : 115)
            .frame(maxWidth: imageOnly ? .infinity : 170, maxHeight: imageOnly ? 370 : 115)
            .id(app.capture.imageRevision)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(app.tr("选区截图预览", "Selection screenshot preview"))
          VStack(alignment: .leading, spacing: 9) {
            Text(app.tr("选区截图", "Selection screenshot")).font(.headline)
            Text(imageOnly
                 ? app.tr("可继续裁剪和标注，或直接复制、保存。", "Keep cropping and annotating, or copy and save the image.")
                 : app.tr("图片仅在本机暂存。先粘贴图片，再复制文字。", "Stored locally. Paste the image before copying the text."))
              .font(.caption).foregroundStyle(SettingsTheme.secondary)
            HStack {
              if imageOnly {
                Button(app.tr("编辑截图", "Edit screenshot")) { app.editResultScreenshot() }
                Button(app.tr("添加语音说明", "Add voice note")) { app.startRecording(attachingToScreenshot: true) }
              }
              Button(app.tr("复制图片", "Copy image")) { app.status = app.capture.copyImage(url) ? app.tr("已复制图片，请在目标应用粘贴并确认。", "Image copied. Paste and confirm in the destination app.") : app.tr("图片复制失败", "Image copy failed") }
              Button(app.tr("保存 PNG", "Save PNG")) {
                if let saved = app.capture.saveImage(url) {
                  app.status = saved ? app.tr("图片已保存", "Image saved") : (app.capture.lastError ?? app.tr("保存失败", "Save failed"))
                }
              }
              Menu { Button(app.tr("重新截图", "Retake")) { app.takeScreenshot() }; Button(app.tr("移除图片", "Remove")) { app.removeImage() } } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel(app.tr("截图操作", "Screenshot actions"))
            }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 16))
    } else {
      VStack(alignment: .leading, spacing: 10) {
        Label(app.tr("截图暂时无法读取", "Screenshot unavailable"), systemImage: "photo.badge.exclamationmark")
          .font(.headline)
        Text(app.tr("请重新截图，或移除这张图片。", "Retake the screenshot or remove the image."))
          .font(.caption).foregroundStyle(SettingsTheme.secondary)
        HStack {
          Button(app.tr("重新截图", "Retake")) { app.takeScreenshot() }
          Button(app.tr("移除图片", "Remove image")) { app.removeImage() }
        }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }
  }

  private func textPane(original: Bool, item: SavedResult) -> some View {
    let value = original ? item.original : item.output
    return VStack(alignment: .leading, spacing: 0) {
      if review == .compare {
        HStack {
          Label(original ? app.tr("原文", "Original") : app.tr("结果", "Result"), systemImage: original ? "lock" : "pencil")
          Spacer()
          Text(lengthLabel(value)).monospacedDigit()
        }.font(.caption.weight(.medium)).foregroundStyle(SettingsTheme.secondary)
          .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 5)
      }
      if original {
        ScrollView {
          Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 17).padding(.vertical, 14)
        }
      } else {
        TextEditor(text: Binding(get: { app.result?.output ?? "" }, set: { if app.result?.id == item.id { app.editOutput($0) } }))
          .scrollContentBackground(.hidden).padding(12)
          .disabled(app.busy)
          .accessibilityLabel(app.tr("结果文字，可编辑", "Result text, editable"))
      }
    }.font(.system(size: 16)).lineSpacing(4)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(original ? SettingsTheme.sidebar.opacity(0.76) : SettingsTheme.card,
                  in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(contrast == .increased ? SettingsTheme.secondary : SettingsTheme.border) }
  }

  private func lengthLabel(_ value: String) -> String {
    app.tr("\(value.count) 字符", value.count == 1 ? "1 character" : "\(value.count) characters")
  }

  @ViewBuilder private func resultActions(_ item: SavedResult) -> some View {
    let original = review == .original
    let text = original ? item.original : item.output
    Button(app.tr("选择输入位置…", "Choose destination…")) { app.insertManually(text) }
      .disabled(app.busy || text.isEmpty)
    Button {
      guard !app.busy, !text.isEmpty else { return }
      let copied = app.delivery.copyText(text)
      copyReceipt = copied ? UUID() : nil
      app.status = copied
        ? (original ? app.tr("原文已复制，按 ⌘V 粘贴。", "Original copied. Paste with ⌘V.") : app.tr("结果已复制，按 ⌘V 粘贴。", "Result copied. Paste with ⌘V."))
        : app.tr("复制失败，请选中文字后按 ⌘C。", "Copy failed. Select the text and press ⌘C.")
    } label: {
      Label(copyReceipt != nil ? app.tr("已复制", "Copied") : original ? app.tr("复制原文", "Copy original") : app.tr("复制结果", "Copy result"),
            systemImage: copyReceipt != nil ? "checkmark" : "doc.on.doc")
        .frame(minWidth: 106).contentTransition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: copyReceipt)
    }.keyboardShortcut("c", modifiers: [.command, .shift])
      .disabled(app.busy || text.isEmpty)
      .buttonStyle(.borderedProminent).controlSize(.large)
      .help(app.tr("复制整段文字  ⇧⌘C", "Copy the full text  ⇧⌘C"))
  }

  @ViewBuilder private var textServiceHint: some View {
    if needsService, let service = app.configurations.current, service.testStatus == .passed {
      Label(app.preferences.correctsContext(for: app.preferences.textMode)
            ? app.tr("处理时将原文和校正提示发送至 \(service.receiver)。", "Processing sends the original and correction hints to \(service.receiver).")
            : app.tr("处理时将原文发送至 \(service.receiver)。", "Processing sends the original to \(service.receiver)."),
            systemImage: "arrow.up.forward.app")
        .font(.callout).foregroundStyle(SettingsTheme.secondary).textSelection(.enabled)
    } else if app.configurations.current?.testStatus != .passed {
      Button(app.tr("配置文字服务以启用整理模式", "Set up a text service for editing modes")) { app.showSettings(.text) }
        .buttonStyle(.plain).font(.callout).foregroundStyle(SettingsTheme.accent)
    } else {
      Label(app.tr("原文模式仅在本机处理。", "Original mode stays on this Mac."), systemImage: "lock")
        .font(.callout).foregroundStyle(SettingsTheme.secondary)
    }
  }

  private var modePicker: some View {
    Picker(app.tr("模式", "Mode"), selection: $app.preferences.textMode) {
      ForEach(TextMode.allCases) { mode in
        Text(app.modeTitle(mode)).tag(mode)
          .disabled(mode != .raw && app.configurations.current?.testStatus != .passed)
      }
    }.labelsHidden().frame(maxWidth: 180, alignment: .leading).disabled(app.busy)
      .onChange(of: app.preferences.textMode) { _, _ in app.savePreferences() }
  }
}

struct LocalStorageNotice: View {
  var app: AppModel

  var body: some View {
    if let notice = app.storageNotice {
      VStack(alignment: .leading, spacing: 10) {
        Label(notice, systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(SettingsTheme.warning)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        HStack {
          if !app.librarySaveFailed {
            Button(app.tr("重试保存", "Retry save")) { app.retryLocalSave() }
          }
          if app.storageRecoveryAvailable {
            Button(app.tr("查看恢复文件", "Show recovery files")) { app.revealStorageRecovery() }
          }
        }.buttonStyle(SettingsButtonStyle())
      }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(SettingsTheme.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
  }
}
