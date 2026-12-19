import AVKit
import SwiftUI

/// In an inactive NSPanel native switch tracks are gray in both states. Keep the
/// indicator and the full label tappable even when the target application stays active.
private struct RecordingSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label.font(.system(size: 12.5))
                Spacer(minLength: 0)
                Capsule().fill(configuration.isOn ? Color.captureAccent : .white.opacity(0.18))
                    .frame(width: 35, height: 21)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 17, height: 17).padding(2)
                    }
            }.frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? local("On", "开启") : local("Off", "关闭"))
    }
}

struct RecordingSetup: View {
    @ObservedObject var session: RecordingSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(local("Record screen", "录制屏幕"), systemImage: "record.circle")
                .font(.system(size: 15, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text(local("Source", "来源"))
                    if let selected = session.preselectionLabel {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Text(selected).lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
                            Button(local("Change…", "重新选择…")) { session.clearPreselection() }
                                .buttonStyle(CaptureActionButton()).disabled(session.busy)
                        }.frame(maxWidth: .infinity, minHeight: 28)
                    } else {
                        Picker(local("Source", "来源"), selection: $session.options.mode) {
                            ForEach([CaptureMode.region, .window, .display], id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                GridRow {
                    Text(local("Frame rate", "帧率"))
                    Picker(local("Frame rate", "帧率"), selection: $session.options.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                GridRow {
                    Toggle(local("System sound", "系统声音"), isOn: $session.options.systemAudio)
                    Toggle(local("Microphone", "麦克风"), isOn: $session.options.microphone)
                }
                GridRow {
                    Toggle(local("Pointer", "光标"), isOn: $session.options.cursor)
                    Toggle(local("Highlight clicks", "高亮点击"), isOn: $session.options.clicks)
                }
                GridRow {
                    Toggle(local("Show shortcuts", "显示快捷键"), isOn: $session.options.shortcuts)
                    Toggle(local("Camera overlay", "摄像头画中画"), isOn: $session.options.camera)
                }
            }.toggleStyle(RecordingSwitch())
            // Explain the permission only when it matters. The session refits the panel on toggle.
            if session.options.shortcuts && session.permission != .accessibility
                && CaptureAuthorization.system.status(.accessibility) != .authorized {
                Text(local("Shortcut overlays require Accessibility. Only key combinations appear.",
                           "「显示快捷键」需要辅助功能权限，录制时仅显示组合按键。"))
                    .font(.callout).foregroundStyle(Color.captureSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let warning = session.warning {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.captureAccentLight)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 9) {
                        Text(warning).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if let permission = session.permission {
                            Button(permission.settingsLabel) { session.openPermissionSettings() }
                                .buttonStyle(CaptureActionButton())
                        }
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.captureAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Text("MP4 · H.264").foregroundStyle(Color.captureSecondary)
                Spacer()
                Button(local("Cancel", "取消")) { session.completion(nil) }
                    .buttonStyle(CaptureActionButton()).keyboardShortcut(.cancelAction)
                Button(session.preselected != nil || session.options.mode == .display
                       ? local("Record", "录制") : local("Select…", "选择…")) {
                    session.selectSource()
                }.buttonStyle(CaptureActionButton(primary: true)).keyboardShortcut(.defaultAction).disabled(session.busy)
            }
        }.padding(14).frame(width: 440)
    }
}

private extension RecordingControl {
    var label: String {
        switch self {
        case .microphone: local("Microphone", "麦克风")
        case .sound: local("System sound", "系统声音")
        case .camera: local("Camera overlay", "摄像头画中画")
        case .shortcuts: local("Show shortcuts", "显示快捷键")
        case .clicks: local("Highlight clicks", "高亮点击")
        }
    }

    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .sound: "speaker.wave.2"
        case .camera: "video"
        case .shortcuts: "keyboard"
        case .clicks: "cursorarrow.click"
        }
    }
}

struct RecordingControls: View {
    @ObservedObject var session: RecordingSession

    private static let on = Color(red: 243 / 255, green: 243 / 255, blue: 244 / 255)
    private static let off = Color(red: 110 / 255, green: 113 / 255, blue: 122 / 255)
    private static let strike = Color(red: 142 / 255, green: 145 / 255, blue: 153 / 255)

    private func control(_ feature: RecordingControl) -> some View {
        let enabled = session.options[keyPath: feature.option]
        let available = session.supports(feature)
        let hint = local("Enable before recording", "请在录制前开启")
        return Button { session.toggle(feature) } label: {
            Group {
                if session.changing == feature { ProgressView().controlSize(.mini) }
                else { Image(systemName: feature.symbol) }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(enabled ? Self.on : Self.off)
            .frame(width: 36, height: 36)
            // Every control reads the same way when off: a struck-through icon.
            .overlay {
                if !enabled && session.changing != feature {
                    Capsule().fill(Self.strike).frame(width: 20, height: 2).rotationEffect(.degrees(-45))
                }
            }
            .contentShape(Rectangle())
            .background(.white.opacity(enabled ? 0.095 : 0), in: RoundedRectangle(cornerRadius: 9))
        }
        .disabled(!available || session.paused || session.changing != nil)
        .help(!available ? feature.label + " · " + hint
              : session.paused ? feature.label + " · " + local("Resume to change", "继续录制后可切换")
              : feature.label + (enabled ? local(": on", "：开启") : local(": off", "：关闭")))
        .accessibilityLabel(feature.label)
        .accessibilityValue(enabled ? local("On", "开启") : local("Off", "关闭"))
    }

    private func titled(_ title: String, _ shortcut: String?) -> String {
        shortcut.map { "\(title) (\($0))" } ?? title
    }

    var body: some View {
        let tint = session.paused ? Color.capturePaused : Color.captureRecording
        HStack(spacing: 2) {
            Button { session.stop() } label: {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 11, height: 11)
                    .frame(width: 36, height: 36)
                    .background(Color.captureRed, in: RoundedRectangle(cornerRadius: 9))
            }.help(titled(local("Stop recording", "停止录制"), session.stopShortcut))
                .accessibilityLabel(local("Stop recording", "停止录制"))
            Circle().fill(tint)
                .frame(width: 8, height: 8).padding(.leading, 8).padding(.trailing, 5)
                .accessibilityHidden(true)
            TimelineView(.periodic(from: Date(), by: 0.5)) { _ in
                Text(session.elapsed).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(session.paused ? Color.capturePaused : Self.on)
                    .frame(minWidth: 52, alignment: .leading)
            }
            .accessibilityLabel(session.paused ? local("Paused", "已暂停") : local("Recording", "正在录制"))
            if session.busy {
                ProgressView().controlSize(.small).frame(width: 36)
            } else {
                Button { session.togglePause() } label: {
                    Image(systemName: session.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11)).frame(width: 36, height: 36).contentShape(Rectangle())
                }.disabled(session.changing != nil)
                .accessibilityLabel(session.paused ? local("Resume", "继续") : local("Pause", "暂停"))
                .help(session.paused ? local("Resume recording", "继续录制") : local("Pause recording", "暂停录制"))
            }
            Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 22).padding(.horizontal, 5)
            ForEach(RecordingControl.allCases, id: \.self) { feature in
                if feature != .sound || session.supports(.sound) { control(feature) }
            }
        }.captureBar().disabled(session.busy)
    }
}

private final class TrimSettings: ObservableObject {
    @Published var start = 0.0
    @Published var end: Double
    @Published var format = MovieExporter.Format.mp4
    @Published var options = ExportOptions()
    @Published var confirmDiscard = false
    @Published var confirmAgain = false
    @Published var showQuality = false
    @Published var frames: [CGImage] = []
    let recorded = Date()

    init(duration: Double) { end = duration }

    init(movie: MovieExporter) {
        end = movie.duration
        options.fps = movie.recordedRate
    }

    @MainActor
    func loadFrames(_ movie: MovieExporter, count: Int = 12) async {
        guard frames.isEmpty else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie.file))
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: movie.duration / Double(count * 4), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var images = [CGImage]()
        for index in 0..<count {
            let time = CMTime(seconds: movie.duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            guard !Task.isCancelled, let (image, _) = try? await generator.image(at: time) else { return }
            images.append(image)
        }
        frames = images
    }
}

/// Publishes the player position for the playhead and keeps playback inside the trim range.
private final class PlaybackClock: ObservableObject {
    @Published var time = 0.0
    var bounds: ClosedRange<Double> = 0...0
    private weak var player: AVPlayer?
    private var token: Any?

    init(player: AVPlayer?) {
        self.player = player
        token = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
            [weak self] time in
            guard let self, let player = self.player else { return }
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            self.time = seconds
            if player.rate > 0, seconds >= self.bounds.upperBound || seconds < self.bounds.lowerBound - 0.1 {
                player.seek(to: CMTime(seconds: self.bounds.lowerBound, preferredTimescale: 60_000),
                            toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    deinit {
        if let token { player?.removeTimeObserver(token) }
    }
}

struct RecordingRecovery: View {
    @ObservedObject var session: RecordingSession
    @StateObject private var settings = TrimSettings(duration: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(local("Unable to preview recording", "无法预览录屏")).font(.headline)
            Text(local("Save the original MP4 to try opening it in another player.",
                       "可保存原始 MP4，尝试使用其他播放器打开。"))
            Text(session.warning ?? " ").lineLimit(2, reservesSpace: true).foregroundStyle(Color.captureAccentLight)
                .help(session.warning ?? "")
            HStack {
                Button(local("Discard", "丢弃"), role: .destructive) { settings.confirmDiscard = true }
                    .confirmationDialog(local("Discard recording?", "丢弃这段录屏？"), isPresented: $settings.confirmDiscard) {
                        Button(local("Discard", "丢弃"), role: .destructive) { session.completion(nil) }
                    }
                Spacer()
                if session.busy { ProgressView().controlSize(.small) }
                Button(local("Save original…", "保存原片…")) { session.saveOriginal() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.disabled(session.busy)
        }.frame(width: 388).padding(12)
    }
}

private struct RecordingQualityView: View {
    let quality: RecordingQuality

    private func milliseconds(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f ms", value * 1000)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(local("Original recording · \(quality.screen.rejected) of \(quality.screen.received) input frames not written",
                           "原始录制 · \(quality.screen.received) 帧输入中有 \(quality.screen.rejected) 帧未写入")).font(.headline)
                HStack(alignment: .top, spacing: 22) {
                    VStack(spacing: 7) {
                        LabeledContent(local("Complete screen frames", "完整屏幕输入"), value: quality.screen.received.formatted())
                        LabeledContent(local("Screen frames written", "屏幕帧写入"), value: quality.screen.written.formatted())
                        LabeledContent(local("Writer busy", "编码器忙"), value: quality.screen.writerBusy.formatted())
                        LabeledContent(local("Invalid or late timestamp", "时间戳无效或乱序"), value: quality.screen.invalidTime.formatted())
                        LabeledContent(local("Render or write failure", "渲染或写入失败"), value: quality.screen.failed.formatted())
                    }
                    Divider()
                    VStack(spacing: 7) {
                        LabeledContent(local("Encoder setup", "编码器准备"), value: milliseconds(quality.preparation))
                        LabeledContent(local("Wait for first frame", "等待首帧"), value: milliseconds(quality.firstFrameWait))
                        LabeledContent(local("Longest input gap", "最长输入间隔"), value: milliseconds(quality.longestInputGap))
                        LabeledContent(local("Max delivery delay", "最大交付延迟"), value: milliseconds(quality.longestDelivery))
                        LabeledContent(local("Max render and append", "最长渲染及提交耗时"), value: milliseconds(quality.longestProcessing))
                    }
                }.monospacedDigit()
                Divider()
                Text(local("\(quality.outputFrames) frames written, including \(quality.refresh.written) extra overlay updates. \(quality.compositedFrames) frames contain overlays.",
                           "共写入 \(quality.outputFrames) 帧，其中额外刷新叠层 \(quality.refresh.written) 帧。含叠层画面共 \(quality.compositedFrames) 帧。"))
                Text(local("Input loss counts complete screen frames that could not be written. A gap can mean an unchanged screen or a missed capture. These local statistics cannot distinguish the two.",
                           "输入损耗仅统计收到却未写入的完整屏幕帧。输入间隔可能来自画面静止或采集遗漏，本机统计无法区分两者。"))
                    .foregroundStyle(.secondary)
            }.font(.callout).padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }
}

private enum PreviewStyle {
    static let background = Color(red: 15 / 255, green: 16 / 255, blue: 19 / 255)
    static let sidebar = Color(red: 19 / 255, green: 20 / 255, blue: 23 / 255)
    static let line = Color(red: 35 / 255, green: 37 / 255, blue: 42 / 255)
    static let border = Color(red: 42 / 255, green: 44 / 255, blue: 49 / 255)
    static let well = Color(red: 28 / 255, green: 29 / 255, blue: 33 / 255)
    static let wellBorder = Color(red: 44 / 255, green: 46 / 255, blue: 52 / 255)
    static let pill = Color(red: 52 / 255, green: 54 / 255, blue: 61 / 255)
    static let strip = Color(red: 38 / 255, green: 40 / 255, blue: 45 / 255)
    static let empty = Color(red: 58 / 255, green: 60 / 255, blue: 67 / 255)
    static let text = Color(red: 243 / 255, green: 243 / 255, blue: 244 / 255)
    static let secondary = Color(red: 161 / 255, green: 163 / 255, blue: 170 / 255)
    static let icon = Color(red: 201 / 255, green: 203 / 255, blue: 209 / 255)

    static func clock(_ seconds: Double, fraction: Bool = false) -> String {
        let value = max(0, seconds)
        let whole = Int(value)
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        guard fraction else { return base }
        return base + String(format: ".%d", min(9, Int((value - Double(whole)) * 10)))
    }
}

/// A compact segmented control that matches the dark preview instead of the system style.
private struct PillPicker<Value: Hashable>: View {
    let title: String
    let options: [(Value, String)]
    @Binding var selection: Value
    var disabled: Set<Value> = []
    var disabledHelp = ""

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = selection == value
                Button { selection = value } label: {
                    Text(label).font(.system(size: 12)).lineLimit(1)
                        .foregroundStyle(on ? .white : PreviewStyle.secondary)
                        .frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
                        .background(on ? PreviewStyle.pill : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(disabled.contains(value))
                .opacity(disabled.contains(value) ? 0.4 : 1)
                .help(disabled.contains(value) ? disabledHelp : "")
                .accessibilityLabel(label)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(PreviewStyle.well, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(PreviewStyle.wellBorder))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct PreviewCheckbox: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(configuration.isOn ? Color.captureAccent : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(configuration.isOn ? Color.captureAccent : PreviewStyle.secondary, lineWidth: 1))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 16, height: 16)
                configuration.label.font(.system(size: 13)).foregroundStyle(PreviewStyle.text)
                Spacer(minLength: 0)
            }.contentShape(Rectangle()).opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? local("On", "开启") : local("Off", "关闭"))
    }
}

private struct HeaderIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(PreviewStyle.icon)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// AVPlayerView with floating controls. Referencing the class links AVKit explicitly.
private struct MoviePlayer: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Twelve thumbnails with two trim handles and the playhead.
private struct TrimStrip: View {
    let duration: Double
    let frames: [CGImage]
    @Binding var start: Double
    @Binding var end: Double
    let time: Double
    let minimum: Double
    let scrub: (Double) -> Void

    private static let count = 12
    private static let inset: CGFloat = 4
    private static let handle: CGFloat = 12
    private enum Grip: Hashable { case start, end }
    @FocusState private var focus: Grip?

    private func position(_ seconds: Double, width: CGFloat) -> CGFloat {
        Self.inset + CGFloat(seconds / max(duration, 0.001)) * (width - 2 * Self.inset)
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        let fraction = (x - Self.inset) / max(1, width - 2 * Self.inset)
        return min(duration, max(0, Double(fraction) * duration))
    }

    private func setStart(_ value: Double) {
        start = min(max(0, value), end - minimum)
        scrub(start)
    }

    private func setEnd(_ value: Double) {
        end = max(min(duration, value), start + minimum)
        scrub(max(start, end - 0.03))
    }

    private func grip(leading: Bool, width: CGFloat) -> some View {
        let label = leading ? local("Trim start", "裁剪起点") : local("Trim end", "裁剪终点")
        let value = leading ? start : end
        return UnevenRoundedRectangle(topLeadingRadius: leading ? 6 : 0, bottomLeadingRadius: leading ? 6 : 0,
                                      bottomTrailingRadius: leading ? 0 : 6, topTrailingRadius: leading ? 0 : 6)
            .fill(Color.capturePaused)
            .overlay(Capsule().fill(Color.black.opacity(0.55)).frame(width: 2, height: 18))
            .frame(width: Self.handle, height: 62)
            .contentShape(Rectangle().inset(by: -6))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { drag in
                let time = seconds(at: drag.location.x, width: width)
                if leading { setStart(time) } else { setEnd(time) }
            })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(String(format: "%.1f s", value))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.1 : -0.1
                if leading { setStart(start + step) } else { setEnd(end + step) }
            }
            // Tab reaches each handle. Arrows move it 0.1 s, or 1 s with Shift.
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: leading ? .start : .end)
            .overlay {
                if focus == (leading ? .start : .end) {
                    UnevenRoundedRectangle(topLeadingRadius: leading ? 7 : 1, bottomLeadingRadius: leading ? 7 : 1,
                                           bottomTrailingRadius: leading ? 1 : 7, topTrailingRadius: leading ? 1 : 7)
                        .strokeBorder(Color.white, lineWidth: 2).padding(-2).allowsHitTesting(false)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                let step = (press.modifiers.contains(.shift) ? 1 : 0.1) * (press.key == .leftArrow ? -1 : 1)
                if leading { setStart(start + step) } else { setEnd(end + step) }
                return .handled
            }
            .help(label + local(" · ← → to adjust", " · 按 ← → 调整"))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let left = position(start, width: width)
            let right = position(end, width: width)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(PreviewStyle.strip).frame(width: width, height: 56)
                let cell = max(1, (width - 2 * Self.inset - CGFloat(Self.count - 1) * 2) / CGFloat(Self.count))
                HStack(spacing: 2) {
                    ForEach(0..<Self.count, id: \.self) { index in
                        // The color sets the cell size, so a wide thumbnail cannot widen the strip.
                        PreviewStyle.empty
                            .overlay {
                                if index < frames.count {
                                    Image(decorative: frames[index], scale: 1).resizable().scaledToFill()
                                }
                            }
                            .frame(width: cell, height: 48).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }.padding(Self.inset)
                // Dim what the export leaves out.
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, left - Self.inset), height: 48)
                    .offset(x: Self.inset, y: Self.inset)
                Rectangle().fill(.black.opacity(0.6))
                    .frame(width: max(0, width - Self.inset - right), height: 48)
                    .offset(x: right, y: Self.inset)
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.capturePaused, lineWidth: 3)
                    .frame(width: max(2 * Self.handle, right - left + 2 * Self.handle), height: 62)
                    .offset(x: left - Self.handle, y: -3)
                    .allowsHitTesting(false)
                Rectangle().fill(PreviewStyle.text).frame(width: 2, height: 72)
                    .offset(x: position(min(max(time, 0), duration), width: width) - 1, y: -8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                grip(leading: true, width: width).offset(x: left - Self.handle, y: -3)
                grip(leading: false, width: width).offset(x: right, y: -3)
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named("strip")) { point in
                scrub(min(end, max(start, seconds(at: point.x, width: width))))
            }
        }
        .coordinateSpace(name: "strip")
        .frame(height: 56)
        .padding(.horizontal, Self.handle)
    }
}

struct RecordingPreview: View {
    @ObservedObject var session: RecordingSession
    let movie: MovieExporter
    let quality: RecordingQuality
    let size: CGSize
    @StateObject private var trim: TrimSettings
    @StateObject private var clock: PlaybackClock

    init(session: RecordingSession, movie: MovieExporter, quality: RecordingQuality, size: CGSize) {
        self.session = session
        self.movie = movie
        self.quality = quality
        self.size = size
        _trim = StateObject(wrappedValue: TrimSettings(movie: movie))
        _clock = StateObject(wrappedValue: PlaybackClock(player: session.player))
    }

    /// Sized like the design on a 1440 × 900 display, smaller on a smaller screen.
    static func size(in visible: CGRect) -> CGSize {
        CGSize(width: max(720, min(1240, visible.width - 64)), height: max(520, min(780, visible.height - 48)))
    }

    private var lossTitle: String {
        let rate = quality.inputLoss?.formatted(.percent.precision(.fractionLength(2))) ?? "—"
        return local("Input loss \(rate)", "输入损耗 \(rate)")
    }

    private var minimum: Double { min(0.05, movie.duration) }
    private var range: ClosedRange<Double> { trim.start...trim.end }
    private var trimmed: Bool { trim.start > 0 || trim.end < movie.duration }

    private var title: String {
        let formatter = DateFormatter()
        formatter.dateFormat = local("'Recording' yyyy-MM-dd 'at' HH.mm", "'录屏' yyyy-MM-dd HH.mm")
        return formatter.string(from: trim.recorded)
    }

    private var outputLabel: String {
        let format = trim.format
        let size = movie.outputSize(format, options: trim.options)
        // Non-breaking spaces keep a value on one line when the label wraps.
        var parts = [format.rawValue, "\(movie.outputRate(format, options: trim.options))\u{00A0}fps",
                     "\(Int(size.width))\u{00A0}×\u{00A0}\(Int(size.height))"]
        if !movie.hasAudio(format, options: trim.options) { parts.append(local("no\u{00A0}audio", "无音频")) }
        return parts.joined(separator: " · ")
    }

    private func scrub(_ time: Double) {
        session.player?.pause()
        session.player?.seek(to: .init(seconds: time, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func saveAs() {
        session.export(movie: movie, range: range, format: trim.format, options: trim.options, toShelf: false)
    }

    private func toShelf() {
        session.export(movie: movie, range: range, format: .mp4, options: trim.options, toShelf: true)
    }

    private func close() {
        if session.exported { session.finishPreview() } else { trim.confirmDiscard = true }
    }

    private func again() {
        if session.exported { session.recordAgain() } else { trim.confirmAgain = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(session.exported ? local("Done", "完成") : local("Discard", "丢弃"), action: close)
                .buttonStyle(CaptureActionButton())
                .keyboardShortcut(.cancelAction)
                .help(session.exported ? local("Close the preview (Esc)", "关闭预览 (Esc)")
                      : local("Discard this recording (Esc)", "丢弃这段录屏 (Esc)"))
                .confirmationDialog(local("Discard recording?", "丢弃这段录屏？"), isPresented: $trim.confirmDiscard) {
                    Button(local("Discard", "丢弃"), role: .destructive) { session.finishPreview() }
                } message: {
                    Text(local("The recording has not been saved.", "这段录屏尚未保存。"))
                }
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(PreviewStyle.text)
                .lineLimit(1).padding(.leading, 6)
            Text("· \(PreviewStyle.clock(movie.duration)) · \(Int(movie.size.width)) × \(Int(movie.size.height))")
                .font(.system(size: 13).monospacedDigit()).foregroundStyle(PreviewStyle.secondary).lineLimit(1)
            Spacer(minLength: 12)
            HeaderIcon(symbol: trim.showQuality ? "play.rectangle" : "chart.bar",
                       label: trim.showQuality ? local("Back to preview", "返回预览") : lossTitle) {
                session.player?.pause()
                trim.showQuality.toggle()
            }
            HeaderIcon(symbol: "arrow.counterclockwise", label: local("Record again", "重新录制"), action: again)
                .confirmationDialog(local("Discard this recording and record again?", "丢弃这段录屏并重新录制？"),
                                    isPresented: $trim.confirmAgain) {
                    Button(local("Record Again", "重新录制"), role: .destructive) { session.recordAgain() }
                }
            HeaderIcon(symbol: "square.and.arrow.down",
                       label: local("Save as \(trim.format.rawValue)… (⌘S)", "另存为 \(trim.format.rawValue)… (⌘S)"),
                       action: saveAs)
                .keyboardShortcut("s", modifiers: .command)
            Button(action: toShelf) {
                HStack(spacing: 8) {
                    Text(local("Save to Shelf", "存入 Shelf")).fontWeight(.semibold)
                    Text("⌘C").fontWeight(.medium).opacity(0.85)
                }
                .font(.system(size: 12.5)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 30)
                .background(Color.captureAccent, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("c", modifiers: .command)
            .help(local("Save the trimmed MP4 to the Shelf (⌘C)", "将裁剪后的 MP4 存入 Shelf (⌘C)"))
            .padding(.leading, 6)
        }
        .disabled(session.busy)
        .padding(.horizontal, 16).frame(height: 54)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private var stage: some View {
        VStack(spacing: 18) {
            Group {
                if trim.showQuality { RecordingQualityView(quality: quality) }
                else {
                    MoviePlayer(player: session.player)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .bottomLeading) {
                            Text("\(PreviewStyle.clock(clock.time)) / \(PreviewStyle.clock(movie.duration))")
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(PreviewStyle.text)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(PreviewStyle.background.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                                .padding(14).allowsHitTesting(false)
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
            VStack(spacing: 10) {
                TrimStrip(duration: movie.duration, frames: trim.frames, start: $trim.start, end: $trim.end,
                          time: clock.time, minimum: minimum, scrub: scrub)
                HStack(spacing: 10) {
                    Text("\(PreviewStyle.clock(trim.start, fraction: true)) – \(PreviewStyle.clock(trim.end, fraction: true))")
                        .font(.system(size: 13, design: .monospaced)).foregroundStyle(PreviewStyle.text)
                    Text(local("selected of \(PreviewStyle.clock(movie.duration))",
                               "已选 · 共 \(PreviewStyle.clock(movie.duration))"))
                        .foregroundStyle(PreviewStyle.secondary)
                    Spacer()
                    Button(local("Whole clip", "完整片段")) {
                        trim.start = 0
                        trim.end = movie.duration
                    }
                    .buttonStyle(CaptureActionButton()).controlSize(.small).disabled(!trimmed)
                }.font(.system(size: 13))
            }.disabled(session.busy)
        }.padding(24)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(local("Export", "导出")).font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(local("Format", "格式"))
                PillPicker(title: local("Format", "格式"),
                           options: MovieExporter.Format.allCases.map { ($0, $0.rawValue) }, selection: $trim.format)
                Text(local("Used by Save as… The Shelf always keeps MP4.", "用于「另存为」。Shelf 始终保存 MP4。"))
                    .font(.system(size: 11.5)).foregroundStyle(PreviewStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(local("Frame rate", "帧率"))
                // A rate above the recording would only repeat frames.
                PillPicker(title: local("Frame rate", "帧率"),
                           options: ExportOptions.rates.map { ($0, "\($0) fps") }, selection: $trim.options.fps,
                           disabled: Set(ExportOptions.rates.filter { $0 > movie.recordedRate }),
                           disabledHelp: local("Above the recorded frame rate", "高于录制帧率"))
            }
            Toggle(local("Remove audio", "移除音频"), isOn: $trim.options.removeAudio)
                .disabled(movie.audioCount == 0 || trim.format == .gif)
                .help(movie.audioCount == 0 ? local("This recording has no audio.", "这段录屏没有音频。")
                      : trim.format == .gif ? local("GIF has no audio.", "GIF 不含音频。") : "")
            Toggle(local("Keep Retina size (2×)", "保留 Retina 尺寸 (2×)"), isOn: $trim.options.fullSize)
                .help(local("Off exports at half the width and height.", "关闭后以一半宽高导出。"))
            }.disabled(session.busy)
            Spacer(minLength: 0)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text(local("Output", "输出")).foregroundStyle(PreviewStyle.secondary)
                    Text(outputLabel).foregroundStyle(PreviewStyle.text).multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                }
                GridRow {
                    Text(local("Estimated size", "预计大小")).foregroundStyle(PreviewStyle.secondary)
                    Text("≈ " + movie.estimate(trim.format, seconds: trim.end - trim.start, options: trim.options))
                        .foregroundStyle(PreviewStyle.text).monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(14).frame(maxWidth: .infinity)
            .background(PreviewStyle.well, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PreviewStyle.wellBorder))
            if session.busy {
                HStack(spacing: 8) {
                    if let progress = session.progress {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(local("Exporting…", "正在导出…"))
                                Spacer()
                                Text(progress.formatted(.percent.precision(.fractionLength(0))))
                                    .monospacedDigit().foregroundStyle(PreviewStyle.secondary)
                            }
                            ProgressView(value: progress).progressViewStyle(.linear).tint(Color.captureAccent)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                        Text(local("Exporting…", "正在导出…"))
                        Spacer()
                    }
                    Button(local("Cancel", "取消")) { session.cancelExport() }.buttonStyle(CaptureActionButton())
                }
            } else {
                Button(action: saveAs) {
                    Text(local("Save as \(trim.format.rawValue)…", "另存为 \(trim.format.rawValue)…"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CaptureActionButton())
            }
            if let warning = session.warning {
                Text(warning).font(.callout).foregroundStyle(Color.captureAccentLight)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true).help(warning)
            } else if session.exported {
                VStack(alignment: .leading, spacing: 8) {
                    Label(local("Saved. Press Esc to close.", "已保存，按 Esc 关闭。"), systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(PreviewStyle.secondary)
                    if session.savedFile != nil {
                        Button(local("Show in Finder", "在访达中显示")) { session.showSavedFile() }
                            .buttonStyle(CaptureActionButton())
                    }
                }
            }
        }
        .toggleStyle(PreviewCheckbox())
        .font(.system(size: 13)).foregroundStyle(PreviewStyle.text)
        .padding(.horizontal, 20).padding(.vertical, 22)
        .frame(width: 300).frame(maxHeight: .infinity, alignment: .top)
        .background(PreviewStyle.sidebar)
        .overlay(alignment: .leading) { PreviewStyle.line.frame(width: 1) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            PreviewStyle.line.frame(height: 1)
            HStack(spacing: 0) {
                stage
                sidebar
            }
        }
        .frame(width: size.width, height: size.height)
        .background(PreviewStyle.background)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(PreviewStyle.border))
        .foregroundStyle(PreviewStyle.text)
        .task { await trim.loadFrames(movie) }
        .onAppear { clock.bounds = range }
        .onChange(of: range) { clock.bounds = range }
    }
}
