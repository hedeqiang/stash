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
            // macOS 15 can retain the panel's initial height. Explain the
            // permission before the user turns it on and keep the footer still.
            if session.permission != .accessibility {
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
        .help(available ? feature.label + (enabled ? local(": on", "：开启") : local(": off", "：关闭"))
              : feature.label + " · " + hint)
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
    @Published var confirmDiscard = false
    @Published var showQuality = false

    init(duration: Double) { end = duration }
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

struct RecordingPreview: View {
    @ObservedObject var session: RecordingSession
    let movie: MovieExporter
    let quality: RecordingQuality
    @ObservedObject private var trim: TrimSettings

    init(session: RecordingSession, movie: MovieExporter, quality: RecordingQuality) {
        self.session = session
        self.movie = movie
        self.quality = quality
        trim = TrimSettings(duration: movie.duration)
    }

    private var lossTitle: String {
        let rate = quality.inputLoss?.formatted(.percent.precision(.fractionLength(2))) ?? "—"
        return local("Input loss \(rate)", "输入损耗 \(rate)")
    }

    private var minimum: Double { min(0.05, movie.duration) }

    private func scrub(_ time: Double) {
        session.player?.pause()
        session.player?.seek(to: .init(seconds: time, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(local("Trim recording", "裁剪录屏")).font(.headline)
                Spacer()
                Button {
                    session.player?.pause()
                    trim.showQuality.toggle()
                } label: {
                    Label(trim.showQuality ? local("Back to preview", "返回预览") : lossTitle,
                          systemImage: trim.showQuality ? "play.rectangle" : "chart.bar")
                }.controlSize(.small).help(local("Recording quality", "录制质量"))
                Text("\(Int(movie.size.width)) × \(Int(movie.size.height)) · \(String(format: "%.1f", trim.end - trim.start)) s")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Group {
                if trim.showQuality { RecordingQualityView(quality: quality) }
                else { VideoPlayer(player: session.player) }
            }.frame(height: min(360, (NSScreen.main?.visibleFrame.height ?? 720) * 0.42))
            Grid(alignment: .leading) {
                GridRow {
                    Text(local("Start", "开始"))
                    Slider(value: $trim.start, in: 0...movie.duration).onChange(of: trim.start) {
                        trim.start = min(trim.start, trim.end - minimum)
                        scrub(trim.start)
                    }.accessibilityLabel(local("Start", "开始"))
                    Text(String(format: "%.2f s", trim.start)).monospacedDigit()
                }
                GridRow {
                    Text(local("End", "结束"))
                    Slider(value: $trim.end, in: 0...movie.duration).onChange(of: trim.end) {
                        trim.end = max(trim.end, trim.start + minimum)
                        scrub(max(trim.start, trim.end - 0.03))
                    }.accessibilityLabel(local("End", "结束"))
                    Text(String(format: "%.2f s", trim.end)).monospacedDigit()
                }
            }.disabled(session.busy)
            Text(session.warning ?? " ").foregroundStyle(.orange).font(.callout)
                .lineLimit(2, reservesSpace: true).help(session.warning ?? "")
            if session.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(local("Exporting…", "正在导出…"))
                    Button(local("Cancel", "取消")) { session.cancelExport() }
                }
            } else {
                HStack(spacing: 12) {
                    Button(local("Discard", "丢弃"), role: .destructive) { trim.confirmDiscard = true }
                        .confirmationDialog(local("Discard recording?", "丢弃这段录屏？"), isPresented: $trim.confirmDiscard) {
                            Button(local("Discard", "丢弃"), role: .destructive) { session.completion(nil) }
                        }
                    Spacer()
                    Picker(local("Format", "格式"), selection: $trim.format) {
                        ForEach(MovieExporter.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Text("≈ \(movie.estimate(trim.format, seconds: trim.end - trim.start))").foregroundStyle(.secondary)
                    Button(local("Export…", "导出…")) {
                        session.export(movie: movie, range: trim.start...trim.end, format: trim.format, toShelf: false)
                    }
                    Button(local("MP4 to Shelf", "MP4 放入 Shelf")) {
                        session.export(movie: movie, range: trim.start...trim.end, format: .mp4, toShelf: true)
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }
        }.frame(width: min(720, (NSScreen.main?.visibleFrame.width ?? 900) - 64)).padding(12)
    }
}
