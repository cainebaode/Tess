import AppKit
import SwiftUI

@main @MainActor struct HUDLayoutCheck {
    static func checkRecordingSpirit() {
        let side = 88 // The HUD's 44pt slot at Retina scale.
        func pixels(_ spirit: RecordingSpirit) -> [UInt8] {
            let view = spirit.frame(width: 44, height: 44).background(.white)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage, image.width == side, image.height == side else {
                preconditionFailure("Spirit must fit its 44pt slot")
            }
            // Rendering to grayscale makes edge checks independent of RGBA byte order.
            var buffer = [UInt8](repeating: 0, count: side * side)
            buffer.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                                        bitsPerComponent: 8, bytesPerRow: side,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            return buffer
        }
        let soft = pixels(RecordingSpirit(phase: .recording, elapsed: 0.5, level: 0.12, quiet: false, reducedMotion: false))
        let loud = pixels(RecordingSpirit(phase: .recording, elapsed: 0.5, level: 0.86, quiet: false, reducedMotion: false))
        precondition(zip(soft, loud).filter { abs(Int($0.0) - Int($0.1)) > 8 }.count > 100,
                     "A louder syllable must visibly change the character")
        // Identical poses can differ by one grayscale unit after rasterization.
        func assertStill(_ first: RecordingSpirit, _ second: RecordingSpirit) {
            precondition(first.currentPose == second.currentPose, "The character moved while still")
            precondition(zip(pixels(first), pixels(second)).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 },
                         "The rendered character changed while still")
        }
        assertStill(RecordingSpirit(phase: .recording, elapsed: 2.4, level: 0.1, quiet: true, reducedMotion: false),
                    RecordingSpirit(phase: .recording, elapsed: 3.4, level: 0, quiet: true, reducedMotion: false))
        assertStill(RecordingSpirit(phase: .recording, elapsed: 0.4, level: 0.8, quiet: false, reducedMotion: true),
                    RecordingSpirit(phase: .completed, elapsed: 0.9, level: 0, quiet: true, reducedMotion: true))
        let jump = pixels(RecordingSpirit(phase: .completed, elapsed: 0.345, level: 0, quiet: true, reducedMotion: false))
        let rest = RecordingSpirit(phase: .completed, elapsed: 0.9, level: 0, quiet: true, reducedMotion: false)
        precondition(jump != pixels(rest) && rest.currentPose == RecordingSpirit.Pose(), "The completion hop must settle")
        for i in 0..<side {
            precondition([jump[i], jump[side * (side - 1) + i], jump[i * side], jump[(i + 1) * side - 1]]
                .allSatisfy { $0 > 248 }, "The full silhouette and shadow must stay inside the slot")
        }
    }

    static func main() throws {
        _ = NSApplication.shared
        checkRecordingSpirit()
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let text = "请检查 token、PRD 和 SwiftUI 的状态。This sentence keeps short English words together.\n保留段落以及 /tmp/long_project_name/requirements/PRD_document.json 的原始内容。"
        let levels: [Float] = [0, 0.04, 0.18, 0.31, 0.14, 0.43, 0.62, 0.94, 0.58, 0.25, 0.19, 0.61, 0.39, 0.3, 0.1, 0,
                               0.1, 0.24, 0.38, 0.27, 0.14, 0.38, 0.91, 0.65, 0.38, 0.23, 0.14, 0.33, 0.24, 0.18, 0.13, 0.06]
        var heights: [CGFloat] = []
        var layouts = 0
        func measure(_ snapshot: HUDSnapshot, _ name: String? = nil, quiet: Bool = false,
                     width: CGFloat = 400, height: CGFloat = 144, collapsed: Bool = false) throws -> CGFloat {
            let host = NSHostingView(rootView: HUDView(snapshot: snapshot, previewReduceMotion: quiet,
                                                       cardWidth: width, transcriptHeight: height, transcriptCollapsed: collapsed).padding(16))
            let size = host.fittingSize
            precondition(size.width == width + 32 && size.height < 470, "HUD must fit the notebook display")
            layouts += 1
            if let name {
                host.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.12))
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
                window.orderOut(nil)
            }
            return size.height
        }

        for english in [false, true] {
            let lang = english ? "en" : "zh"
            func tr(_ zh: String, _ en: String) -> String { english ? en : zh }
            let phases: [(HUDPhase, String, String)] = [
                (.preparing, tr("正在准备麦克风…", "Preparing microphone…"), tr("就绪后即可说话 · Esc 取消", "Speak when ready · Esc cancels")),
                (.recording, tr("正在听", "Listening"), tr("松开快捷键结束 · Esc 取消", "Release your shortcut to finish · Esc cancels")),
                (.transcribing, tr("正在生成最终转录", "Finalizing transcript"), tr("录下的声音在本机处理", "Audio is processed on this Mac")),
                (.processing, tr("正在整理文字", "Editing text"), tr("文字发送至 example.com", "Text sent to example.com")),
                (.delivering, tr("正在输出", "Delivering text"), tr("核对本次输入位置", "Checking this session’s input position")),
                (.copied, tr("已复制文字", "Text copied"), tr("焦点已改变。已复制，回到输入框后按 ⌘V 粘贴。", "Focus changed. Copied. Return to the text field and press ⌘V.")),
                (.completed, tr("文字已准备好", "Text is ready"), tr("已尝试粘贴，请在目标应用确认。", "Paste attempted. Check the destination app.")),
                (.selectingTarget, tr("选择输入位置", "Choose an input position"), tr("请点击目标输入框，再点这里的“确认位置”。", "Click the destination field, then choose Confirm destination here.")),
                (.failed, tr("暂时未能完成", "Couldn’t finish"), tr("识别未完成，可重试识别。", "Could not transcribe the recording. Try again."))
            ]
            for count in [1, 3, 15] {
                for (phase, title, subtitle) in phases {
                    let snapshot = HUDSnapshot(phase: phase, title: title, subtitle: subtitle,
                                               mode: tr("轻量整理", "Light edit"), elapsed: 83, levels: levels,
                                               canRetry: phase == .failed, isEnglish: english,
                                               confirmTitle: tr("确认位置", "Confirm destination"),
                                               transcript: phase == .preparing ? "" : String(repeating: text, count: count),
                                               canUseOriginal: phase == .processing)
                    let name = phase == .recording ? "hud-\(lang)" : "\(phase)-\(lang)"
                    heights.append(try measure(snapshot, count == 3 ? name : nil, quiet: count == 15))
                }
            }
            let permission = HUDSnapshot(phase: .failed, title: tr("截图需要屏幕权限", "Screen permission needed"),
                                         subtitle: tr("在系统设置中允许 Tess 录制屏幕后重试。若已开启，请退出并重新打开 Tess。",
                                                      "Allow Tess to record the screen in System Settings, then retry. If already enabled, quit and reopen Tess."),
                                         canRetry: true, isEnglish: english, canShowResult: false,
                                         retryTitle: tr("重试截图", "Retry capture"), settingsTitle: tr("打开设置", "Open Settings"))
            let permissionHeight = try measure(permission, "permission-\(lang)")
            let cancellationHeight = try measure(HUDSnapshot(phase: .cancelled, title: tr("已取消", "Cancelled"), isEnglish: english))
            precondition(permissionHeight < heights[0] && cancellationHeight < permissionHeight)
            var warning = HUDSnapshot(phase: .recording, title: tr("正在听", "Listening"),
                                      subtitle: tr("实时转录暂不可用，录音仍在继续；结束后识别完整内容。",
                                                   "Live preview unavailable. Recording continues; the full audio will be transcribed when you stop."),
                                      mode: String(repeating: "Example", count: 10), elapsed: 285, levels: levels,
                                      isSilent: true, isEnglish: english, hasHeardSpeech: true, livePreviewUnavailable: true)
            heights.append(try measure(warning, "quiet-\(lang)", quiet: true))
            warning.elapsed = 1
            warning.levels = []
            warning.hasHeardSpeech = false
            warning.livePreviewUnavailable = false
            warning.subtitle = tr("再按一次结束 · Esc 取消", "Press again to finish · Esc cancels")
            let collapsed = try measure(warning, "collapsed-\(lang)", collapsed: true)
            precondition(collapsed == heights[0] - 150)
            let smallHeight = try measure(warning, "small-\(lang)", width: 340, height: 64)
            precondition(smallHeight <= heights[0] - 70)
        }
        precondition(Set(heights).count == 1, "Text length, language and processing phase must not move the controls")
        precondition(HUDRecordingClock(elapsed: 269.9).text == "4:29")
        precondition(HUDRecordingClock(elapsed: 270).isWarning && HUDRecordingClock(elapsed: 270).text == "0:30")
        precondition(HUDRecordingClock(elapsed: 299.9).text == "0:01")
        precondition(HUDRecordingClock(elapsed: 301).text == "0:00")
        precondition(HUDScrollMetrics(offset: 400, bottom: 400).isAtBottom)
        precondition(!HUDScrollMetrics(offset: 300, bottom: 400).isAtBottom)
        precondition(HUDScrollMetrics(offset: 0, bottom: -10).isAtBottom)
        let boundary = HUDScrollMetrics(offset: 390, bottom: 400)
        precondition(boundary.shouldFollow(wasFollowing: true) && !boundary.shouldFollow(wasFollowing: false))
        precondition(!HUDScrollMetrics(offset: 379, bottom: 400).shouldFollow(wasFollowing: true))
        precondition(HUDScrollMetrics(offset: 396, bottom: 400).shouldFollow(wasFollowing: false))
        print("HUD layout checks passed: \(layouts) real SwiftUI layouts; Chinese/English, short/200+/1,000+ characters, stable \(heights[0])pt panel height and 432pt width, compact states, countdown and scroll thresholds. Offscreen renders are not live scrolling or human acceptance.")
    }
}
