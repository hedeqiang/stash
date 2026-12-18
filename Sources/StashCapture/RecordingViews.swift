import AVKit
import SwiftUI

struct RecordingSetup: View {
    @ObservedObject var session: RecordingSession
    private func setting(_ label: String, _ enabled: Binding<Bool>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label, isOn: enabled).labelsHidden()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(local("Record screen", "录制屏幕"), systemImage: "record.circle")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text(local("Source", "来源"))
                    Picker(local("Source", "来源"), selection: $session.options.mode) {
                        ForEach([CaptureMode.region, .window, .display], id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow {
                    Text(local("Frame rate", "帧率"))
                    Picker(local("Frame rate", "帧率"), selection: $session.options.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                GridRow {
                    setting(local("System sound", "系统声音"), $session.options.systemAudio)
                    setting(local("Microphone", "麦克风"), $session.options.microphone)
                }
                GridRow {
                    setting(local("Pointer", "光标"), $session.options.cursor)
                    setting(local("Highlight clicks", "高亮点击"), $session.options.clicks)
                }
                GridRow {
                    setting(local("Show shortcuts", "显示快捷键"), $session.options.shortcuts)
                    setting(local("Camera overlay", "摄像头画中画"), $session.options.camera)
                }
            }.toggleStyle(.switch).controlSize(.small)
            if session.options.shortcuts {
                Text(local("Shortcut badges require Accessibility. Only modifier combinations are shown.",
                           "显示快捷键需要辅助功能权限。仅显示组合按键。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let warning = session.warning { Text(warning).foregroundStyle(.orange) }
            HStack {
                Text("MP4 · H.264").foregroundStyle(.secondary)
                Spacer()
                Button(local("Cancel", "取消")) { session.completion(nil) }.keyboardShortcut(.cancelAction).tint(.secondary)
                Button(session.options.mode == .display ? local("Record", "录制") : local("Select…", "选择…")) {
                    session.selectSource()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(session.busy)
            }
        }.padding(14).frame(width: 440)
    }
}

struct RecordingControls: View {
    @ObservedObject var session: RecordingSession
    var body: some View {
        HStack(spacing: 14) {
            Button { session.stop() } label: {
                Image(systemName: "stop.fill").frame(width: 30, height: 30)
                    .background(.red, in: RoundedRectangle(cornerRadius: 8))
            }.help(local("Stop recording", "停止录制")).accessibilityLabel(local("Stop recording", "停止录制"))
            Circle().fill(session.paused ? .orange : .red).frame(width: 8, height: 8)
            TimelineView(.periodic(from: Date(), by: 0.5)) { _ in
                Text(session.elapsed).font(.body.monospacedDigit().bold())
            }
            if session.busy {
                ProgressView().controlSize(.small)
            } else {
                Button { session.togglePause() } label: {
                    Image(systemName: session.paused ? "play.fill" : "pause.fill")
                        .frame(width: 24, height: 30)
                }
                .accessibilityLabel(session.paused ? local("Resume", "继续") : local("Pause", "暂停"))
                .help(session.paused ? local("Resume", "继续") : local("Pause", "暂停"))
            }
            Divider().frame(height: 22)
            if session.options.microphone { Image(systemName: "mic.fill").accessibilityLabel(local("Microphone", "麦克风")) }
            if session.options.systemAudio { Image(systemName: "speaker.wave.2.fill").accessibilityLabel(local("Sound", "声音")) }
            if session.options.camera { Image(systemName: "video.fill").accessibilityLabel(local("Camera", "摄像头")) }
            Text("\(session.options.fps) fps").foregroundStyle(.secondary)
        }.buttonStyle(.plain).disabled(session.busy).padding(.trailing, 6)
    }
}

private final class TrimSettings: ObservableObject {
    @Published var start = 0.0
    @Published var end: Double
    @Published var format = MovieExporter.Format.mp4
    @Published var confirmDiscard = false

    init(duration: Double) { end = duration }
}

struct RecordingPreview: View {
    @ObservedObject var session: RecordingSession
    let movie: MovieExporter
    @ObservedObject private var trim: TrimSettings

    init(session: RecordingSession, movie: MovieExporter) {
        self.session = session
        self.movie = movie
        trim = TrimSettings(duration: movie.duration)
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
                Text("\(Int(movie.size.width)) × \(Int(movie.size.height)) · \(String(format: "%.1f", trim.end - trim.start)) s")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            VideoPlayer(player: session.player)
                .frame(height: min(360, (NSScreen.main?.visibleFrame.height ?? 720) * 0.42))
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
            if let warning = session.warning { Text(warning).foregroundStyle(.orange) }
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
