import AppKit
import SwiftUI

@MainActor
enum FeedbackRecovery {
  private static var window: NSWindow?
  private final class WindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
      (notification.object as? NSWindow)?.contentView = nil
      FeedbackRecovery.window = nil
    }
  }
  private static let delegate = WindowDelegate()
  private static var expiry: Task<Void, Never>?

  static func store(_ app: AppModel) -> FeedbackDraftStore {
    FeedbackDraftStore(directory: app.capture.capturesDirectory.deletingLastPathComponent()
      .appendingPathComponent("FeedbackDrafts", isDirectory: true))
  }

  static func saveLatestCapture(_ session: FeedbackSession) -> String? {
    let app = session.app
    let document = session.document
    guard let source = document.source, let url = app.imageURL, url.lastPathComponent == source.name else { return nil }
    guard source.matches(url) else {
      return session.tr("最近截图已变化，未覆盖。请从最近结果重新标注。", "The capture changed. Reopen the latest result to edit it.")
    }
    do {
      let image = try FeedbackOutput.redactedCrop(base: session.base, document: document)
      let sx = source.frame.width / CGFloat(session.base.width)
      let sy = source.frame.height / CGFloat(session.base.height)
      let frame = CGRect(x: source.frame.minX + document.crop.minX * sx, y: source.frame.maxY - document.crop.maxY * sy,
                         width: document.crop.width * sx, height: document.crop.height * sy)
      let bitmap = NSBitmapImageRep(cgImage: image)
      bitmap.size = frame.size
      let target = ScreenshotSelection(image: image, frame: frame, screenFrame: app.capture.placement?.screenFrame ?? .zero)
      guard let png = bitmap.representation(using: .png, properties: [:]),
            app.capture.replaceImage(at: url, pngData: png, selection: target) else { throw CocoaError(.fileWriteUnknown) }
      session.captureSaved(png)
      return nil
    } catch { return session.tr("未能保存最近截图，请重试。", "Could not save the latest capture. Try again.") }
  }

  static func startExpiry(app: AppModel) {
    expiry?.cancel()
    let drafts = store(app)
    expiry = Task {
      while !Task.isCancelled {
        let now = Date.now
        let remaining = try? drafts.list(now: now)
        let next = remaining?.last?.updated.addingTimeInterval(FeedbackDraftStore.lifetime).timeIntervalSince(now)
        // Recheck after sleep/wake and discover newly created drafts.
        try? await Task.sleep(for: .seconds(max(1, min(next ?? 60, 60))))
      }
    }
  }

  static func clearAll(app: AppModel) throws {
    FeedbackSession.invalidateAll(for: app)
    window?.close()
    try store(app).clearAll()
  }

  static func open(app: AppModel) {
    if let window, window.isVisible {
      window.makeKeyAndOrderFront(nil)
    } else {
      let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 880, height: 560),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
      panel.title = app.tr("Tess · 截图反馈草稿", "Tess · Feedback drafts")
      panel.minSize = CGSize(width: 620, height: 410)
      panel.isReleasedWhenClosed = false
      panel.delegate = delegate
      panel.contentView = NSHostingView(rootView: FeedbackDraftBrowser(app: app))
      panel.center()
      window = panel
      panel.makeKeyAndOrderFront(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
  }
}

@MainActor
private struct FeedbackDraftBrowser: View {
  let app: AppModel
  @State private var drafts: [FeedbackDraftStore.Snapshot] = []
  @State private var session: FeedbackSession?
  @State private var error: String?
  @State private var deleting: UUID?

  var body: some View {
    Group {
      if let session {
        VStack(spacing: 0) {
          HStack {
            Button { session.cancelVoice(); self.session = nil; refresh() } label: {
              Label(app.tr("全部草稿", "All drafts"), systemImage: "chevron.left")
            }
            Spacer()
          }.padding(8)
          Divider()
          HSplitView {
            FeedbackCanvas(session: session).frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
            FeedbackPanel(session: session, saveCapture: { FeedbackRecovery.saveLatestCapture(session) }).frame(minWidth: 300, idealWidth: 340, maxWidth: 450)
          }
        }
      } else {
        VStack(alignment: .leading) {
          HStack {
            Text(app.tr("近 24 小时的反馈草稿", "Feedback drafts from the last 24 hours")).font(.title2)
            Spacer()
            Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
          }
          if drafts.isEmpty {
            ContentUnavailableView(app.tr("暂无反馈草稿", "No feedback drafts"), systemImage: "photo.on.rectangle")
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            List(drafts, id: \.document.id) { draft in
              HStack {
                Button { restore(draft.document.id) } label: {
                  VStack(alignment: .leading) {
                    Text(draft.document.notes.first?.text.nonEmptyFeedbackTitle ?? app.tr("截图反馈", "Screenshot feedback"))
                      .font(.headline).lineLimit(1)
                    Text("\(draft.document.notes.count) " + app.tr("条 · ", "notes · ") + draft.updated.formatted())
                      .font(.caption).foregroundStyle(.secondary)
                  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { deleting = draft.document.id } label: { Image(systemName: "trash") }
                  .help(app.tr("清除草稿", "Clear draft"))
              }.padding(.vertical, 4)
            }
          }
          if let error { Text(error).font(.callout) }
        }.padding(18)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { refresh() }
    .onDisappear { session?.cancelVoice() }
    .alert(app.tr("清除这份反馈草稿？", "Clear this draft?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
      Button(app.tr("清除", "Clear"), role: .destructive) {
        if let deleting {
          do {
            try FeedbackRecovery.store(app).clear(deleting)
            FeedbackSession.existing(deleting)?.clear()
            refresh()
          } catch { self.error = app.tr("清除失败，请重试。", "Could not clear the draft.") }
        }
      }
      Button(app.tr("取消", "Cancel"), role: .cancel) {}
    }
  }

  private func refresh() {
    do { drafts = try FeedbackRecovery.store(app).list(); error = nil }
    catch { self.error = app.tr("无法读取草稿目录。", "Could not read the drafts directory.") }
  }

  private func restore(_ id: UUID) {
    do {
      let (document, image) = try FeedbackRecovery.store(app).restore(id)
      session = FeedbackSession.existing(id) ?? FeedbackSession(image: image, app: app, restored: document)
    } catch {
      refresh()
      self.error = app.tr("草稿已过期或无法读取。", "This draft has expired or could not be read.")
    }
  }
}

private extension String {
  var nonEmptyFeedbackTitle: String? { isEmpty ? nil : self }
}
