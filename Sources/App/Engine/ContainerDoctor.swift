//
//  ContainerDoctor.swift
//  FormatForge
//
//  容器体检 + 无损重封装。
//
//  很多「iOS 打不开 / 相册不认 / 预览黑屏」的视频并不是编码坏了，而是容器层面的问题：
//    · 分片 MP4（fMP4，moof 结构）—— 剪辑软件、录制工具常见，系统预览不认；
//    · HEVC 被标成 hev1 —— Apple 只认 hvc1，两个字节的差别，直接决定能不能播；
//    · moov 索引在文件尾部 —— 边下边播失败、AirDrop 过去打不开；
//    · AV1 / VP9 塞进 MP4 —— 系统解码器不支持。
//  前三种只要把轨道样本原样搬进一个标准容器（remux，零重编码），秒级就能修好，
//  后两种必须重新编码，这里只负责如实告知。
//

import AVFoundation
import Foundation

// MARK: - 问题

enum ContainerIssue: Equatable, Identifiable {
    /// 分片 MP4，moof 结构，系统预览与部分播放器不认。
    case fragmentedMP4
    /// moov 索引在文件尾部，无法边下边播。
    case moovAtEnd
    /// 根本没有 moov，文件残缺。
    case missingMoov
    /// HEVC 使用 hev1 标记，Apple 只认 hvc1。
    case hev1Tag
    /// AV1 视频轨。
    case av1Video
    /// VP9 视频轨。
    case vp9Video
    /// MP4 里内嵌 Opus 音频。
    case opusInMP4
    /// 非常见的 sample entry。
    case unknownSampleEntry(String)

    var id: String {
        switch self {
        case .fragmentedMP4: return "fragmented"
        case .moovAtEnd: return "moov-at-end"
        case .missingMoov: return "missing-moov"
        case .hev1Tag: return "hev1"
        case .av1Video: return "av1"
        case .vp9Video: return "vp9"
        case .opusInMP4: return "opus-in-mp4"
        case .unknownSampleEntry(let code): return "unknown-\(code)"
        }
    }

    var title: String {
        switch self {
        case .fragmentedMP4: return "分片 MP4（fMP4）"
        case .moovAtEnd: return "索引位于文件尾部"
        case .missingMoov: return "缺少 moov 索引"
        case .hev1Tag: return "HEVC 标记为 hev1"
        case .av1Video: return "AV1 视频轨"
        case .vp9Video: return "VP9 视频轨"
        case .opusInMP4: return "MP4 内嵌 Opus"
        case .unknownSampleEntry(let code): return "非常见编码 \(code)"
        }
    }

    var detail: String {
        switch self {
        case .fragmentedMP4:
            return "录制/剪辑软件输出的分片容器，iOS 预览与相册常拒绝读取。重封装成标准 MP4 即可播，画质零损失。"
        case .moovAtEnd:
            return "索引写在文件最后，边下边播会失败。重封装时把索引前移，秒级完成。"
        case .missingMoov:
            return "文件缺少索引，通常已经在传输中损坏，只能重新导出源文件。"
        case .hev1Tag:
            return "HEVC 的两种标记里 Apple 只认 hvc1，hev1 会被系统播放器直接跳过。改成 hvc1 不需要重新编码。"
        case .av1Video:
            return "AV1 需要 A17 及以上芯片的硬件解码，且系统对 AV1-in-MP4 支持有限，需要转成 H.264 / HEVC。"
        case .vp9Video:
            return "iOS 没有 VP9 的 MP4 解码路径，必须转码成 H.264 / HEVC。"
        case .opusInMP4:
            return "Opus 在 MP4 里属于非标准组合，改用 M4A(AAC) 更稳。"
        case .unknownSampleEntry(let code):
            return "sample entry『\(code)』不在系统的常见支持列表里，多半需要转码。"
        }
    }

    var isRemuxFixable: Bool {
        switch self {
        case .fragmentedMP4, .moovAtEnd, .hev1Tag: return true
        case .missingMoov, .av1Video, .vp9Video, .opusInMP4, .unknownSampleEntry: return false
        }
    }
}

// MARK: - 报告

struct ContainerReport {
    let url: URL
    let brands: [String]
    let topLevelBoxes: [String]
    let videoSampleEntry: String?
    let audioSampleEntry: String?
    let isFragmented: Bool
    let isPlayable: Bool
    let fileSize: Int64
    let issues: [ContainerIssue]

    var isHealthy: Bool { issues.isEmpty }

    /// 只靠重封装（不重编码）就能修好。
    var canRepairWithoutReencoding: Bool {
        !issues.isEmpty && issues.allSatisfy { $0.isRemuxFixable }
    }

    var needsReencoding: Bool {
        issues.contains { !$0.isRemuxFixable }
    }

    var videoCodecLabel: String {
        guard let entry = videoSampleEntry else { return "无视频轨" }
        switch entry {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "ap4h", "ap4x": return "ProRes"
        case "mp4v": return "MPEG-4"
        default: return entry
        }
    }

    var audioCodecLabel: String {
        guard let entry = audioSampleEntry else { return "无音频轨" }
        switch entry {
        case "mp4a": return "AAC"
        case "alac": return "ALAC"
        case "ac-3": return "AC-3"
        case "ec-3": return "E-AC-3"
        case "Opus": return "Opus"
        case "fLaC": return "FLAC"
        case "lpcm", "sowt", "twos": return "PCM"
        default: return entry
        }
    }

    var headline: String {
        if isHealthy { return "容器正常" }
        if canRepairWithoutReencoding { return "可无损修复" }
        return "需要转码"
    }

    var advice: String {
        if isHealthy {
            return "容器结构标准，系统可直接播放。"
        }
        if canRepairWithoutReencoding {
            let names = issues.map(\.title).joined(separator: "、")
            return "检测到 \(names)。选择『原样封装』即可秒级修好，画质与音质完全不变。"
        }
        let names = issues.map(\.title).joined(separator: "、")
        return "检测到 \(names)，无法只靠重封装解决，请选择需要转码的输出规格。"
    }
}

// MARK: - 体检

enum ContainerDoctor {

    private struct Box {
        let type: String
        let payload: Range<Int>
    }

    static func inspect(url: URL) -> ContainerReport {
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let ext = url.pathExtension.lowercased()

        var brands: [String] = []
        var topLevel: [String] = []
        var videoEntry: String?
        var audioEntry: String?
        var fragmented = false
        var hasMoov = false
        var moovAtEnd = false
        var lastOffset: Int64 = 0

        if let (boxes, size) = scanTopLevel(url: url) {
            topLevel = boxes.map { $0.type }
            fragmented = topLevel.contains("moof")
            hasMoov = topLevel.contains("moov")
            moovAtEnd = hasMoov && topLevel.last == "moov"
            lastOffset = size
            if let moovIndex = boxes.firstIndex(where: { $0.type == "moov" }),
               let moovData = readData(url: url, offset: boxes[moovIndex].payload.lowerBound, length: boxes[moovIndex].payload.count) {
                let entries = stsdEntries(in: moovData, payload: 0..<moovData.count)
                for entry in entries {
                    if videoEntry == nil, videoSampleEntries.contains(entry) { videoEntry = entry }
                    if audioEntry == nil, audioSampleEntries.contains(entry) { audioEntry = entry }
                }
                if videoEntry == nil, let first = entries.first { videoEntry = first }
            }
            if let ftypIndex = boxes.firstIndex(where: { $0.type == "ftyp" }),
               let ftypData = readData(url: url, offset: boxes[ftypIndex].payload.lowerBound, length: boxes[ftypIndex].payload.count) {
                brands = parseBrands(ftypData)
            }
        }
        _ = lastOffset

        let asset = AVURLAsset(url: url)
        let playable = asset.isPlayable

        var issues: [ContainerIssue] = []
        let isMP4Family = ["mp4", "m4v", "mov", "qt", "fv4"].contains(ext) || !brands.isEmpty

        if isMP4Family {
            if !hasMoov { issues.append(.missingMoov) }
            if fragmented { issues.append(.fragmentedMP4) }
            if moovAtEnd { issues.append(.moovAtEnd) }
            if videoEntry == "hev1" { issues.append(.hev1Tag) }
            if videoEntry == "av01" { issues.append(.av1Video) }
            if videoEntry == "vp09" { issues.append(.vp9Video) }
            if audioEntry == "Opus" { issues.append(.opusInMP4) }
            if let entry = videoEntry, !videoSampleEntries.contains(entry) {
                issues.append(.unknownSampleEntry(entry))
            }
        } else if !playable {
            // mkv / avi / flv / webm / wmv 这类容器不在系统支持范围内。
            issues.append(.unknownSampleEntry(ext.isEmpty ? "?" : ext.uppercased()))
        }

        return ContainerReport(url: url,
                               brands: brands,
                               topLevelBoxes: topLevel,
                               videoSampleEntry: videoEntry,
                               audioSampleEntry: audioEntry,
                               isFragmented: fragmented,
                               isPlayable: playable,
                               fileSize: fileSize,
                               issues: issues)
    }

    private static let videoSampleEntries: Set<String> = [
        "avc1", "avc3", "hvc1", "hev1", "av01", "vp09", "vp08",
        "mp4v", "ap4h", "ap4x", "apch", "apcn", "apcs", "apco", "jpeg", "mjpa"
    ]

    private static let audioSampleEntries: Set<String> = [
        "mp4a", "alac", "ac-3", "ec-3", "Opus", "fLaC", "lpcm", "sowt", "twos",
        "ulaw", "alaw", "samr", "dtsc", "dtsh"
    ]

    // MARK: box 解析

    private static func scanTopLevel(url: URL) -> (boxes: [Box], size: Int64)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = Int64((try? handle.seekToEnd()) ?? 0)
        var offset: Int64 = 0
        var boxes: [Box] = []

        while offset + 8 <= size {
            try? handle.seek(toOffset: UInt64(offset))
            guard let header = try? handle.read(upToCount: 16), header.count >= 8 else { break }
            let size32 = readU32(header, 0)
            let type = fourcc(header, 4)
            var headerSize: Int64 = 8
            var boxSize = Int64(size32)
            if size32 == 1, header.count >= 16 {
                boxSize = Int64(readU64(header, 8))
                headerSize = 16
            } else if size32 == 0 {
                boxSize = size - offset
            }
            guard boxSize >= headerSize, offset + boxSize <= size else { break }
            boxes.append(Box(type: type, payload: Int(offset + headerSize)..<Int(offset + boxSize)))
            offset += boxSize
        }
        try? handle.close()
        return (boxes, size)
    }

    private static func readData(url: URL, offset: Int, length: Int) -> Data? {
        guard length > 0, length <= 32 * 1024 * 1024 else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))
        return try? handle.read(upToCount: length)
    }

    private static func boxes(in data: Data, start: Int, end: Int) -> [Box] {
        var result: [Box] = []
        var index = start
        let limit = min(end, data.count)
        while index + 8 <= limit {
            let size32 = readU32(data, index)
            let type = fourcc(data, index + 4)
            var headerSize = 8
            var boxSize = Int(size32)
            if size32 == 1 {
                guard index + 16 <= limit else { break }
                boxSize = Int(readU64(data, index + 8))
                headerSize = 16
            } else if size32 == 0 {
                boxSize = limit - index
            }
            guard boxSize >= headerSize, index + boxSize <= limit else { break }
            result.append(Box(type: type, payload: (index + headerSize)..<(index + boxSize)))
            index += boxSize
        }
        return result
    }

    private static func stsdEntries(in data: Data, payload: Range<Int>) -> [String] {
        var entries: [String] = []
        let traks = boxes(in: data, start: payload.lowerBound, end: payload.upperBound).filter { $0.type == "trak" }
        for trak in traks {
            var range = trak.payload
            var found: Box?
            for key in ["mdia", "minf", "stbl", "stsd"] {
                found = boxes(in: data, start: range.lowerBound, end: range.upperBound).first { $0.type == key }
                guard let box = found else { break }
                range = box.payload
            }
            guard let stsd = found, stsd.type == "stsd" else { continue }
            // stsd: 4 字节 version/flags + 4 字节 entry count + 第一个 sample entry
            let start = stsd.payload.lowerBound + 8
            guard start + 8 <= stsd.payload.upperBound, start + 8 <= data.count else { continue }
            entries.append(fourcc(data, start + 4))
        }
        return entries
    }

    private static func parseBrands(_ data: Data) -> [String] {
        guard data.count >= 8 else { return [] }
        var brands: [String] = []
        brands.append(fourcc(data, 0))
        var index = 8
        while index + 4 <= data.count {
            brands.append(fourcc(data, index))
            index += 4
        }
        return brands.filter { !$0.isEmpty && $0.count == 4 }
    }

    private static func readU32(_ data: Data, _ index: Int) -> UInt32 {
        guard index + 4 <= data.count else { return 0 }
        let base = data.startIndex + index
        return (UInt32(data[base]) << 24) | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8) | UInt32(data[base + 3])
    }

    private static func readU64(_ data: Data, _ index: Int) -> UInt64 {
        let high = UInt64(readU32(data, index))
        let low = UInt64(readU32(data, index + 4))
        return (high << 32) | low
    }

    private static func fourcc(_ data: Data, _ index: Int) -> String {
        guard index + 4 <= data.count else { return "" }
        let base = data.startIndex + index
        var scalars = String.UnicodeScalarView()
        for i in 0..<4 {
            let byte = data[base + i]
            scalars.append(UnicodeScalar(byte < 32 || byte > 126 ? UInt8(46) : byte))
        }
        return String(scalars)
    }
}

// MARK: - 无损重封装

/// 把轨道样本原样搬进标准容器，不碰像素与采样。
final class ContainerRepair: JobCancellable {

    private var session: AVAssetExportSession?
    private var timer: DispatchSourceTimer?
    private var cancelled = false
    private let workQueue = DispatchQueue(label: "com.formatforge.repair")

    func cancel() {
        cancelled = true
        session?.cancelExport()
        timer?.cancel()
        timer = nil
    }

    func run(input: URL,
             output: URL,
             request: ConversionRequest,
             progress: @escaping (Double) -> Void,
             completion: @escaping (Result<Void, Error>) -> Void) {

        let asset = AVURLAsset(url: input)
        let duration = asset.duration.seconds
        let range = request.hasTrim ? request.timeRange(duration: duration) : CMTimeRange(start: .zero, duration: asset.duration)

        let base: AVAsset
        if request.hasTrim || request.removeAudio {
            let composition = AVMutableComposition()
            var tracks: [AVAssetTrack] = asset.tracks(withMediaType: .video)
            if !request.removeAudio {
                tracks += asset.tracks(withMediaType: .audio)
            }
            for track in tracks {
                guard let target = composition.addMutableTrack(withMediaType: track.mediaType,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try? target.insertTimeRange(range, of: track, at: .zero)
                // manual tracks do not inherit the rotation matrix; keep it or the video flips.
                target.preferredTransform = track.preferredTransform
            }
            base = composition
        } else {
            base = asset
        }

        let ext = output.pathExtension.lowercased()
        var candidates: [AVFileType] = []
        switch ext {
        case "mov": candidates = [.mov, .mp4]
        case "m4v": candidates = [.m4v, .mp4, .mov]
        default: candidates = [.mp4, .mov]
        }
        let snapshot = MetadataKeeper.snapshot(of: input,
                                                 fallbackTitle: input.deletingPathExtension().lastPathComponent)
        attempt(candidates: candidates, index: 0, asset: base, snapshot: snapshot,
                output: output, progress: progress, completion: completion)
    }

    private func attempt(candidates: [AVFileType],
                         index: Int,
                         asset: AVAsset,
                         snapshot: MetadataKeeper.Snapshot,
                         output: URL,
                         progress: @escaping (Double) -> Void,
                         completion: @escaping (Result<Void, Error>) -> Void) {

        guard !cancelled else {
            completion(.failure(ExportError.cancelled))
            return
        }
        guard index < candidates.count else {
            completion(.failure(ExportError.failed("这个文件无法在无损模式下重新封装，请改用需要转码的输出规格。")))
            return
        }

        let fileType = candidates[index]
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            attempt(candidates: candidates, index: index + 1, asset: asset, snapshot: snapshot,
                    output: output, progress: progress, completion: completion)
            return
        }
        guard session.supportedFileTypes.contains(fileType) else {
            attempt(candidates: candidates, index: index + 1, asset: asset, snapshot: snapshot,
                    output: output, progress: progress, completion: completion)
            return
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("repair-\(UUID().uuidString).\(fileType == .mov ? "mov" : (fileType == .m4v ? "m4v" : "mp4"))")
        try? FileManager.default.removeItem(at: tempURL)

        session.outputURL = tempURL
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        // passthrough export does not carry metadata over automatically.
        session.metadata = MetadataKeeper.portableItems(snapshot, allowID3Metadata: false)
        self.session = session

        let source = DispatchSource.makeTimerSource(queue: workQueue)
        source.schedule(deadline: .now() + 0.15, repeating: 0.2)
        source.setEventHandler { [weak self] in
            guard let self = self, let running = self.session else { return }
            let value = Double(running.progress)
            DispatchQueue.main.async { progress(value) }
        }
        source.resume()
        timer = source

        session.exportAsynchronously { [weak self] in
            guard let self = self else { return }
            self.timer?.cancel()
            self.timer = nil
            DispatchQueue.main.async {
                switch session.status {
                case .completed:
                    do {
                        try? FileManager.default.removeItem(at: output)
                        try FileManager.default.moveItem(at: tempURL, to: output)
                        progress(1)
                        completion(.success(()))
                    } catch {
                        completion(.failure(ExportError.failed(error.localizedDescription)))
                    }
                case .cancelled:
                    try? FileManager.default.removeItem(at: tempURL)
                    completion(.failure(ExportError.cancelled))
                case .failed:
                    try? FileManager.default.removeItem(at: tempURL)
                    // 换下一个容器再试一次，多数是容器与轨道组合不受支持。
                    self.attempt(candidates: candidates, index: index + 1, asset: asset, snapshot: snapshot,
                                 output: output, progress: progress, completion: completion)
                default:
                    try? FileManager.default.removeItem(at: tempURL)
                    self.attempt(candidates: candidates, index: index + 1, asset: asset, snapshot: snapshot,
                                 output: output, progress: progress, completion: completion)
                }
            }
        }
    }
}