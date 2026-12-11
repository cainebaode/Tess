import AppKit
import AVFoundation
import SwiftUI
import Combine

struct OnboardingView: View {
  @Bindable var app: AppModel
  @State private var microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
  @State private var requestingMicrophone = false
  @State private var accessibilityAllowed = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var titleFocused: Bool
  private var step: Int { min(4, max(0, app.preferences.onboardingStep ?? 0)) }
  private var model: ASRModel { app.asr.selectedModel }
  private var downloading: Bool {
    switch app.asr.states[model] {
    case .connecting, .fetchingManifest, .downloading, .verifying: true
    default: false
    }
  }
  private var ready: Bool { microphoneAllowed && accessibilityAllowed && app.asr.isReady(model) }
  private var steps: [String] {
    app.preferences.language.usesChinese
      ? ["欢迎", "权限", "语音模型", "试说", "输入确认"]
      : ["Welcome", "Access", "Model", "Practice", "Confirm"]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 10) {
        TessAvatar(size: 36)
        TessWordmark(size: 30)
        Text(app.tr("初次设置", "Setup")).font(.callout).foregroundStyle(SettingsTheme.secondary)
        Spacer()
        Picker(app.tr("语言", "Language"), selection: $app.preferences.language) {
          Text("简体中文").tag(InterfaceLanguage.chinese)
          Text("English").tag(InterfaceLanguage.english)
          Text(app.tr("跟随系统", "System")).tag(InterfaceLanguage.system)
        }.labelsHidden().frame(width: 125, alignment: .trailing)
          .onChange(of: app.preferences.language) { _, _ in app.savePreferences() }
      }
      progress
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          switch step {
          case 0: welcome
          case 1: permissions
          case 2: speechModel
          case 3: practice
          default: externalInput
          }
          LocalStorageNotice(app: app)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
      }
      .scrollBounceBehavior(.basedOnSize)
      .id(step)
      .transition(.opacity)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: step)
      Divider()
      HStack(spacing: 14) {
        if step > 0 {
          Button { move(to: step - 1) } label: { Label(app.tr("上一步", "Back"), systemImage: "chevron.left") }
            .buttonStyle(SettingsButtonStyle()).disabled(app.busy)
        }
        Text(nextHint).font(.callout).foregroundStyle(SettingsTheme.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if step < 4 {
          Button(app.tr(step == 0 ? "开始设置" : "继续", step == 0 ? "Get started" : "Continue")) { move(to: step + 1) }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!canContinue || app.busy)
        } else {
          Button(app.tr("已确认输入成功，完成", "Text appeared — finish")) {
            refreshPermissions()
            guard ready, app.preferences.onboardingPracticePassed == true, !app.busy else { return }
            app.preferences.completedOnboarding = true
            app.savePreferences()
            app.hideWindows?()
          }.buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!ready || app.preferences.onboardingPracticePassed != true || app.busy)
        }
      }
    }
    .padding(.horizontal, 32).padding(.top, 42).padding(.bottom, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(SettingsWindowBackdrop().ignoresSafeArea()).foregroundStyle(SettingsTheme.foreground)
    .tint(SettingsTheme.accent)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPermissions() }
    .task(id: step) {
      refreshPermissions()
      titleFocused = true
      // Settings may remain open beside Tess. Only poll on the permission page.
      while step == 1, !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        if NSApp.isActive || NSApp.windows.contains(where: { $0.isVisible }) { refreshPermissions() }
      }
    }
  }

  private var progress: some View {
    HStack(spacing: 8) {
      ForEach(steps.indices, id: \.self) { index in
        let stage = HStack(spacing: 6) {
          if index < step {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
          } else {
            Text("\(index + 1)").monospacedDigit().font(.caption.bold())
              .frame(width: 19, height: 19)
              .foregroundStyle(index == step ? SettingsTheme.onAccent : SettingsTheme.secondary)
              .background(index == step ? SettingsTheme.accent : SettingsTheme.border, in: Circle())
          }
          Text(steps[index]).font(.callout.weight(index == step ? .semibold : .regular))
            .foregroundStyle(index == step ? SettingsTheme.foreground : SettingsTheme.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .background(index == step ? SettingsTheme.accent.opacity(0.11) : Color.clear, in: Capsule())
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.tr("第 \(index + 1) 步，\(steps[index])", "Step \(index + 1), \(steps[index])"))
        if index < step {
          Button { move(to: index) } label: { stage }.buttonStyle(.plain).disabled(app.busy)
            .help(app.tr("回到\(steps[index])", "Return to \(steps[index])"))
        } else {
          stage.accessibilityValue(index == step ? app.tr("当前步骤", "Current") : "")
        }
      }
    }
  }

  private var nextHint: String {
    switch step {
    case 0: app.tr("设置进度会保留，可从菜单栏继续。", "Resume setup anytime from the menu bar.")
    case 1: canContinue ? app.tr("两项权限均已允许。", "Both permissions granted.")
                        : app.tr("还需允许 \((microphoneAllowed ? 0 : 1) + (accessibilityAllowed ? 0 : 1)) 项权限。", "Allow both permissions to continue.")
    case 2: canContinue ? app.tr("接下来试说一句。", "Next, try a sentence.") : app.tr("请等待语音模型就绪。", "Wait for the speech model to be ready.")
    case 3: canContinue ? app.tr("试说完成，可前往其他应用验证。", "Practice complete. Test in another app next.")
                        : app.tr("完成一次语音识别后继续。", "Complete a practice recording to continue.")
    default: app.tr("请亲自确认文字已进入输入框。", "Check that your text appeared in the field.")
    }
  }

  private var canContinue: Bool {
    switch step {
    case 1: microphoneAllowed && accessibilityAllowed
    case 2: app.asr.isReady(model)
    case 3: ready && app.preferences.onboardingPracticePassed == true
    default: true
    }
  }

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(spacing: 24) {
        heading(app.tr("说出来，写下来。", "Speak it. See it typed."),
                app.tr("先点击输入框，再按住 Fn 说话，松开结束。\n也可以轻点一次开始，再点一次结束。",
                       "Click a text field, hold Fn to speak, then release to type. Or tap Fn once to start and again to stop."))
        TessMascot(height: 158)
      }
      SettingsCard(title: app.tr("在这台 Mac 上", "ON THIS MAC")) {
        feature("waveform", app.tr("本地听写", "On-device dictation"),
                app.tr("语音在本机识别，基础听写无需账号或 API Key。", "Dictate locally without an account or API key."))
        Divider()
        feature("viewfinder", app.tr("截图与标注", "Capture and annotate"),
                app.tr("选区、画箭头或提取文字。首次截图时再申请屏幕权限。", "Select an area, draw an arrow or extract text. Screen access is requested on first use."))
      }
    }
  }

  private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
    HStack(spacing: 14) {
      Image(systemName: symbol).font(.title2).foregroundStyle(SettingsTheme.accent).frame(width: 30).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(detail).font(.callout).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }.padding(.vertical, 12)
  }

  private var permissions: some View {
    VStack(alignment: .leading, spacing: 18) {
      heading(app.tr("允许 Tess 聆听和输入", "Let Tess listen and type"),
              app.tr("在系统设置中打开 Tess 旁的开关，回到这里即可查看授权状态。", "In System Settings, turn on the switch next to Tess. Return here to check access."))
      SettingsCard(title: app.tr("听写需要两项权限", "TWO PERMISSIONS FOR DICTATION")) {
        permissionRow(allowed: microphoneAllowed, title: app.tr("麦克风", "Microphone"), icon: "mic",
                      detail: app.tr("只在开始录音后采集声音。", "Audio capture begins when you start recording."),
                      request: AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined ? app.tr("允许访问", "Allow access") : app.tr("打开设置", "Open Settings")) {
          if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            guard !requestingMicrophone else { return }
            requestingMicrophone = true
            Task {
              _ = await AVCaptureDevice.requestAccess(for: .audio)
              requestingMicrophone = false
              refreshPermissions()
            }
          } else { openPermission("Privacy_Microphone") }
        }.disabled(requestingMicrophone)
        Divider()
        permissionRow(allowed: accessibilityAllowed, title: app.tr("辅助功能", "Accessibility"), icon: "accessibility",
                      detail: app.tr("响应快捷键，把文字写进选中的输入框。", "Listen for shortcuts and insert text into the selected field."),
                      request: app.tr("打开设置", "Open Settings")) {
          app.delivery.requestAccessibilityPermission()
          openPermission("Privacy_Accessibility")
        }
      }
      Label(app.tr("仅在首次截图时单独申请屏幕权限。", "Screen access is requested separately on the first capture."), systemImage: "info.circle")
        .font(.callout).foregroundStyle(SettingsTheme.secondary)
    }
  }

  private var speechModel: some View {
    VStack(alignment: .leading, spacing: 18) {
      heading(app.tr("准备本地语音识别", "Prepare local dictation"),
              app.asr.usesBundledModel(model)
              ? app.tr("基础语音模型已随应用提供，可以直接离线使用。其他模型可稍后在设置中选择。", "The basic speech model is included. Dictate offline right away; more models are available in Settings.")
              : app.tr("首次下载后即可离线听写。其他模型可稍后在设置中选择。", "Download once to dictate offline. More models are available in Settings."))
      SettingsCard(title: model.title) {
        VStack(alignment: .leading, spacing: 14) {
          let progress = app.asr.downloadProgress[model]
          let total = progress?.total ?? model.estimatedBytes
          if !app.asr.usesBundledModel(model) {
            Text(app.tr("下载约 \(bytes(total)) · 需要 \(bytes(ASRModel.requiredFreeBytes(for: total))) 可用空间", "About \(bytes(total)) to download · \(bytes(ASRModel.requiredFreeBytes(for: total))) free space needed"))
          }
          if app.asr.isReady(model) {
            Label(app.tr("模型已校验，可以继续", "Model verified. Ready to continue"), systemImage: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
          } else if downloading {
            ProgressView(value: progress?.fraction)
            switch app.asr.states[model] {
            case .connecting: Text(app.tr("正在连接模型源", "Connecting to model source"))
            case .fetchingManifest: Text(app.tr("正在获取文件清单", "Loading file list"))
            case .verifying: Text(app.tr("正在校验模型", "Verifying model"))
            default: Text(app.tr("正在下载模型", "Downloading model"))
            }
            if let progress { Text("\(bytes(progress.received)) / \(bytes(total))").monospacedDigit() }
            Button(app.tr("取消下载", "Cancel download")) { app.asr.cancelDownload(model) }.buttonStyle(SettingsButtonStyle())
          } else {
            if let error = app.asr.lastError { Text(error).foregroundStyle(SettingsTheme.warning).textSelection(.enabled) }
            Button(app.tr("下载语音模型", "Download speech model")) {
              app.savePreferences()
              Task { await app.asr.download(model) }
            }.buttonStyle(.borderedProminent).controlSize(.large)
          }
          Text(app.asr.usesBundledModel(model)
               ? app.tr("Qwen3-ASR · Apache 2.0 · 音频仅在本机处理", "Qwen3-ASR · Apache 2.0 · Audio stays on this Mac")
               : app.tr("来源：Hugging Face。下载失败可重试，完整文件会保留。", "Source: Hugging Face. Retry keeps completed files."))
            .font(.caption).foregroundStyle(SettingsTheme.secondary)
        }.padding(.vertical, 12)
      }
    }
  }

  private var shortcutInstruction: String {
    guard let binding = app.preferences.bindings[.record] else {
      return app.tr("先在设置中绑定听写快捷键。", "Assign a dictation shortcut in Settings first.")
    }
    if !app.preferences.holdToRecord {
      return app.tr("按一次 \(binding.label) 开始说话，再按一次结束。", "Press \(binding.label) to speak. Press again to stop.")
    }
    return app.tr("按住 \(binding.label) 说话，松开结束。", "Hold \(binding.label) to speak, then release to finish.")
  }

  private var practice: some View {
    VStack(alignment: .leading, spacing: 14) {
      heading(app.tr("试说一句", "Try a sentence"), shortcutInstruction + app.tr("也可以用下方按钮，练习文字只显示在这里。", " Or use the button below. Practice text stays here."))
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label(app.tr("本机试说", "Local practice"), systemImage: "waveform").font(.headline)
          Spacer()
          if app.isRecording {
            ProgressView(value: Double(app.recorder.levelHistory.last ?? 0)).frame(width: 120)
              .accessibilityLabel(app.tr("麦克风音量", "Microphone level"))
          } else if app.busy {
            ProgressView().controlSize(.small)
          } else if app.preferences.onboardingPracticePassed == true {
            Label(app.tr("已完成识别", "Recognized"), systemImage: "checkmark.circle.fill").foregroundStyle(SettingsTheme.accent)
          }
        }
        let transcript = app.isPracticing ? app.liveTranscript : app.practiceTranscript
        Text(transcript.isEmpty ? app.tr("可以试试说「今天下午三点，提醒我检查设置」。", "Try saying “Remind me to review my settings at three.”") : transcript)
          .font(.system(size: 17)).lineSpacing(3).textSelection(.enabled)
          .foregroundStyle(transcript.isEmpty ? SettingsTheme.secondary : SettingsTheme.foreground)
          .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
        if !app.status.isEmpty { Text(app.status).font(.callout).foregroundStyle(SettingsTheme.secondary) }
        HStack {
          if app.isRecording {
            Button(app.tr("结束试说", "Finish recording")) { app.stopRecording() }.buttonStyle(.borderedProminent)
          } else {
            Button(app.tr("开始试说", "Start practice")) { app.startRecording(mode: .raw) }
              .buttonStyle(.borderedProminent).disabled(app.busy || !ready)
          }
          if app.busy { Button(app.tr("取消", "Cancel")) { app.cancel() }.buttonStyle(SettingsButtonStyle()) }
          Spacer()
          if !ready {
            Button(app.tr("返回检查权限或模型", "Check permissions or model")) { move(to: microphoneAllowed && accessibilityAllowed ? 2 : 1) }
              .buttonStyle(SettingsButtonStyle()).disabled(app.busy)
          }
        }
      }
      .padding(18).background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      HStack {
        Button(app.tr("调整快捷键或麦克风", "Adjust shortcut or microphone")) { app.showSettings(.general) }
        if app.preferences.bindings[.record]?.isFn == true {
          Button(app.tr("Fn 系统设置", "Fn system settings")) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
          }
        }
      }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
      if app.preferences.bindings[.record]?.isFn == true {
        Text(app.tr("若 Fn 同时弹出表情或系统听写，请将键盘设置中的 Fn 动作改为“不执行操作”。", "If Fn opens emoji or system dictation, set its action to Do Nothing in Keyboard settings."))
          .font(.callout).foregroundStyle(SettingsTheme.secondary)
      }
    }
  }

  private var externalInput: some View {
    VStack(alignment: .leading, spacing: 16) {
      heading(app.tr("把文字写进其他应用", "Try another app"),
              app.tr("试说已经完成。最后用常用的输入框确认一次实际输入。", "Practice is complete. Check that dictation works in a field you use."))
      SettingsCard(title: app.tr("输入确认", "CHECK DICTATION")) {
        feature("1.circle", app.tr("点击一个空白输入框", "Click an empty text field"),
                app.tr("打开「文本编辑」或常用应用，将光标放到正文中。", "Open TextEdit or another app and place the cursor in a document."))
        Divider()
        feature("2.circle", app.tr("说一句话", "Dictate a sentence"), shortcutInstruction)
        Divider()
        feature("3.circle", app.tr("检查输入的文字", "Check the text"),
                app.tr("看到文字后返回这里。Tess 不会自动发送消息。", "Return here once the text appears. Tess never sends messages automatically."))
      }
      HStack {
        Button(app.tr("打开文本编辑", "Open TextEdit")) {
          if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
          }
        }
        Button(app.tr("检查权限与快捷键", "Check permissions and shortcuts")) { app.showSettings(.general) }
        if !ready { Button(app.tr("返回检查", "Back to setup")) { move(to: microphoneAllowed && accessibilityAllowed ? 2 : 1) } }
      }.buttonStyle(SettingsButtonStyle()).disabled(app.busy)
      Text(app.tr("若只提示“已复制”，请检查辅助功能权限，重新点击输入框后再试。", "If Tess only says Copied, check Accessibility access, refocus the field and try again."))
        .font(.callout).foregroundStyle(SettingsTheme.secondary)
    }
  }

  private func heading(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(title).font(.system(size: 28, weight: .semibold))
        .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
      Text(detail).font(.system(size: 15)).lineSpacing(3).foregroundStyle(SettingsTheme.secondary).fixedSize(horizontal: false, vertical: true)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func permissionRow(allowed: Bool, title: String, icon: String, detail: String, request: String, action: @escaping () -> Void) -> some View {
    HStack(spacing: 16) {
      feature(icon, title, detail)
      Spacer(minLength: 0)
      if allowed {
        Label(app.tr("已允许", "Allowed"), systemImage: "checkmark.circle.fill")
          .foregroundStyle(SettingsTheme.accent).accessibilityLabel(title + app.tr("已允许", " allowed"))
      } else {
        Button(request, action: action).buttonStyle(SettingsButtonStyle())
          .accessibilityLabel(title + " · " + request)
      }
    }.padding(.vertical, 5)
  }

  private func move(to value: Int) {
    guard !app.busy, (0...4).contains(value), value < step || (value == step + 1 && canContinue) else { return }
    titleFocused = false
    app.preferences.onboardingStep = value
    app.savePreferences()
  }
  private func refreshPermissions() {
    microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    let allowed = app.delivery.hasAccessibilityPermission
    if allowed != accessibilityAllowed { accessibilityAllowed = allowed; app.hotkeys.refreshFn() }
  }
  private func openPermission(_ anchor: String) {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
  }
  private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
