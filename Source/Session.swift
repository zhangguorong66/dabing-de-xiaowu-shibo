import Foundation
import Vision
import CoreGraphics

enum Field: String, CaseIterable, Codable, Identifiable {
    case chat = "弹幕", online = "在线人数", likes = "点赞", views = "累计观看"
    var id: Self { self }
    var icon: String {
        switch self {
        case .chat: return "text.bubble"
        case .online: return "person.2"
        case .likes: return "heart"
        case .views: return "eye"
        }
    }
    static let metrics: [Field] = [.online, .likes, .views]
}

struct ScanResult {
    var lines: [String] = []
    var metrics: [Field: String] = [:]
}

struct RegionScanner {
    // Rectangles in the interface and in the saved manifest use a top-left origin.
    static func scan(_ image: CGImage, regions: [Field: CGRect]) throws -> ScanResult {
        var result = ScanResult()
        for (field, normalized) in regions {
            let rect = normalized.applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral
            guard let crop = image.cropping(to: rect), crop.width >= 4, crop.height >= 4 else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0.008
            try VNImageRequestHandler(cgImage: crop).perform([request])
            let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            let lines = observations.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if field == .chat { result.lines = lines }
            else {
                let matches = lines.flatMap { line in
                    line.matches(of: /[0-9０-９]+(?:[,，][0-9０-９]{3})*(?:\.[0-9０-９]+)?\s*[万亿萬億wWkK]?\+?/).map { String($0.output).trimmingCharacters(in: .whitespaces) }
                }
                if matches.count == 1 { result.metrics[field] = matches[0] }
            }
        }
        return result
    }
}

func timecode(_ seconds: Double, milliseconds: Bool = false) -> String {
    let total = Int((max(0, seconds.isFinite ? seconds : 0) * 1000).rounded())
    let s = total / 1000
    let base = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    return milliseconds ? base + String(format: ".%03d", total % 1000) : base
}

struct SessionInfo: Codable {
    var platform: String
    var roomName: String?
    var startedAt: Date
    var durationSeconds: Double = 0
    var status = "录制准备中"
    var regions: [String: CGRect]
    var timeBasis = "elapsed_s 为对应录像起点后的秒数，弹幕时间为首次识别到该行的采样时间。识别区域以左上角为原点，坐标范围 0 至 1。"
    var commentCount = 0
}

private extension Array where Element == String {
    func windowsMatching(_ lines: [String]) -> Bool {
        guard !lines.isEmpty, lines.count <= count else { return false }
        return (0...(count - lines.count)).contains { start in
            self[start..<(start + lines.count)].elementsEqual(lines)
        }
    }
}

final class SessionFiles {
    let folder: URL
    var movie: URL { folder.appendingPathComponent("直播录像.mp4") }
    private let chat: FileHandle
    private let metrics: FileHandle
    private(set) var info: SessionInfo
    private var previousLines: [String] = []
    private var nextMetric = 0.0
    private var closed = false
    static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(root: URL, platform: String, regions: [Field: CGRect], roomName: String? = nil) throws {
        let now = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        folder = root.appendingPathComponent("\(platform) \(f.string(from: now)) \(UUID().uuidString.prefix(5))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = folder.appendingPathComponent("弹幕.jsonl")
        let m = folder.appendingPathComponent("直播数据.csv")
        try Data().write(to: c)
        try Data("\u{FEFF}elapsed_s,timecode,observed_at,online_display,likes_display,total_views_display\r\n".utf8).write(to: m)
        chat = try FileHandle(forWritingTo: c)
        metrics = try FileHandle(forWritingTo: m)
        try metrics.seekToEnd()
        info = SessionInfo(platform: platform, roomName: roomName, startedAt: now, regions: Dictionary(uniqueKeysWithValues: regions.map { ($0.key.rawValue, $0.value) }))
        try save()
    }

    func started(_ date: Date) throws {
        info.startedAt = date
        info.status = "录制中"
        try save()
    }

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(info).write(to: folder.appendingPathComponent("场次.json"), options: .atomic)
    }

    // Visible rows generally scroll upwards. Keep identical messages when the overlap
    // shows they are separate rows. A blank frame can be a transient OCR miss.
    func append(_ sample: ScanResult, at seconds: Double) throws -> [String] {
        guard !closed else { return [] }
        var added: [String] = []
        if !sample.lines.isEmpty {
            let current = sample.lines
            var overlap = min(previousLines.count, current.count)
            while overlap > 0 && !previousLines.suffix(overlap).elementsEqual(current.prefix(overlap)) { overlap -= 1 }
            // If OCR sees just a subset of the previous visible rows, they are not new messages.
            let isSubset = current.count <= previousLines.count && previousLines.windowsMatching(current)
            added = isSubset ? [] : Array(current.dropFirst(overlap))
            previousLines = current
        }
        let wall = Self.formatter.string(from: info.startedAt.addingTimeInterval(seconds))
        let tc = timecode(seconds, milliseconds: true)
        for line in added {
            let event: [String: Any] = ["elapsed_s": seconds, "timecode": tc, "observed_at": wall, "text": line]
            var data = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
            data.append(10)
            try chat.write(contentsOf: data)
            info.commentCount += 1
        }
        if seconds >= nextMetric {
            let fields = Field.metrics.map { "\"" + (sample.metrics[$0] ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let prefix = [String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds), tc, wall]
            try metrics.write(contentsOf: Data(((prefix + fields).joined(separator: ",") + "\r\n").utf8))
            nextMetric = (floor(seconds / 5) + 1) * 5
        }
        return added
    }

    func finish(duration: Double, status: String) throws {
        guard !closed else { return }
        closed = true
        defer { try? chat.close(); try? metrics.close() }
        info.durationSeconds = duration
        info.status = status
        try save()
    }
}
