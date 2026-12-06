//
//  MetadataKeeper.swift
//  FormatForge
//
//  元数据搬运：把源文件能保留下来的信息尽量带到输出。
//
//  AVFoundation 的导出会话默认**不会**帮你复制 metadata，重编码后 GPS、拍摄设备、
//  创建时间、标题这些都会丢；纯 PCM（WAV/AIFF）与 MP3 更没有 metadata 概念，
//  只能自己写容器里的 chunk / 标签。这里把这几条路统一收掉。
//

import Foundation
import AVFoundation

enum MetadataKeeper {

    struct Snapshot {
        /// 源文件的全部 metadata 项（原样保留，导出时再过滤）。
        var items: [AVMetadataItem] = []
        var creationDate: Date?
        /// 视频轨的 preferredTransform，用于在 composition 里恢复旋转/镜像。
        var videoTransform: CGAffineTransform = .identity
        var sourceName: String = ""
        var title: String = ""
        var artist: String = ""
        var comment: String = ""
        var isEmpty: Bool { items.isEmpty }
    }

    // MARK: - 读取

    static func snapshot(of url: URL, fallbackTitle: String) -> Snapshot {
        var snapshot = Snapshot()
        snapshot.sourceName = fallbackTitle
        snapshot.title = fallbackTitle

        let asset = AVURLAsset(url: url)
        snapshot.items = asset.metadata
        snapshot.creationDate = asset.creationDate?.dateValue
        if let videoTrack = asset.tracks(withMediaType: .video).first {
            snapshot.videoTransform = videoTrack.preferredTransform
        }
        if let title = commonString(in: asset.metadata, key: "title"), !title.isEmpty {
            snapshot.title = title
        }
        snapshot.artist = commonString(in: asset.metadata, key: "artist") ?? ""
        snapshot.comment = commonString(in: asset.metadata, key: "description")
            ?? commonString(in: asset.metadata, key: "comment")
            ?? ""
        return snapshot
    }

    private static func commonString(in items: [AVMetadataItem], key: String) -> String? {
        for item in items where item.commonKey?.rawValue == key {
            if let value = item.stringValue, !value.isEmpty { return value }
        }
        return nil
    }

    /// 转成可回写进导出会话的副本；没有 identifier 的项无法安全回写，跳过。
    /// - Parameter allowID3Metadata: 目标是 MP4/MOV 时传 false —— AVFoundation 不接受
    ///   ID3 键空间写进 QuickTime 容器，混进去会让导出直接失败。
    static func portableItems(_ snapshot: Snapshot, allowID3Metadata: Bool = true) -> [AVMetadataItem] {
        snapshot.items.compactMap { item in
            guard item.identifier != nil, let value = item.value else { return nil }
            if !allowID3Metadata && item.keySpace == .id3 { return nil }
            let copy = AVMutableMetadataItem()
            copy.identifier = item.identifier
            copy.keySpace = item.keySpace
            copy.key = item.key
            copy.value = value
            copy.extendedLanguageTag = item.extendedLanguageTag
            return copy
        }
    }

    // MARK: - 纯音频容器的标签

    /// 按目标容器挑一种写法：WAV 写 RIFF INFO，AIFF 写文本 chunk，MP3 写 ID3v2.3。
    /// CAF / FLAC / OGG 的标签由各自的引擎负责（FFmpeg 侧 `-map_metadata 0`）。
    static func writeSidecarTags(to url: URL, snapshot: Snapshot, container: AudioContainer) {
        switch container {
        case .wav:
            writeRIFFInfo(to: url, snapshot: snapshot)
        case .aiff:
            writeAIFFTags(to: url, snapshot: snapshot)
        default:
            break
        }
    }

    /// RIFF INFO chunk：INAM 标题 / IART 作者 / ICMT 注释 / ICRD 创建时间 / ISFT 编码器。
    static func writeRIFFInfo(to url: URL, snapshot: Snapshot) {
        guard var data = try? Data(contentsOf: url), data.count > 44 else { return }
        guard data.starts(with: Data("RIFF".utf8)), data.count > 12 else { return }
        guard !data.containsInfoChunk else { return }

        var body = Data("INFO".utf8)
        for (identifier, text) in riffPairs(snapshot) {
            guard let encoded = text.data(using: .utf8), !encoded.isEmpty else { continue }
            var value = encoded
            if value.count % 2 == 1 { value.append(0) }
            value.append(0)
            if value.count % 2 == 1 { value.append(0) }
            body.append(Data(identifier.utf8))
            body.append(uint32le(UInt32(value.count)))
            body.append(value)
        }
        guard body.count > 4 else { return }

        var chunk = Data("LIST".utf8)
        chunk.append(uint32le(UInt32(body.count)))
        chunk.append(body)

        data.append(chunk)
        let riffSize = UInt32(data.count - 8)
        data.replaceSubrange(4..<8, with: uint32le(riffSize))
        try? data.write(to: url, options: .atomic)
    }

    private static func riffPairs(_ snapshot: Snapshot) -> [(String, String)] {
        var pairs: [(String, String)] = [("INAM", snapshot.title)]
        if !snapshot.artist.isEmpty { pairs.append(("IART", snapshot.artist)) }
        if !snapshot.comment.isEmpty { pairs.append(("ICMT", snapshot.comment)) }
        if let date = snapshot.creationDate {
            pairs.append(("ICRD", isoDayString(date)))
        }
        pairs.append(("ISFT", "FormatForge"))
        return pairs
    }

    /// AIFF：NAME 标题、AUTH 作者、ANNO 注释，都是大端长度前缀的文本 chunk。
    static func writeAIFFTags(to url: URL, snapshot: Snapshot) {
        guard var data = try? Data(contentsOf: url), data.count > 12 else { return }
        guard data.starts(with: Data("FORM".utf8)) else { return }

        var appended = Data()
        let pairs = [("NAME", snapshot.title), ("AUTH", snapshot.artist), ("ANNO", snapshot.comment)]
        for (identifier, text) in pairs where !text.isEmpty {
            guard let encoded = text.data(using: .utf8) else { continue }
            var value = encoded
            if value.count % 2 == 1 { value.append(0) }
            appended.append(Data(identifier.utf8))
            appended.append(uint32be(UInt32(value.count)))
            appended.append(value)
        }
        guard !appended.isEmpty else { return }

        data.append(appended)
        let formSize = UInt32(data.count - 8)
        data.replaceSubrange(4..<8, with: uint32be(formSize))
        try? data.write(to: url, options: .atomic)
    }

    /// MP3：写 ID3v2.3（TIT2 标题 / TPE1 作者 / TIT3 注释 / TYER 年份 / TSSE 编码器）。
    /// 文本统一用 UTF-16 + BOM，中文不会被截断。
    static func writeID3v2(to url: URL, snapshot: Snapshot, encoder: String = "FormatForge LAME") {
        guard var data = try? Data(contentsOf: url), !data.isEmpty else { return }

        // 已有 ID3v2 标签先剥掉，避免叠加两层。
        if data.starts(with: Data("ID3".utf8)), data.count > 10 {
            let sizeBytes = Array(data[6..<10])
            let tagSize = sizeBytes.reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
            let total = 10 + tagSize + (data[5] & 0x10 != 0 ? 10 : 0)
            if total < data.count { data.removeFirst(total) }
        }

        var frames = Data()
        func addTextFrame(_ identifier: String, _ text: String) {
            guard !text.isEmpty else { return }
            var content = Data([0x01])                 // 1 = UTF-16 with BOM
            content.append(contentsOf: [0xFF, 0xFE])   // little-endian BOM
            for unit in text.utf16 {
                content.append(UInt8(unit & 0xFF))
                content.append(UInt8(unit >> 8))
            }
            content.append(contentsOf: [0x00, 0x00])
            frames.append(Data(identifier.utf8))
            frames.append(uint32be(UInt32(content.count)))
            frames.append(contentsOf: [0x00, 0x00])
            frames.append(content)
        }

        addTextFrame("TIT2", snapshot.title)
        addTextFrame("TPE1", snapshot.artist)
        addTextFrame("TIT3", snapshot.comment)
        if let date = snapshot.creationDate {
            addTextFrame("TYER", yearString(date))
        }
        addTextFrame("TSSE", encoder)
        guard !frames.isEmpty else { return }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [0x03, 0x00, 0x00])   // v2.3.0，无 flags
        output.append(syncsafe(UInt32(frames.count)))
        output.append(frames)
        output.append(data)
        try? output.write(to: url, options: .atomic)
    }

    // MARK: - 小工具

    private static func isoDayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func yearString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy"
        return formatter.string(from: date)
    }

    private static func uint32be(_ value: UInt32) -> Data {
        Data([UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private static func uint32le(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private static func syncsafe(_ value: UInt32) -> Data {
        Data([UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F),
              UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)])
    }
}

private extension Data {
    /// 粗略判断是否已经有 LIST/INFO：只在文件尾部 4 KB 内找，够用且便宜。
    var containsInfoChunk: Bool {
        let tail = suffix(Swift.min(count, 4096))
        guard let range = tail.range(of: Data("INFO".utf8)) else { return false }
        // "INFO" 出现在 LIST chunk 的 payload 开头，前 8 字节应该是 "LIST" + size
        let offset = distance(from: startIndex, to: range.lowerBound)
        guard offset >= 8 else { return false }
        let header = self[index(startIndex, offsetBy: offset - 8)..<index(startIndex, offsetBy: offset - 4)]
        return header.elementsEqual(Data("LIST".utf8))
    }
}
