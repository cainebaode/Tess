import AppKit
import AVFoundation
import CoreAudio
import SwiftUI

struct SettingsView: View {
    var app: AppModel
    var backToStudio: (() -> Void)? = nil
    private var section: SettingsSection { app.settingsSection }
    @State private var editingConfiguration: APIConfiguration?
    @State private var editingPrompt: TextPrompt?
    @State private var deleteConfiguration: APIConfiguration?
    @State private var pendingModel: ASRModel?
    @State private var deletingModel: ASRModel?
    @State private var modelError: String?
    @State private var shortcutError: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCommands = false
    @State private var clearTemporary = false
    @State private var clearTemporaryNotice: String?
    @State private var diagnosticFeedback = ""
    @State private var scrollOffsets: [SettingsSection: CGFloat] = [:]
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibility = AXIsProcessTrusted()
    @State private var selectedCommand: TessCommand?
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(app.tr(section.zh, section.en)).font(.system(size: 25, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if section == .overview {
                        Label(app.asr.isReady(app.asr.selectedModel)
                              ? app.tr("本地模型就绪", "Local model ready") : app.tr("需要语音模型", "Model needed"),
                              systemImage: app.asr.isReady(app.asr.selectedModel) ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(.callout.weight(.medium)).foregroundStyle(SettingsTheme.secondary)
                    }
                }.padding(.horizontal, 30).padding(.top, 20).padding(.bottom, 18)
                let current = section
                SettingsScroll(offset: scrollOffsets[current] ?? 0, remember: { scrollOffsets[current] = $0 }) {
                    VStack(alignment: .leading, spacing: 16) {
                        LocalStorageNotice(app: app)
                        switch current {
                        case .overview: overview
                        case .general: general
                        case .speech: speech
                        case .vocabulary: SpeechVocabularyView(app: app)
                        case .snippets: VoiceSnippetsView(app: app)
                        case .text: textConfigurations
                        case .privacy: privacy
                        case .about: about
                        }
                    }
                    .frame(maxWidth: 860, alignment: .leading)
                    .padding(.horizontal, 30).padding(.bottom, 28).padding(.top, 2)
                    .frame(maxWidth: .infinity)
                }
                .id(current)
                .transition(.opacity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 830, minHeight: 590)
        .background(SettingsWindowBackdrop().ignoresSafeArea())
        .foregroundStyle(SettingsTheme.foreground)
        .tint(SettingsTheme.accent)
        .task(id: diagnosticFeedback) {
            guard !diagnosticFeedback.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            diagnosticFeedback = ""
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            accessibility = AXIsProcessTrusted()
        }
        .sheet(isPresented: $showCommands, onDismiss: {
            searchFocused = true
            if let command = selectedCommand {
                selectedCommand = nil
                Task { @MainActor in await Task.yield(); run(command) }
            }
        }) {
            CommandFinder(app: app) { selectedCommand = $0; showCommands = false }
        }
        .alert(app.tr("删除下载的语音模型？", "Delete downloaded model?"), isPresented: Binding(
            get: { deletingModel != nil }, set: { if !$0 { deletingModel = nil } }
        ), presenting: deletingModel) { model in
            Button(app.tr("删除模型", "Delete model"), role: .destructive) {
                guard !app.busy else { return }
                do {
                    try app.asr.delete(model)
                    if app.asr.selectedModel == model, !app.asr.isReady(model),
                       let fallback = ASRModel.allCases.first(where: { app.asr.isReady($0) }) {
                        selectModel(fallback)
                    }
                    modelError = nil
                } catch { modelError = error.localizedDescription }
            }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        } message: { model in
            Text(model.title + app.tr(" 将从本机移除。再次使用需要重新下载。", " will be removed from this Mac. You can download it again later."))
        }
        .alert(app.tr("清除暂存内容？", "Clear temporary content?"), isPresented: $clearTemporary) {
            Button(app.tr("清除", "Clear"), role: .destructive) {
                app.clearTemporaryContent()
                clearTemporaryNotice = app.status
            }
            Button(app.tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(app.tr("将清除最近结果、文字草稿、暂存截图、反馈草稿及选区改稿（含原文和改后文本）。工作台文稿和待确认口述会保留。",
                        "Clears recent results, text drafts, temporary screenshots, feedback drafts, and original and revised selections. Studio documents and pending voice notes are kept."))
        }
        .sheet(item: $editingConfiguration) { configuration in
            APIConfigEditor(app: app, configuration: configuration)
        }
        .sheet(item: $editingPrompt) { prompt in
            TextPromptEditor(app: app, prompts: app.preferences.availablePrompts, selectedID: prompt.id)
        }
        .alert(app.tr("删除文字配置？", "Delete this configuration?"), isPresented: Binding(
            get: { deleteConfiguration != nil }, set: { if !$0 { deleteConfiguration = nil } }
        )) {
            Button(app.tr("删除", "Delete"), role: .destructive) {
                if let value = deleteConfiguration, app.configurations.delete(value.id), app.configurations.current == nil {
                    app.preferences.textMode = .raw
                    app.savePreferences()
                }
                deleteConfiguration = nil
            }
            Button(app.tr("取消", "Cancel"), role: .cancel) { deleteConfiguration = nil }
        } message: {
            Text(app.tr("这会删除该配置及其 Keychain 密钥。", "This removes the configuration and its Keychain credential."))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let backToStudio {
                Button(action: backToStudio) {
                    Label(app.tr("返回工作台", "Back to Studio"), systemImage: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                }.buttonStyle(SettingsNavigationStyle(isSelected: false))
                    .padding(.top, 13).padding(.bottom, 14)
            } else {
                HStack(spacing: 9) {
                    TessAvatar(size: 35)
                    TessWordmark(size: 30)
                }.padding(.horizontal, 10).padding(.top, 13).padding(.bottom, 15)
            }
            Button { showCommands = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text(app.tr("查找功能", "Find an action"))
                    Spacer()
                    Text("⌘K").font(.caption.weight(.medium))
                }.font(.system(size: 13)).foregroundStyle(SettingsTheme.secondary)
                    .padding(.horizontal, 11).frame(height: 35)
                    .background(SettingsTheme.card.opacity(0.76), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focused($searchFocused).keyboardShortcut("k", modifiers: .command)
            .padding(.bottom, 15)
            nav(.overview)
            sidebarTitle(app.tr("输入与处理", "INPUT"))
            nav(.general)
            nav(.speech)
            nav(.vocabulary)
            nav(.snippets)
            nav(.text)
            sidebarTitle(app.tr("应用", "APP"))
            nav(.privacy)
            nav(.about)
            Spacer(minLength: 8)
            Button { run(.help) } label: {
                Label(app.tr("使用帮助", "User guide"), systemImage: "questionmark.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(SettingsNavigationStyle(isSelected: false))
            Text("Tess  \(appVersion)").font(.caption.monospacedDigit()).foregroundStyle(SettingsTheme.muted)
                .padding(.horizontal, 12).padding(.bottom, 16)
        }.padding(.horizontal, 14).frame(width: 210).frame(maxHeight: .infinity)
            .background(SettingsSidebarBackdrop().ignoresSafeArea())
    }

    private func sidebarTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.muted)
            .padding(.leading, 12).padding(.top, 15).padding(.bottom, 3)
    }

    private func nav(_ destination: SettingsSection) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { app.settingsSection = destination }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: destination.icon).frame(width: 18)
                Text(app.tr(destination.zh, destination.en))
            }.font(.system(size: 13, weight: section == destination ? .semibold : .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(SettingsNavigationStyle(isSelected: section == destination))
            .accessibilityAddTraits(section == destination ? .isSelected : [])
    }

    private func run(_ command: TessCommand) {
        switch command {
        case .page(let page): app.settingsSection = page
        case .prompts: editingPrompt = app.preferences.availablePrompts.first
        case .result: app.showResult()
        case .studio: app.showStudio()
        case .paste: app.newText()
        case .capture: app.takeScreenshot()
        case .help:
            if let url = Bundle.main.url(forResource: "Help", withExtension: "html") { NSWorkspace.shared.open(url) }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(app.preferences.holdToRecord ? app.tr("按住 Fn，说出想写的话", "Hold Fn and speak")
                         : app.tr("轻点 Fn，开始听写", "Tap Fn to dictate"))
                        .font(.system(size: 23, weight: .semibold)).foregroundStyle(.white)
                    Text(app.preferences.holdToRecord
                         ? app.tr("松开结束。也可以轻点一次开始，再点结束。", "Release to finish, or tap once to start and again to stop.")
                         : app.tr("再按一次结束。录音时按 Esc 可以取消。", "Tap again to finish. Press Esc to cancel."))
                        .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.89))
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        if !app.asr.isReady(app.asr.selectedModel) { app.settingsSection = .speech }
                        else if microphone == .denied || microphone == .restricted { openPermission("Privacy_Microphone") }
                        else { app.startRecording(localPreview: true) }
                    } label: {
                        Label(!app.asr.isReady(app.asr.selectedModel) ? app.tr("选择语音模型", "Choose model")
                              : microphone == .denied || microphone == .restricted ? app.tr("检查麦克风权限", "Microphone settings")
                              : app.tr("本机试说", "Try dictation"), systemImage: "waveform")
                            .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 15).frame(height: 34)
                            .foregroundStyle(Color(red: 0.08, green: 0.21, blue: 0.16))
                            .background(Color(red: 0.83, green: 0.95, blue: 0.68), in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).disabled(app.busy).padding(.top, 10)
                        .help(app.tr("仅用本机模型转写并预览，不会自动粘贴。", "Transcribe locally and preview without pasting."))
                }.padding(.leading, 26).padding(.vertical, 24)
                Spacer(minLength: 8)
                TessMascot(height: 148).shadow(color: .black.opacity(0.21), radius: 12, y: 10)
                    .padding(.trailing, 26)
            }
            .frame(maxWidth: .infinity, minHeight: 178)
            .background { DictationArtwork() }.clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            HStack(spacing: 12) {
                quickAction(.capture, .screenshot)
                quickAction(.result, .result)
                quickAction(.paste, nil)
            }
            SettingsCard(title: app.tr("输入状态", "INPUT STATUS")) {
                statusRow("waveform", app.tr("语音识别", "Speech model"), app.asr.selectedModel.title, .speech)
                statusRow("keyboard", app.tr("Fn 与自动输入", "Fn & insertion"),
                          !accessibility ? app.tr("需要辅助功能权限", "Accessibility needed")
                          : !app.hotkeys.fnEnabled ? app.tr("检查 Fn 设置", "Check Fn settings")
                          : app.preferences.alwaysPreview ? app.tr("先预览结果", "Preview first") : app.tr("优先输入原位置", "Insert at cursor"),
                          accessibility ? .general : .privacy)
                statusRow("text.alignleft", app.tr("文字服务", "Text service"), app.configurations.current.map {
                    $0.name + ($0.testStatus == .passed ? "" : app.tr(" · 待测试", " · Test required"))
                } ?? app.tr("未配置 · 可选", "Optional · Not configured"), .text)
            }
        }
    }

    private func statusRow(_ icon: String, _ name: String, _ value: String, _ page: SettingsSection) -> some View {
        Button { app.settingsSection = page } label: {
            HStack(spacing: 11) {
                Image(systemName: icon).frame(width: 20).foregroundStyle(SettingsTheme.accent)
                Text(name).font(.body.weight(.medium))
                Spacer()
                Text(value).foregroundStyle(SettingsTheme.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(SettingsTheme.muted)
            }.frame(minHeight: 47).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func quickAction(_ command: TessCommand, _ action: ShortcutAction?) -> some View {
        Button { run(command) } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Image(systemName: command.symbol).font(.system(size: 19, weight: .medium))
                        .foregroundStyle(SettingsTheme.accent)
                    Spacer()
                    if let action, let binding = app.preferences.activeBindings[action] {
                        Text(binding.label).font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(SettingsTheme.secondary).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(SettingsTheme.sidebar, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(SettingsTheme.muted)
                    }
                }.frame(height: 24)
                Text(command.title(app)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(QuickActionStyle()).disabled(app.busy)
    }

    private var voiceShortcuts: some View {
        SettingsCard(title: app.tr("语音快捷键", "VOICE SHORTCUTS")) {
            HStack(spacing: 14) {
                Text(app.tr("输入方式", "Input")).frame(width: 100, alignment: .leading)
                Text(app.tr("处理方式", "Processing")).frame(maxWidth: .infinity, alignment: .leading)
                Text(app.tr("快捷键", "Shortcut")).frame(width: 142, alignment: .leading)
            }
            .font(.caption).foregroundStyle(SettingsTheme.muted).padding(.top, 12).padding(.bottom, 4)
            HStack(spacing: 14) {
                Text(app.tr("语音输入", "Dictation")).frame(width: 100, alignment: .leading)
                Text(app.preferences.correctsContext(for: .raw) ? app.tr("原文 · 上下文校正", "Transcript · Correction")
                     : app.tr("原文 · 不加工", "Original transcript")).foregroundStyle(SettingsTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Text("Fn").font(.system(size: 13, weight: .medium, design: .monospaced))
                        .frame(width: 114, height: 31)
                        .background(SettingsTheme.sidebar, in: RoundedRectangle(cornerRadius: 8))
                    Color.clear.frame(width: 20, height: 1)
                }
            }.font(.system(size: 13, weight: .medium)).padding(.vertical, 12)
            Rectangle().fill(SettingsTheme.border).frame(height: 0.5)
            ForEach([ShortcutAction.custom1, .custom2]) { action in
                if let mode = action.recordMode {
                    HStack(spacing: 14) {
                        Text(app.tr(mode.title, mode.englishTitle))
                            .font(.system(size: 13, weight: .medium)).frame(width: 100, alignment: .leading)
                        HStack(spacing: 6) {
                            Picker(app.tr("绑定提示词", "Prompt"), selection: Binding(
                                get: { app.preferences.prompt(for: mode)?.id ?? "" },
                                set: { if !app.setPrompt($0, for: mode) { shortcutError = app.storageNotice } }
                            )) {
                                ForEach(app.preferences.availablePrompts) { prompt in
                                    Text(prompt.title(chinese: app.preferences.language.usesChinese)).tag(prompt.id)
                                }
                            }.labelsHidden().frame(maxWidth: 220, alignment: .leading)
                                .accessibilityLabel(shortcutTitle(action) + app.tr("的提示词", " prompt"))
                            Button { editingPrompt = app.preferences.prompt(for: mode) } label: {
                                Image(systemName: "square.and.pencil").frame(width: 24, height: 28)
                            }.buttonStyle(.borderless)
                                .help(app.tr("查看与编辑提示词", "View and edit prompt"))
                                .accessibilityLabel(app.tr("编辑提示词：", "Edit prompt: ") + app.modeTitle(mode))
                            Spacer(minLength: 0)
                        }.frame(maxWidth: .infinity, alignment: .leading).disabled(app.busy)
                        shortcutControls(action)
                    }.padding(.vertical, 12)
                    Rectangle().fill(SettingsTheme.border).frame(height: 0.5)
                }
            }
            HStack {
                Button(app.tr("提示词库…", "Prompt library…")) { editingPrompt = app.preferences.availablePrompts.first }
                    .buttonStyle(.bordered).controlSize(.small)
                Spacer()
                Button {
                    app.settingsSection = .text
                } label: {
                    Label(app.configurations.current?.name ?? app.tr("配置文字服务", "Set up text service"),
                          systemImage: app.configurations.current?.testStatus == .passed ? "checkmark.circle" : "arrow.up.right")
                        .font(.caption)
                }.buttonStyle(.borderless)
            }.padding(.top, 12).padding(.bottom, 6)
            Text(app.tr("选择提示词决定加工方式；点击键位修改快捷键，Esc 取消。", "Choose a prompt to set the processing style. Click a shortcut to change it; Esc cancels."))
                .font(.caption).foregroundStyle(SettingsTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            if !app.hotkeys.fnEnabled {
                SettingsRow(title: app.tr("启用 Fn 语音输入", "Enable Fn dictation"),
                            description: app.tr("允许辅助功能权限后，返回此窗口即可启用。", "Allow Accessibility access, then return here.")) {
                    Button(app.tr("允许权限", "Allow access")) {
                        app.delivery.requestAccessibilityPermission()
                        app.hotkeys.refreshFn()
                    }.buttonStyle(.bordered)
                }
            }
            DisclosureGroup(app.tr("Fn 使用帮助", "Fn key help")) {
                HStack(alignment: .top, spacing: 12) {
                    Text(app.tr("若 Fn 弹出表情、切换输入法或打开系统听写，请把系统的 Fn 单独按键动作设为“不执行操作”。", "If Fn opens emoji, switches input sources or starts system dictation, set its standalone action to Do Nothing in Keyboard settings."))
                        .font(.caption).foregroundStyle(SettingsTheme.secondary)
                    Spacer(minLength: 0)
                    Button(app.tr("键盘设置", "Keyboard settings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
                    }.buttonStyle(.borderless).fixedSize()
                }.padding(.vertical, 8)
            }.font(.caption).foregroundStyle(SettingsTheme.secondary).padding(.bottom, 8)
            if let error = shortcutError ?? app.hotkeys.lastError { notice(error, isError: true) }
        }
    }

    private var general: some View {
        VStack(spacing: 18) {
            voiceShortcuts
            SettingsCard(title: app.tr("日常使用", "GENERAL")) {
                SettingsRow(title: app.tr("界面语言", "Interface language")) {
                    Picker(app.tr("界面语言", "Interface language"), selection: preference(\.language)) {
                        Text(app.tr("跟随系统", "System")).tag(InterfaceLanguage.system)
                        Text("简体中文").tag(InterfaceLanguage.chinese)
                        Text("English").tag(InterfaceLanguage.english)
                    }.labelsHidden().frame(width: 155)
                }
                SettingsRow(title: app.tr("录音方式", "Recording behavior"), description: !app.preferences.holdToRecord
                            ? app.tr("按一次开始、再按一次结束；加载时再次按键可取消。", "Press once to start and again to finish; press again while loading to cancel.")
                            : app.preferences.activeBindings[.record]?.isFn == true
                            ? app.tr("按住 Fn 说话、松开结束；轻点 Fn 保持录音，再点结束。加载时也可轻点。", "Hold Fn and release to finish, or tap to keep recording and tap again to finish. Tapping also works while loading.")
                            : app.tr("按住说话，松开结束；加载期间松开会取消。", "Hold to speak and release to finish. Releasing while loading cancels.")) {
                    Picker(app.tr("录音方式", "Recording behavior"), selection: preference(\.holdToRecord)) {
                        Text(app.preferences.activeBindings[.record]?.isFn == true ? app.tr("按住 / 轻点", "Hold / tap") : app.tr("按住说话", "Hold to talk")).tag(true)
                        Text(app.tr("按键切换", "Press to toggle")).tag(false)
                    }.labelsHidden().frame(width: 155).disabled(app.busy)
                }
                SettingsRow(title: app.tr("录音浮层配色", "Recording colors")) {
                    Picker(app.tr("录音浮层配色", "Recording colors"), selection: Binding(
                        get: { app.preferences.fixedBrandColor == true },
                        set: { app.preferences.fixedBrandColor = $0; app.savePreferences() })) {
                        Text(app.tr("跟随状态", "Follow status")).tag(false)
                        Text(app.tr("固定品牌色", "Brand green")).tag(true)
                    }.labelsHidden().frame(width: 155)
                }
                SettingsRow(title: app.tr("所有结果先预览", "Always preview results"),
                            description: app.tr("关闭后，语音直接输入原位置；目标变化或无法识别时自动复制。", "Otherwise, dictation goes into the original field, or is copied if the target changes or cannot be identified.")) {
                    Toggle(app.tr("所有结果先预览", "Always preview results"), isOn: preference(\.alwaysPreview)).labelsHidden().toggleStyle(.switch)
                }
            }
            SettingsCard(title: app.tr("其他快捷键", "OTHER SHORTCUTS")) {
                ForEach([ShortcutAction.studio, .studioVoice, .screenshot, .rewriteSelection, .result]) { action in
                    SettingsRow(title: shortcutTitle(action)) { shortcutControls(action) }
                }
                if let error = shortcutError { notice(error, isError: true) }
                Button(app.tr("打开最近结果", "Open latest result")) { app.showResult() }
                    .buttonStyle(SettingsButtonStyle()).padding(.vertical, 10)
            }
            #if TESS_INTERNAL_CHECKS
            HUDPreviewCard(isEnglish: !app.preferences.language.usesChinese)
            #endif
        }
    }

    private var speech: some View {
        VStack(spacing: 18) {
            SettingsCard(title: app.tr("语音输入", "VOICE INPUT")) {
                SettingsRow(title: app.tr("识别语言", "Recognition language")) {
                    Picker(app.tr("识别语言", "Recognition language"), selection: preference(\.recognitionLanguage)) {
                        Text(app.tr("自动识别中英文", "Automatic Chinese / English")).tag("auto")
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                    }.labelsHidden().frame(width: 210)
                }
                SettingsRow(title: app.tr("麦克风", "Microphone")) {
                    Picker(app.tr("麦克风", "Microphone"), selection: Binding(get: { app.recorder.selectedDeviceID }, set: { app.recorder.selectedDeviceID = $0; app.savePreferences() })) {
                        Text(app.tr("系统默认", "System default")).tag(AudioDeviceID?.none)
                        ForEach(app.recorder.devices) { device in Text(device.name).tag(Optional(device.id)) }
                    }.labelsHidden().frame(width: 210).disabled(app.busy)
                }
                Button(app.tr("刷新麦克风列表", "Refresh microphones")) { app.recorder.refreshDevices() }
                    .buttonStyle(SettingsButtonStyle()).padding(.vertical, 10)
            }
            SettingsCard(title: app.tr("本地识别模型", "LOCAL RECOGNITION MODELS")) {
                notice(app.tr("语音只在本机识别。下载期间仍可使用当前模型，新模型校验通过后再切换。",
                              "Audio stays on this Mac. The current model remains available while the new one downloads and is verified."))
                ForEach(ASRModel.allCases) { model in
                    modelRow(model)
                }
                notice(app.tr("来源：Hugging Face。重试会保留已完整校验的文件，未完成的文件重新下载。",
                              "Source: Hugging Face. Retry keeps fully verified files and restarts incomplete files."))
                if let error = modelError ?? app.asr.lastError { notice(error, isError: true) }
            }
        }.onAppear { app.recorder.refreshDevices() }
    }

    private func selectModel(_ model: ASRModel) {
        guard app.asr.isReady(model) else { return }
        pendingModel = nil
        app.asr.selectedModel = model
        app.savePreferences()
    }

    private func downloadModel(_ model: ASRModel) {
        guard !modelIsDownloading(model), !app.busy else { return }
        pendingModel = model
        modelError = nil
        Task {
            await app.asr.download(model)
            // A newer choice wins even if the earlier download completes last.
            guard pendingModel == model else { return }
            pendingModel = nil
            if !app.busy && app.asr.states[model] == .ready { selectModel(model) }
        }
    }

    private func modelStateLabel(_ state: ASRModelState) -> String {
        if app.preferences.language.usesChinese { return state.label }
        return switch state {
        case .notDownloaded: "Not downloaded"
        case .connecting: "Connecting"
        case .fetchingManifest: "Checking files"
        case .downloading: "Downloading"
        case .verifying: "Verifying"
        case .ready: "Ready"
        case .loading: "Loading"
        case .inUse: "In use"
        case .failed: "Download or loading failed"
        }
    }

    private func modelRow(_ model: ASRModel) -> some View {
        let state = app.asr.states[model] ?? .notDownloaded
        let progress = app.asr.downloadProgress[model]
        let total = progress?.total
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title).font(.system(size: 13, weight: .medium))
                    Text(app.tr(model.detail, model == .whisper ? "CoreML FP16 · On device" : "MLX 4-bit · On device"))
                        .font(.caption).foregroundStyle(SettingsTheme.secondary)
                    if !app.asr.isReady(model) {
                        Text("\(total == nil ? app.tr("预计下载", "Estimated download") : app.tr("下载大小", "Download size")) \(bytes(total ?? model.estimatedBytes)) · \(app.tr("需可用空间", "Free space required")) \(bytes(total.map { ASRModel.requiredFreeBytes(for: $0) } ?? model.requiredFreeBytes))")
                            .font(.caption).foregroundStyle(SettingsTheme.secondary)
                    }
                }
                Spacer()
                if app.asr.selectedModel == model {
                    Label(app.tr("当前", "Current"), systemImage: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
                } else if app.asr.isReady(model) {
                    Button(app.tr("选择", "Select")) { selectModel(model) }
                        .buttonStyle(SettingsButtonStyle()).disabled(app.busy)
                }
            }
            HStack {
                Text(modelStateLabel(state))
                    .font(.caption).foregroundStyle(SettingsTheme.secondary)
                if app.asr.isReady(model) {
                    Text("· \(bytes(app.asr.diskUsage(model)))").font(.caption).foregroundStyle(SettingsTheme.secondary)
                }
                Spacer()
                if modelIsDownloading(model) {
                    if state != .connecting, state != .fetchingManifest, let fraction = progress?.fraction {
                        ProgressView(value: fraction).frame(width: 100)
                        Text(fraction, format: .percent.precision(.fractionLength(1)))
                            .font(.caption).monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    }
                    Button(app.tr("取消", "Cancel")) {
                        if pendingModel == model { pendingModel = nil }
                        app.asr.cancelDownload(model)
                    }.buttonStyle(SettingsButtonStyle())
                } else if app.asr.usesBundledModel(model) {
                    Text(app.tr("随应用提供", "Included with Tess")).font(.caption).foregroundStyle(SettingsTheme.secondary)
                } else if app.asr.isReady(model) {
                    Button(app.tr("删除模型…", "Delete model…")) { deletingModel = model }
                        .buttonStyle(SettingsButtonStyle()).disabled(app.busy)
                } else {
                    Button {
                        downloadModel(model)
                    } label: {
                        if case .failed = state {
                            Text(app.tr("重试", "Retry"))
                        } else {
                            Text(app.asr.selectedModel == model ? app.tr("下载", "Download") : app.tr("下载并选择", "Download & select"))
                        }
                    }
                        .buttonStyle(SettingsButtonStyle()).disabled(app.busy)
                }
            }
            if modelIsDownloading(model), let progress, let total = progress.total {
                HStack(spacing: 10) {
                    Text("\(bytes(progress.received)) / \(bytes(total))").monospacedDigit().fixedSize()
                    if let fileName = progress.fileName {
                        Text(fileName).lineLimit(1).truncationMode(.middle)
                    }
                }
                .font(.caption).foregroundStyle(SettingsTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.vertical, 13).overlay(alignment: .bottom) { Rectangle().fill(SettingsTheme.border).frame(height: 0.5) }
    }

    private var textConfigurations: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: app.tr("文字服务", "TEXT SERVICE")) {
                notice(app.tr("口述在本机转写。翻译和文字问答发送本次文字材料；看图提问会先显示选区图与接收服务，确认后发送。API 单独计费。",
                              "Dictation is transcribed on this Mac. Translation and text questions send the selected text. Image questions show the crop and recipient for confirmation. API usage is billed separately."))
                if app.configurations.configurations.isEmpty {
                    SettingsRow(title: app.tr("尚未配置", "No configuration"),
                                description: app.tr("仍可使用原文听写和截图。", "Dictation with the original transcript and screenshots remain available.")) { EmptyView() }
                }
                ForEach(app.configurations.configurations) { value in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(value.name).font(.system(size: 13, weight: .medium))
                                Text("\(value.receiver) · \(value.modelID)").font(.caption).foregroundStyle(SettingsTheme.secondary)
                                Text(testStatus(value)).font(.caption).foregroundStyle(value.testStatus == .passed ? SettingsTheme.accent : SettingsTheme.secondary)
                            }
                            Spacer()
                            if app.configurations.currentID == value.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
                                    .accessibilityLabel(app.tr("当前文字服务", "Current text service"))
                            } else {
                                Button(app.tr("设为当前", "Set current")) {
                                    if app.configurations.setCurrent(value.id) { app.savePreferences() }
                                }.buttonStyle(SettingsButtonStyle())
                            }
                            Button(app.tr("编辑 / 测试", "Edit / test")) { editingConfiguration = value }.buttonStyle(SettingsButtonStyle())
                            Button { deleteConfiguration = value } label: { Image(systemName: "trash") }
                                .buttonStyle(SettingsButtonStyle())
                                .help(app.tr("删除配置", "Delete configuration"))
                                .accessibilityLabel(app.tr("删除配置：", "Delete configuration: ") + value.name)
                        }
                        if let message = value.testMessage { Text(message).font(.caption).foregroundStyle(SettingsTheme.secondary) }
                    }.padding(.vertical, 13).overlay(alignment: .bottom) { Rectangle().fill(SettingsTheme.border).frame(height: 0.5) }
                }
                HStack {
                    Button(app.tr("添加配置", "Add configuration")) { editingConfiguration = APIPreset.all[0].configuration() }
                    Button(app.tr("试用文字整理", "Try text editing")) {
                        editingConfiguration = APIPreset.all.first(where: { $0.id == "glm-free" })?.configuration()
                    }
                    Button(app.tr("停用文字服务", "Disable text service")) {
                        if app.configurations.setCurrent(nil) { app.preferences.textMode = .raw; app.savePreferences() }
                    }.disabled(app.configurations.currentID == nil)
                }.buttonStyle(SettingsButtonStyle()).padding(.vertical, 12)
                if let error = app.configurations.lastError {
                    notice(error, isError: true)
                    if app.storageRecoveryAvailable {
                        Button(app.tr("查看恢复文件", "Show recovery files")) { app.revealStorageRecovery() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
            }
            SettingsCard(title: app.tr("提示词库", "PROMPT LIBRARY")) {
                SettingsRow(title: app.tr("选择适合你的处理方式", "Choose how to process text"),
                            description: app.tr("轻量整理、AI 指令、英文翻译等模板，均可编辑。", "Editable templates for cleanup, agent requests, English translation and more.")) {
                    Button(app.tr("管理提示词…", "Manage prompts…")) { editingPrompt = app.preferences.availablePrompts.first }
                        .buttonStyle(.bordered)
                }
                notice(app.tr("在「通用与快捷键」绑定提示词。原文始终保留，文字服务失败时使用原文。", "Bind prompts in General & shortcuts. The original is retained and used if the text service fails."))
            }
        }
    }

    private var privacy: some View {
        VStack(spacing: 18) {
            SettingsCard(title: app.tr("按功能授权", "PERMISSIONS ON DEMAND")) {
                SettingsRow(title: app.tr("麦克风", "Microphone"), description: microphone == .authorized
                            ? app.tr("已允许，仅在录音时使用。", "Allowed. Only used during recording.")
                            : microphone == .notDetermined ? app.tr("首次录音时申请。", "Requested on first recording.")
                            : app.tr("未授权，请在系统设置中开启。", "Disabled. Allow access in System Settings.")) {
                    Button(app.tr("系统设置", "System Settings")) { openPermission("Privacy_Microphone") }.buttonStyle(SettingsButtonStyle())
                }
                SettingsRow(title: app.tr("辅助功能", "Accessibility"), description: accessibility
                            ? app.tr("已授权；用于识别输入位置并尝试粘贴。", "Allowed; identifies the focused input and attempts to paste.")
                            : app.tr("未授权；语音结果自动复制，请回到输入框粘贴。", "Not allowed; dictation is copied automatically for you to paste.")) {
                    if !accessibility {
                        Button(app.tr("申请权限", "Request access")) { app.delivery.requestAccessibilityPermission() }.buttonStyle(SettingsButtonStyle())
                    }
                    Button(app.tr("设置", "Settings")) { openPermission("Privacy_Accessibility") }.buttonStyle(SettingsButtonStyle())
                }
                SettingsRow(title: app.tr("屏幕捕获", "Screen capture"), description: app.tr("仅一次性选区截图，首次截图时申请。", "One selected area at a time; requested on first capture.")) {
                    Button(app.tr("系统设置", "System Settings")) { openPermission("Privacy_ScreenCapture") }.buttonStyle(SettingsButtonStyle())
                }
                notice(app.tr("快捷键与输入保护不读取键入字符。主动开启纠正学习后，仅对本次已验证插入的普通输入框短期读取改稿，最长 120 秒；失焦即停止。不支持时由你主动提交。不会申请全盘访问、通讯录或照片权限。",
                              "Shortcut and input protection do not read typed characters. If you enable learning, Tess briefly reads edits in this session’s verified ordinary input field, for up to 120 seconds while focused. Unsupported fields use manual submission. Tess does not request full disk, contacts or photo access."))
            }
            SettingsCard(title: app.tr("自动输入诊断", "AUTOMATIC INPUT DIAGNOSTICS")) {
                notice(app.tr("ChatGPT 桌面版无法提供输入框信息时，使用原窗口兼容输入：先点击聊天输入框再录音，期间点击浮窗以外位置、打字或切换应用会改为复制。无法验证输入框类型和光标，不要用于密码输入。",
                              "When ChatGPT desktop does not expose its input field, Tess uses the original window. Click the chat field before dictating; clicking outside the overlay, typing or switching apps falls back to Copy. Field type and caret cannot be verified. Do not use this for passwords."))
                notice(app.delivery.failureDescription(chinese: app.preferences.language.usesChinese)
                       ?? app.tr("录音后可查看本次输入状态；详细原因可复制供排查。", "After dictating, copy the input diagnostics to investigate delivery problems."))
                notice(app.tr("仅在本机保留最近 100 条状态，记录应用标识和系统错误码，不记录录音、转写、输入框正文或剪贴板内容。",
                              "The latest 100 status events stay on this Mac. They contain app identifiers and system error codes, with no audio, transcript, field text or clipboard content."))
                Button(app.tr("复制输入诊断", "Copy input diagnostics")) {
                    diagnosticFeedback = app.delivery.copyText(app.delivery.diagnosticReport)
                        ? app.tr("诊断已复制", "Diagnostics copied") : app.tr("复制失败", "Copy failed")
                }.buttonStyle(SettingsButtonStyle()).disabled(app.delivery.diagnosticEvents.isEmpty)
                if !diagnosticFeedback.isEmpty { notice(diagnosticFeedback) }
            }
            SettingsCard(title: app.tr("数据与清理", "DATA & CLEANUP")) {
                notice(app.tr("工作台文稿、附件与版本长期保存在本机，清除暂存内容后仍会保留。请在工作台中删除。口述到工作台不调用文字服务，只有确认使用 AI 整理后才发送预览中的文字。",
                              "Studio documents, attachments and versions stay on this Mac until deleted in Studio. Dictating to Studio is local. AI editing sends the previewed text only after confirmation."))
                notice(app.tr("常用片段和项目词库保存在本机，清除暂存内容后仍会保留。可在对应设置页删除。插入片段时跳过文字服务与纠正学习。开启上下文校正后，普通听写会附上当前词库的相关词条与场景。",
                              "Snippets and vocabulary projects stay on this Mac until you delete them in Settings. Snippet expansion skips text services and correction learning. With context correction on, normal dictation includes relevant terms and the scene from the active vocabulary."))
                notice(app.tr("API 密钥仅保存在 Keychain。基础模型随应用提供，额外模型保存在 Tess 模型目录。最近结果、文字草稿、截图反馈和选区改稿在本机暂存 24 小时。",
                              "API credentials are stored only in Keychain. The basic model is included with Tess; downloaded models stay in its model directory. Recent results, text drafts, screenshot feedback and selection rewrites expire after 24 hours on this Mac."))
                notice(app.tr("确认后的纠正记忆独立保存在本机，可在“词库与学习 → 已学习内容”停用、删除或清空；清除暂存结果不会清空记忆。个人记忆不自动加入远端文字校正材料，不保存日常录音。",
                              "Confirmed correction memories stay separately on this Mac. Disable, delete or clear them in Vocabulary → Learned words. Clearing temporary results keeps memories. Personal memories are not automatically added to remote correction material; daily audio is not saved."))
                notice(app.tr("自动粘贴会短暂使用剪贴板并尽力恢复可恢复内容；仅当剪贴板没有被其他操作更改时恢复。显式复制会保留 Tess 内容。剪贴板管理器及通用剪贴板可能接触这些内容。",
                              "Pasting briefly uses the clipboard and restores recoverable content only if it has not changed. Explicit Copy keeps Tess content on the clipboard. Clipboard managers and Universal Clipboard may see it."))
                notice(app.tr("Tess 不建立账号、云中转或远程使用统计。第三方服务及目标应用的数据保留由对方决定。",
                              "Tess has no account, cloud relay or remote usage analytics. Third-party services and destination apps control their own data retention."))
                if let clearTemporaryNotice { notice(clearTemporaryNotice) }
                Button(app.tr("清除暂存内容…", "Clear temporary content…")) { clearTemporary = true }.disabled(app.busy)
                    .disabled(app.busy)
                    .buttonStyle(SettingsButtonStyle()).padding(.vertical, 12)
            }
        }
    }

    private var about: some View {
        SettingsCard(title: "TESS · \(appVersion)") {
            HStack(spacing: 20) {
                TessMascot(height: 130)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        TessWordmark(size: 40)
                        Text("苔丝").font(.system(size: 15, weight: .medium)).foregroundStyle(SettingsTheme.secondary)
                    }
                    Text(app.tr("Mac 上的语音输入、截图说明与文字整理。Apple Silicon · macOS 26+。",
                                "Voice input, screenshot notes and text editing on Mac. Apple Silicon · macOS 26+."))
                        .font(.system(size: 13)).foregroundStyle(SettingsTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 18)
            Rectangle().fill(SettingsTheme.border).frame(height: 0.5)
            SettingsRow(title: app.tr("使用帮助与更新", "Help & updates"), description: app.tr("查看快捷键、权限排查、隐私说明和安装更新方法。", "Shortcuts, permissions, privacy and installing updates.")) {
                Button(app.tr("打开帮助", "Open help")) {
                    if let url = Bundle.main.url(forResource: "Help", withExtension: "html") { NSWorkspace.shared.open(url) }
                }.buttonStyle(SettingsButtonStyle())
            }
            notice(app.tr("本地识别基于 speech-swift；Qwen3-ASR 与 Whisper 模型按各自许可使用。", "Local recognition uses speech-swift; Qwen3-ASR and Whisper models follow their respective licenses."))
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    private func preference<Value>(_ keyPath: WritableKeyPath<AppPreferences, Value>) -> Binding<Value> {
        Binding(get: { app.preferences[keyPath: keyPath] }, set: { app.preferences[keyPath: keyPath] = $0; app.savePreferences() })
    }
    private func notice(_ text: String, isError: Bool = false) -> some View {
        Text(text).font(.caption).lineSpacing(3).foregroundStyle(isError ? SettingsTheme.warning : SettingsTheme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.vertical, 9)
    }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
    private func modelIsDownloading(_ model: ASRModel) -> Bool {
        switch app.asr.states[model] {
        case .connecting, .fetchingManifest, .downloading, .verifying: true
        default: false
        }
    }
    private func openPermission(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }
    private func shortcutTitle(_ action: ShortcutAction) -> String {
        switch action {
        case .record: app.tr("语音输入 · 原文", "Voice input · Original")
        case .custom1: app.tr("自定义快捷键 1", "Custom shortcut 1")
        case .custom2: app.tr("自定义快捷键 2", "Custom shortcut 2")
        case .recordLight: app.tr("语音输入 · 轻量整理", "Voice input · Light cleanup")
        case .recordList: app.tr("语音输入 · 列表整理", "Voice input · List")
        case .recordPolish: app.tr("语音输入 · 自然润色", "Voice input · Polish")
        case .rewriteSelection: app.tr("语音修改选区", "Rewrite selection")
        case .screenshot: app.tr("选区截图", "Capture area")
        case .studio: app.tr("打开工作台", "Open Studio")
        case .studioVoice: app.tr("口述到工作台 · 再按停止", "Dictate to Studio · Press again to stop")
        case .result: app.tr("最近结果", "Recent result")
        }
    }
    private func shortcutControls(_ action: ShortcutAction) -> some View {
        HStack(spacing: 8) {
            ShortcutRecorder(label: app.preferences.activeBindings[action]?.label ?? app.tr("未绑定", "Unbound"),
                             prompt: app.tr("按键 · Esc 取消", "Keys · Esc cancels"),
                             accessibilityTitle: shortcutTitle(action), isEnabled: !app.busy, allowsFn: action.recordMode != nil,
                             onStart: { app.hotkeys.suspend() }, onFinish: { app.hotkeys.register(app.preferences.activeBindings) },
                             onBinding: { shortcutError = app.setShortcut(action, binding: $0) ? nil : app.hotkeys.lastError })
                .frame(width: 114, height: 31).allowsHitTesting(!app.busy)
            Menu {
                Button(app.tr("恢复默认快捷键", "Restore default shortcut")) {
                    shortcutError = app.setShortcut(action, binding: action.defaults) ? nil : app.hotkeys.lastError
                }.disabled(app.preferences.activeBindings[action] == action.defaults)
                Button(app.tr("清除快捷键", "Clear shortcut")) {
                    shortcutError = app.setShortcut(action, binding: nil) ? nil : app.hotkeys.lastError
                }.disabled(app.preferences.activeBindings[action] == nil)
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 28)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(app.tr("快捷键选项", "Shortcut options"))
                .accessibilityLabel(shortcutTitle(action) + app.tr("选项", " options"))
        }.disabled(app.busy)
    }
    private func testStatus(_ configuration: APIConfiguration) -> String {
        switch configuration.testStatus {
        case .untested: app.tr("尚未测试", "Not tested")
        case .changed: app.tr("配置已变更，请重新测试", "Configuration changed; test again")
        case .failed: app.tr("测试失败", "Test failed")
        case .passed: app.tr("连接通过，表达质量需人工确认", "Connection passed; review wording manually")
        }
    }
}

private struct SettingsScroll<Content: View>: View {
    let offset: CGFloat
    let remember: (CGFloat) -> Void
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        ScrollView { content }
            .scrollPosition($position)
            .onAppear { if offset > 0 { position.scrollTo(y: offset) } }
            .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y + $0.contentInsets.top) }
                action: { _, next in remember(next) }
    }
}

private struct DictationArtwork: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.07, green: 0.22, blue: 0.18),
                                Color(red: 0.12, green: 0.34, blue: 0.26),
                                Color(red: 0.28, green: 0.48, blue: 0.33)],
                       startPoint: .leading, endPoint: .trailing)
            .overlay {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    for i in 0..<25 {
                        let t = CGFloat(i) / 24
                        var line = Path()
                        line.move(to: CGPoint(x: w * 0.28, y: h + 20))
                        line.addCurve(to: CGPoint(x: w * 1.09, y: h * (t - 0.3)),
                                      control1: CGPoint(x: w * 0.64, y: h * (1.05 - t * 0.8)),
                                      control2: CGPoint(x: w * 0.65, y: h * (1.6 * t - 0.2)))
                        context.stroke(line, with: .color(SettingsTheme.leaf.opacity(0.19)), lineWidth: 0.75)
                    }
                }.accessibilityHidden(true)
            }
    }
}

private struct QuickActionStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        configuration.label.padding(16).background(SettingsTheme.card, in: shape)
            .overlay(shape.strokeBorder(hovering && enabled ? SettingsTheme.accent.opacity(0.5) : SettingsTheme.border))
            .contentShape(shape)
            .shadow(color: .black.opacity(hovering && enabled ? 0.07 : 0.02), radius: 5, y: 2)
            .opacity(enabled ? 1 : 0.55)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovering)
            .onHover { hovering = $0 }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case overview, general, speech, vocabulary, snippets, text, privacy, about
    var id: String { rawValue }
    var zh: String { switch self {
    case .overview: "概览"
    case .general: "通用与快捷键"
    case .speech: "语音识别"
    case .vocabulary: "词库与学习"
    case .snippets: "常用片段"
    case .text: "文字模型"
    case .privacy: "权限与数据"
    case .about: "关于 Tess"
    } }
    var en: String { switch self {
    case .overview: "Overview"
    case .general: "General & shortcuts"
    case .speech: "Speech recognition"
    case .vocabulary: "Vocabulary"
    case .snippets: "Snippets"
    case .text: "Text models"
    case .privacy: "Permissions & data"
    case .about: "About Tess"
    } }
    var icon: String { switch self {
    case .overview: "square.grid.2x2"
    case .general: "keyboard"
    case .speech: "waveform"
    case .vocabulary: "character.book.closed"
    case .snippets: "text.badge.plus"
    case .text: "text.alignleft"
    case .privacy: "lock.shield"
    case .about: "info.circle"
    } }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let label: String
    let prompt: String
    let accessibilityTitle: String
    let isEnabled: Bool
    let allowsFn: Bool
    let onStart: () -> Void
    let onFinish: () -> Void
    let onBinding: (ShortcutBinding) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderControl { ShortcutRecorderControl() }
    func updateNSView(_ view: ShortcutRecorderControl, context: Context) {
        view.label = label
        view.prompt = prompt
        view.enabled = isEnabled
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(accessibilityTitle)
        view.setAccessibilityValue(label)
        view.setAccessibilityHelp(prompt)
        view.setAccessibilityEnabled(isEnabled)
        view.allowsFn = allowsFn
        view.onStart = onStart
        view.onFinish = onFinish
        view.onBinding = onBinding
        view.needsDisplay = true
    }
    static func dismantleNSView(_ view: ShortcutRecorderControl, coordinator: ()) { view.finish() }
}

private final class ShortcutRecorderControl: NSView {
    var label = ""
    var prompt = ""
    var allowsFn = false
    var enabled = true
    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?
    var onBinding: ((ShortcutBinding) -> Void)?
    private var recording = false
    private var pendingFn: ShortcutBinding?
    override var acceptsFirstResponder: Bool { enabled }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        window?.makeFirstResponder(self)
    }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { beginRecording() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard enabled else { return false }
        beginRecording()
        return true
    }
    private func beginRecording() {
        guard enabled, !recording else { return }
        window?.makeFirstResponder(self)
        recording = true
        NotificationCenter.default.addObserver(self, selector: #selector(lostWindowFocus),
            name: NSWindow.didResignKeyNotification, object: window)
        onStart?()
        setAccessibilityValue(prompt)
        needsDisplay = true
    }
    override func keyDown(with event: NSEvent) {
        guard enabled else { return }
        guard recording else {
            if [36, 49, 76].contains(event.keyCode) { beginRecording() }
            else { super.keyDown(with: event) }
            return
        }
        guard !event.isARepeat else { return }
        if event.keyCode != 53 { onBinding?(ShortcutBinding.from(event)) }
        finish()
    }
    override func flagsChanged(with event: NSEvent) {
        guard recording, allowsFn else { super.flagsChanged(with: event); return }
        if event.keyCode == 63 {
            if event.modifierFlags.contains(.function) {
                pendingFn = ShortcutBinding(keyCode: 63, modifiers: ShortcutBinding.from(event).modifiers)
            } else if let pendingFn {
                onBinding?(pendingFn)
                finish()
            }
        } else if pendingFn != nil {
            let masks: [UInt16: NSEvent.ModifierFlags] = [54: .command, 55: .command, 56: .shift, 60: .shift, 58: .option, 61: .option, 59: .control, 62: .control]
            guard let mask = masks[event.keyCode] else { return }
            if event.modifierFlags.contains(mask) {
                pendingFn = ShortcutBinding(keyCode: 63, modifiers: ShortcutBinding.from(event).modifiers)
            } else if let pendingFn {
                onBinding?(pendingFn)
                finish()
            }
        }
    }
    override func resignFirstResponder() -> Bool { finish(); needsDisplay = true; return true }
    @objc private func lostWindowFocus() { finish() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
    func finish() {
        guard recording else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        recording = false
        pendingFn = nil
        setAccessibilityValue(label)
        onFinish?()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        (recording ? SettingsTheme.accentColor.withAlphaComponent(0.16) : SettingsTheme.accentColor.withAlphaComponent(0.08)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        if window?.firstResponder === self {
            SettingsTheme.accentColor.setStroke()
            let focus = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            focus.lineWidth = 2
            focus.stroke()
        }
        let text = recording ? prompt : label
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: SettingsTheme.foregroundColor, .paragraphStyle: paragraph]
        text.draw(in: NSRect(x: 4, y: (bounds.height - 14) / 2, width: bounds.width - 8, height: 15), withAttributes: attributes)
    }
}

private enum TessCommand: Hashable {
    case page(SettingsSection), prompts, result, paste, capture, help, studio
    var symbol: String {
        switch self {
        case .page(let page): page.icon
        case .prompts: "text.book.closed"
        case .result: "clock.arrow.circlepath"
        case .studio: "rectangle.split.3x1"
        case .paste: "doc.on.clipboard"
        case .capture: "viewfinder"
        case .help: "questionmark.circle"
        }
    }
    @MainActor func title(_ app: AppModel) -> String {
        switch self {
        case .page(let page): app.tr(page.zh, page.en)
        case .prompts: app.tr("提示词库", "Prompt library")
        case .result: app.tr("最近结果", "Latest result")
        case .studio: app.tr("工作台", "Studio")
        case .paste: app.manualText.isEmpty ? app.tr("粘贴文字", "Paste text") : app.tr("继续草稿", "Resume draft")
        case .capture: app.tr("选区截图", "Screenshot")
        case .help: app.tr("使用帮助", "User guide")
        }
    }
    var keywords: String {
        switch self {
        case .page(let page):
            let more = switch page {
            case .overview: "试说 主页 home practice"
            case .general: "键盘 热键 录音方式 预览 轻点 按住 界面语言 fn keyboard hotkey language preview"
            case .speech: "本地 模型 语音 麦克风 设备 识别语言 下载 离线 qwen whisper microphone audio input model download"
            case .vocabulary: "常用词 术语 项目 批量 导入 纠正 记忆 上下文 校正 场景 learn words memory correction project import"
            case .snippets: "固定回复 常用语 语音口令 插入我的 模板 短语 insert my template phrase reply"
            case .text: "文字服务 配置 密钥 测试 api key provider test"
            case .privacy: "隐私 授权 辅助功能 屏幕录制 清除 清空 诊断 粘贴 accessibility diagnostics privacy clear"
            case .about: "版本 更新 update version"
            }
            return page.zh + " " + page.en + " " + more
        case .prompts: return "提示词 模板 翻译 润色 指令 prompt template translate"
        case .result: return "历史 最近结果 原文 回看 history original result"
        case .studio: return "工作台 口述 素材 文稿 表格 导出 studio draft material markdown pdf"
        case .paste: return "粘贴文字 整理 草稿 编辑 clipboard edit paste draft"
        case .capture: return "截图 标注 画笔 文字提取 图片 截屏 ocr annotation capture screenshot"
        case .help: return "帮助 说明 使用 help guide"
        }
    }
}

private struct CommandFinder: View {
    let app: AppModel
    let choose: (TessCommand) -> Void
    @State private var query = ""
    @State private var index = 0
    @State private var refocus = 0
    @Environment(\.dismiss) private var dismiss

    private var results: [TessCommand] {
        let actions: [TessCommand] = app.busy ? [] : [.studio, .result, .capture, .paste]
        let all = actions + [.prompts] + SettingsSection.allCases.map(TessCommand.page) + [.help]
        let tokens = query.split(whereSeparator: \.isWhitespace)
        return all.filter { candidate in
            tokens.allSatisfy { (candidate.title(app) + " " + candidate.keywords).localizedStandardContains(String($0)) }
        }
    }

    var body: some View {
        let matches = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(SettingsTheme.secondary)
                CommandQueryField(text: $query, placeholder: app.tr("查找功能或设置", "Find an action or setting"),
                                  refocus: refocus, step: { delta in
                    if !matches.isEmpty { index = (index + delta + matches.count) % matches.count }
                }, submit: {
                    if matches.indices.contains(index) { choose(matches[index]) }
                }, cancel: { dismiss() }).frame(height: 23)
                Button("Esc") { dismiss() }.buttonStyle(SettingsButtonStyle()).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Text(app.tr("没找到匹配的功能", "No matching action")).font(.headline)
                    Text(app.tr("试试“麦克风”“截图”或“快捷键”", "Try microphone, capture or shortcuts"))
                    Button(app.tr("查看全部", "Show all")) { query = ""; refocus += 1 }.buttonStyle(SettingsButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(matches.enumerated()), id: \.element) { i, command in
                                Button { choose(command) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: command.symbol).frame(width: 20)
                                        Text(command.title(app))
                                        Spacer()
                                        if i == index { Image(systemName: "return") }
                                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                                }.buttonStyle(SettingsNavigationStyle(isSelected: index == i)).id(i)
                                    .accessibilityAddTraits(index == i ? .isSelected : [])
                            }
                        }.padding(10)
                    }
                    .onChange(of: index) { _, value in proxy.scrollTo(value) }
                    .onChange(of: query) { _, _ in proxy.scrollTo(0, anchor: .top) }
                }
            }
        }
        .onChange(of: query) { _, _ in index = 0 }
        .onAppear { refocus += 1 }
        .frame(width: 500, height: 414)
        .background(SettingsTheme.background).foregroundStyle(SettingsTheme.foreground)
    }

}

/// Let the field editor finish IME composition before treating arrows and Return as commands.
private struct CommandQueryField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let refocus: Int
    let step: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: CommandQueryField
        var generation = -1
        init(_ field: CommandQueryField) { self.field = field }

        func controlTextDidChange(_ notification: Notification) {
            guard let input = notification.object as? NSTextField else { return }
            field.text = input.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): field.step(1)
            case #selector(NSResponder.moveUp(_:)): field.step(-1)
            case #selector(NSResponder.insertNewline(_:)): field.submit()
            case #selector(NSResponder.cancelOperation(_:)): field.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let input = NSTextField()
        input.isBordered = false
        input.drawsBackground = false
        input.usesSingleLineMode = true
        input.font = .systemFont(ofSize: 16)
        input.delegate = context.coordinator
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return input
    }
    func updateNSView(_ input: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.field = self
        input.placeholderString = placeholder
        input.setAccessibilityLabel(placeholder)
        if input.stringValue != text { input.stringValue = text }
        if coordinator.generation != refocus {
            coordinator.generation = refocus
            DispatchQueue.main.async { [weak input] in
                if let input { input.window?.makeFirstResponder(input) }
            }
        }
    }
}
