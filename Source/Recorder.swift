import AppKit
import AVFoundation
import CoreImage
import ScreenCaptureKit
import SwiftUI

enum Phase {
    case idle, connecting, ready, starting, recording, saving
    var busy: Bool { self == .starting || self == .recording || self == .saving }
}

private final class Frames: NSObject, SCStreamOutput {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let queue: DispatchQueue
    private var pending: CVPixelBuffer?
    private var scheduled = false
    init(queue: DispatchQueue) { self.queue = queue }
    var receive: ((SCStream, CGImage) -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid, let pixel = buffer.imageBuffer,
              let attachment = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              attachment[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        pending = pixel
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            guard let self, let pixel = self.pending else { return }
            self.pending = nil
            self.scheduled = false
            let ci = CIImage(cvPixelBuffer: pixel)
            if let image = self.context.createCGImage(ci, from: ci.extent) { self.receive?(stream, image) }
        }
    }
}

final class Recorder: NSObject, ObservableObject, SCStreamDelegate, SCRecordingOutputDelegate, SCContentSharingPickerObserver {
    @Published var platform = "抖音"
    @Published var selectedRoom: LiveRoom?
    @Published var phase: Phase = .idle
    @Published var preview: CGImage?
    @Published var regions: [Field: CGRect] = [:]
    @Published var counts: [Field: String] = [:]
    @Published var messages: [(String, String)] = []
    @Published var messageTotal = 0
    @Published var duration = 0.0
    @Published var notice: String?
    @Published var lastFolder: URL?
    @Published var outputRoot = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("直播录制", isDirectory: true)
    @Published var history: [URL] = []
    private var stream: SCStream?
    private var frames: Frames?
    private var output: SCRecordingOutput?
    private var files: SessionFiles?
    private let queue = DispatchQueue(label: "room.capture.frames", qos: .userInitiated)
    private let analysis = DispatchQueue(label: "room.capture.ocr", qos: .userInitiated)
    private var inFlight = false
    private var pendingFinish: (Double, String)?
    private var recordingOrigin: TimeInterval?
    private var activity: NSObjectProtocol?
    private var ticker: Timer?
    private var lastScan = -Double.infinity
    private var terminalError: String?
    private var generation = UUID()
    private var pickerActive = false
    private var startDeadline: DispatchWorkItem?
    var didSave: (() -> Void)?

    override init() {
        super.init()
        if let path = UserDefaults.standard.string(forKey: "RoomCapture.Output") { outputRoot = URL(fileURLWithPath: path, isDirectory: true) }
        SCContentSharingPicker.shared.add(self)
    }

    func refreshHistory() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: outputRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        history = urls.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("场次.json").path) }
            .sorted { a, b in
                let key = URLResourceKey.creationDateKey
                return ((try? a.resourceValues(forKeys: [key]).creationDate) ?? .distantPast) > ((try? b.resourceValues(forKeys: [key]).creationDate) ?? .distantPast)
            }
    }

    func showFolder(_ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(url) { notice = "访达未能打开该目录。\n" + url.path }
        } catch { notice = error.localizedDescription }
    }

    func changeDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "保存到这里"
        if panel.runModal() == .OK, let url = panel.url {
            outputRoot = url
            UserDefaults.standard.set(url.path, forKey: "RoomCapture.Output")
            refreshHistory()
        }
    }

    func pick() {
        guard !phase.busy, !pickerActive else { return }
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow]
        config.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? "local.roomcapture.studio"]
        config.allowsChangingSelectedContent = false
        let picker = SCContentSharingPicker.shared
        picker.defaultConfiguration = config
        picker.isActive = true
        pickerActive = true
        picker.present(using: .window)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { self.pickerActive = false }
    }
    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { self.pickerActive = false; self.notice = "无法打开窗口选择器。\n" + error.localizedDescription }
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            self.pickerActive = false
            guard !self.phase.busy else { return }
            await self.connect(filter)
        }
    }

    @MainActor func connect(_ filter: SCContentFilter) async {
        disconnect()
        let token = generation
        phase = .connecting
        duration = 0; counts = [:]; messages = []; messageTotal = 0
        let config = SCStreamConfiguration()
        let size = filter.contentRect.size
        let scale = min(CGFloat(filter.pointPixelScale), 2560 / max(size.width, size.height, 1))
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        let selected = SCStream(filter: filter, configuration: config, delegate: self)
        let sink = Frames(queue: queue)
        sink.receive = { [weak self] stream, image in
            DispatchQueue.main.async {
                guard let self, self.stream === stream else { return }
                self.preview = image
            }
        }
        do {
            try selected.addStreamOutput(sink, type: .screen, sampleHandlerQueue: queue)
            // ScreenCaptureKit also provides application audio to the movie output.
            try selected.addStreamOutput(sink, type: .audio, sampleHandlerQueue: queue)
            stream = selected
            frames = sink
            try await selected.startCapture()
            guard token == generation else { return }
            phase = .ready
        } catch {
            guard token == generation else { return }
            disconnect()
            notice = "窗口连接失败。请重新选择正在播放的直播窗口。\n" + error.localizedDescription
        }
    }

    func disconnect() {
        generation = UUID()
        let old = stream
        stream = nil
        frames = nil
        preview = nil
        regions = [:]
        phase = .idle
        if let old { Task { try? await old.stopCapture() } }
    }

    func start() {
        guard phase == .ready, preview != nil, let stream else { return }
        do {
            let session = try SessionFiles(root: outputRoot, platform: platform, regions: regions, roomName: selectedRoom?.name)
            files = session
            let config = SCRecordingOutputConfiguration()
            config.outputURL = session.movie
            config.outputFileType = .mp4
            config.videoCodecType = .h264
            let recorder = SCRecordingOutput(configuration: config, delegate: self)
            phase = .starting
            output = recorder
            terminalError = nil
            pendingFinish = nil
            counts = [:]; messages = []; messageTotal = 0; duration = 0; lastScan = -.infinity
            try stream.addRecordingOutput(recorder)
            let deadline = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .starting, self.output === recorder else { return }
                self.terminalError = "等待录像开始超时，请确认直播窗口仍在播放。"
                self.stop()
            }
            startDeadline = deadline
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: deadline)
        } catch {
            output = nil
            try? files?.finish(duration: 0, status: "启动失败")
            files = nil
            phase = .ready
            notice = "未能开始录制。\n" + error.localizedDescription
        }
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async {
            guard self.output === recordingOutput, self.phase == .starting else { return }
            self.startDeadline?.cancel()
            self.recordingOrigin = ProcessInfo.processInfo.systemUptime - self.elapsed()
            self.phase = .recording
            self.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "正在录制直播窗口")
            do { try self.files?.started(Date().addingTimeInterval(-self.elapsed())) }
            catch { self.terminalError = error.localizedDescription; self.stop(); return }
            self.ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
            if let timer = self.ticker { RunLoop.main.add(timer, forMode: .common) }
        }
    }

    private func elapsed() -> Double {
        let t = output?.recordedDuration.seconds ?? duration
        return t.isFinite ? max(t, 0) : duration
    }

    private func poll() {
        // The system recorder reports a coarse duration between muxer updates.
        // Interpolate from its start callback using a monotonic clock.
        duration = max(elapsed(), recordingOrigin.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
        guard duration >= 0.4, !inFlight, duration - lastScan >= 0.75, let source = preview, let files else { return }
        let seconds = duration
        let areas = regions
        lastScan = seconds
        inFlight = true
        analysis.async {
            let result = Result { try autoreleasepool { try RegionScanner.scan(source, regions: areas) } }
            DispatchQueue.main.async {
                defer {
                    self.inFlight = false
                    if let (duration, status) = self.pendingFinish { self.finish(duration, status) }
                }
                guard self.files === files else { return }
                do {
                    let scanned = try result.get()
                    let new = try files.append(scanned, at: seconds)
                    self.counts = scanned.metrics
                    self.messageTotal = files.info.commentCount
                    self.messages.append(contentsOf: new.map { (timecode(seconds), $0) })
                    self.messages = Array(self.messages.suffix(30))
                } catch {
                    self.terminalError = "数据采集失败。\n" + error.localizedDescription
                    if self.phase == .recording { self.stop() }
                }
            }
        }
    }

    func stop() {
        guard phase == .recording || phase == .starting, let stream, let output else { return }
        phase = .saving
        recordingOrigin = nil
        startDeadline?.cancel()
        ticker?.invalidate()
        duration = max(duration, elapsed())
        do { try stream.removeRecordingOutput(output) }
        catch {
            terminalError = error.localizedDescription
            Task { @MainActor in
                do { try await stream.stopCapture() }
                catch { self.complete(output, error: error) }
            }
        }
    }

    func streamDidBecomeInactive(_ stream: SCStream) {
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            if self.phase == .recording || self.phase == .starting {
                self.stop()
            } else if !self.phase.busy {
                self.disconnect()
                self.notice = "所选窗口已关闭，请重新选择直播窗口。"
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            let msg = "窗口共享已结束。\n" + error.localizedDescription
            if let output = self.output {
                self.terminalError = msg
                self.phase = .saving
                self.ticker?.invalidate()
                // The recording delegate normally finalizes the movie after stream loss.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    if self.output === output { self.complete(output, error: error) }
                }
            } else { self.disconnect(); self.notice = msg }
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { self.complete(recordingOutput, error: nil) }
    }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.complete(recordingOutput, error: error) }
    }

    private func complete(_ recording: SCRecordingOutput, error: Error?) {
        guard output === recording else { return }
        let seconds = max(duration, elapsed())
        ticker?.invalidate()
        startDeadline?.cancel()
        phase = .saving
        if let error { terminalError = error.localizedDescription }
        output = nil
        let status = terminalError == nil ? "已保存" : "录制中断"
        if inFlight { pendingFinish = (seconds, status) }
        else { finish(seconds, status) }
    }

    private func finish(_ seconds: Double, _ status: String) {
        pendingFinish = nil
        recordingOrigin = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        duration = seconds
        let finalStatus = terminalError == nil ? status : "录制中断"
        do { try files?.finish(duration: seconds, status: finalStatus) }
        catch { terminalError = error.localizedDescription }
        lastFolder = files?.folder
        files = nil
        disconnect()
        SCContentSharingPicker.shared.isActive = false
        refreshHistory()
        if let terminalError { notice = "录制已结束，已写入的文件保存在场次目录中。\n" + terminalError }
        didSave?()
    }
}
