//
//  Models.swift
//  FormatForge
//
//  转换任务所需的纯数据类型：输出种类、容器、清晰度、任务与媒体文件。
//

import Foundation
import AVFoundation
import UniformTypeIdentifiers

// MARK: - 输出种类

enum OutputKind: String, Codable, CaseIterable, Identifiable {
    case video
    case audio
    case image
    case gif
    case livePhoto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .video: return "视频"
        case .audio: return "音频"
        case .image: return "图片"
        case .gif: return "GIF"
        case .livePhoto: return "实况照片"
        }
    }

    var subtitle: String {
        switch self {
        case .video: return "MP4 / MOV / M4V"
        case .audio: return "M4A / WAV / AIFF / CAF"
        case .image: return "JPEG / PNG / HEIC / TIFF / WebP"
        case .gif: return "动态图，可调帧率与宽度"
        case .livePhoto: return "3 秒动态 + 静帧，直接设锁屏壁纸"
        }
    }

    var symbolName: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .gif: return "photo.on.rectangle"
        case .livePhoto: return "livephoto"
        }
    }
}

// MARK: - 容器与清晰度

enum VideoContainer: String, Codable, CaseIterable, Identifiable {
    case mp4
    case mov
    case m4v
    case mkv
    case webm
    case avi
    case ts
    case flv

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }

    /// AVFoundation 能直接写出的容器；其余交给 FFmpeg。
    var isNative: Bool {
        switch self {
        case .mp4, .mov, .m4v: return true
        case .mkv, .webm, .avi, .ts, .flv: return false
        }
    }

    /// 能把 H.264/H.265 + AAC 原样塞进去的容器（copy 友好）。
    var supportsStreamCopy: Bool {
        switch self {
        case .mp4, .mov, .m4v, .mkv, .ts, .flv: return true
        case .avi, .webm: return false
        }
    }

    /// 容器本身是否接受 H.264 视频流（AVI 与 WebM 都不接受）。
    var supportsH264: Bool {
        switch self {
        case .mp4, .mov, .m4v, .mkv, .ts, .flv: return true
        case .avi, .webm: return false
        }
    }

    var avFileType: AVFileType {
        switch self {
        case .mov: return .mov
        case .m4v: return .m4v
        default: return .mp4
        }
    }

    var detail: String {
        switch self {
        case .mp4: return "通用性最好，绝大多数设备与平台直接播放"
        case .mov: return "QuickTime 原生容器，适合剪辑软件继续处理"
        case .m4v: return "Apple 生态常用，适合 iTunes / Apple TV 归类"
        case .mkv: return "装得下任意编码，适合归档（FFmpeg 封装）"
        case .webm: return "浏览器常用，需 VP8/VP9 + Opus/Vorbis（FFmpeg 封装）"
        case .avi: return "老设备与老软件兼容，H.264 兼容性一般（FFmpeg 封装）"
        case .ts: return "传输流，直播与电视盒子常用（FFmpeg 封装）"
        case .flv: return "老式网络视频容器，体积小（FFmpeg 封装）"
        }
    }

    var engineHint: String { isNative ? "原生" : "FFmpeg" }
}

enum VideoPreset: String, Codable, CaseIterable, Identifiable {
    case copy
    case source
    case p1080
    case p720
    case p540
    case p480
    case p360

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copy: return "原样封装"
        case .source: return "保持原始"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p540: return "540p"
        case .p480: return "480p"
        case .p360: return "360p"
        }
    }

    var detail: String {
        switch self {
        case .copy: return "不重新编码，只重写容器与编码标记，秒级完成"
        case .source: return "不缩放，使用最高质量编码"
        case .p1080: return "1920×1080 上限，约 8 Mbps"
        case .p720: return "1280×720 上限，约 5 Mbps"
        case .p540: return "960×540 上限，约 3 Mbps"
        case .p480: return "640×480 上限，约 2 Mbps"
        case .p360: return "小体积，适合聊天分享"
        }
    }

    /// 目标长边像素；nil 表示保持原始尺寸。
    var maxDimension: CGFloat? {
        switch self {
        case .copy: return nil
        case .source: return nil
        case .p1080: return 1920
        case .p720: return 1280
        case .p540: return 960
        case .p480: return 640
        case .p360: return 480
        }
    }

    var exportPreset: String {
        switch self {
        case .copy: return AVAssetExportPresetPassthrough
        case .source: return AVAssetExportPresetHighestQuality
        case .p1080: return AVAssetExportPreset1920x1080
        case .p720: return AVAssetExportPreset1280x720
        case .p540: return AVAssetExportPreset960x540
        case .p480: return AVAssetExportPreset640x480
        case .p360: return AVAssetExportPresetLowQuality
        }
    }

    var estimatedBitrate: Int {
        switch self {
        case .copy: return 0
        case .source: return 12_000_000
        case .p1080: return 8_000_000
        case .p720: return 5_000_000
        case .p540: return 3_000_000
        case .p480: return 2_000_000
        case .p360: return 900_000
        }
    }
}

enum AudioContainer: String, Codable, CaseIterable, Identifiable {
    case m4a
    case mp3
    case wav
    case aiff
    case caf
    case flac
    case alac
    case ogg
    case opus
    case ac3
    case wma

    var id: String { rawValue }

    var title: String {
        switch self {
        case .alac: return "ALAC"
        case .ac3: return "AC-3"
        default: return rawValue.uppercased()
        }
    }

    var fileExtension: String {
        switch self {
        case .alac: return "m4a"
        default: return rawValue
        }
    }

    var isPCM: Bool {
        switch self {
        case .wav, .aiff, .caf: return true
        default: return false
        }
    }

    /// AVFoundation 能直接写出的编码。
    var isNative: Bool {
        switch self {
        case .m4a, .wav, .aiff, .caf: return true
        case .mp3, .flac, .alac, .ogg, .opus, .ac3, .wma: return false
        }
    }

    var usesLAME: Bool { self == .mp3 }

    var engineHint: String {
        if usesLAME { return "LAME" }
        return isNative ? "原生" : "FFmpeg"
    }

    var detail: String {
        switch self {
        case .m4a: return "AAC 压缩，体积小，通用播放器都能打开"
        case .mp3: return "最通用的有损格式，LAME 编码，车机与老设备通吃"
        case .wav: return "无损 PCM，兼容 Windows / 安卓剪辑软件"
        case .aiff: return "无损 PCM，Apple 音频工作流常用"
        case .caf: return "Apple Core Audio 容器，支持高采样率"
        case .flac: return "无损压缩，体积约为 WAV 的 60%"
        case .alac: return "Apple 无损编码，装进 m4a 容器"
        case .ogg: return "Ogg Vorbis，网页与开源生态常用"
        case .opus: return "低码率高音质，语音与网页首选"
        case .ac3: return "杜比数字，家庭影院与 DVD 时代通用"
        case .wma: return "Windows Media Audio，老播放器兼容"
        }
    }
}

enum AudioChannelMode: String, Codable, CaseIterable, Identifiable {
    case mono
    case stereo

    var id: String { rawValue }
    var title: String { self == .mono ? "单声道" : "立体声" }
    var channelCount: Int { self == .mono ? 1 : 2 }
}

// MARK: - 转换参数

struct ConversionRequest: Codable, Equatable {
    var kind: OutputKind = .video

    var videoContainer: VideoContainer = .mp4
    var videoPreset: VideoPreset = .source
    var removeAudio: Bool = false

    var audioContainer: AudioContainer = .m4a
    var audioBitrate: Int = 192_000
    var audioSampleRate: Int = 44_100
    var audioChannels: AudioChannelMode = .stereo

    /// 起始时间（秒）。0 表示从头开始。
    var trimStart: Double = 0
    /// 结束时间（秒）。nil 表示到结尾。
    var trimEnd: Double?

    var gifFPS: Int = 12
    var gifWidth: Int = 480

    /// 图片转换选项。用可选值是为了兼容旧版本持久化里没有这个键的 jobs.json。
    var imageOptions: ImageOptions?

    /// 实况照片选项。同样用可选值兼容旧持久化。
    var livePhotoOptions: LivePhotoOptions?

    /// 锁屏壁纸预设。非空时先按机型屏幕分辨率重编码成竖屏满屏短片，再把静帧钉在首帧。
    var livePhotoWallpaperPreset: WallpaperPreset?

    /// 壁纸的适配方式（铺满裁切 / 完整留边）。
    var livePhotoWallpaperFit: WallpaperFit?

    /// 图片选项的统一入口（未设置时返回默认值）。
    var image: ImageOptions {
        get { imageOptions ?? ImageOptions() }
        set { imageOptions = newValue }
    }

    /// 实况照片选项的统一入口。
    var livePhoto: LivePhotoOptions {
        get { livePhotoOptions ?? LivePhotoOptions() }
        set { livePhotoOptions = newValue }
    }

    var fileExtension: String {
        switch kind {
        case .video: return videoContainer.fileExtension
        case .audio: return audioContainer.fileExtension
        case .image: return image.container.fileExtension
        case .gif: return "gif"
        case .livePhoto: return "mov"
        }
    }

    var summary: String {
        switch kind {
        case .video:
            var parts = [videoContainer.title, videoPreset.title]
            if removeAudio { parts.append("静音") }
            if hasTrim { parts.append("已裁剪") }
            return parts.joined(separator: " · ")
        case .audio:
            var parts = [audioContainer.title]
            if audioContainer == .m4a {
                parts.append("\(audioBitrate / 1000)kbps")
            }
            parts.append("\(audioSampleRate / 1000)kHz")
            parts.append(audioChannels.title)
            if hasTrim { parts.append("已裁剪") }
            return parts.joined(separator: " · ")
        case .image:
            var parts = [image.container.title]
            if let side = image.maxDimension {
                parts.append("长边 \(Int(side))")
            } else {
                parts.append("原尺寸")
            }
            if image.container.supportsAlpha && image.keepAlpha {
                parts.append("保留透明")
            }
            parts.append("质量 \(Int((image.quality * 100).rounded()))")
            return parts.joined(separator: " · ")
        case .gif:
            var parts = ["GIF", "\(gifFPS)fps", "宽 \(gifWidth)"]
            if hasTrim { parts.append("已裁剪") }
            return parts.joined(separator: " · ")
        case .livePhoto:
            var parts = [livePhoto.stillFormat.title, String(format: "%.1f秒", livePhoto.duration)]
            parts.append("静帧 \(String(format: "%.1f", livePhoto.stillTime))s")
            if let side = livePhoto.maxDimension {
                parts.append("长边 \(Int(side))")
            }
            if !livePhoto.keepOriginalAudio { parts.append("静音") }
            return parts.joined(separator: " · ")
        }
    }

    var hasTrim: Bool {
        trimStart > 0.01 || (trimEnd ?? -1) > 0.01
    }

    /// 裁剪区间；未设置结束时间时裁剪到素材结尾。
    func timeRange(duration: Double) -> CMTimeRange {
        let start = max(0, min(trimStart, max(0, duration - 0.05)))
        let end = min(trimEnd ?? duration, duration)
        let length = max(0.05, end - start)
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                           duration: CMTime(seconds: length, preferredTimescale: 600))
    }

    static var `default`: ConversionRequest { ConversionRequest() }
}

// MARK: - 任务

enum JobStatus: String, Codable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    var title: String {
        switch self {
        case .queued: return "排队中"
        case .running: return "转换中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    var symbolName: String {
        switch self {
        case .queued: return "clock"
        case .running: return "arrow.triangle.2.circlepath"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    var isFinished: Bool {
        self == .completed || self == .failed || self == .cancelled
    }
}

struct ConversionJob: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var inputPath: String
    var inputName: String
    var outputPath: String
    var outputName: String
    var request: ConversionRequest
    var status: JobStatus = .queued
    var progress: Double = 0
    var message: String = ""
    var createdAt: Date = Date()
    var finishedAt: Date?
    var outputBytes: Int64 = 0
    var sourceDuration: Double = 0

    var inputURL: URL { URL(fileURLWithPath: inputPath) }
    var outputURL: URL { URL(fileURLWithPath: outputPath) }

    var progressText: String {
        switch status {
        case .queued: return "等待开始"
        case .running: return "\(Int(progress * 100))%"
        case .completed: return SizeFormatter.format(outputBytes)
        case .failed: return message.isEmpty ? "转换失败" : message
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - 本地素材

enum MediaKind: String, Codable {
    case video
    case audio
    case gif
    case image
    case other

    var title: String {
        switch self {
        case .video: return "视频"
        case .audio: return "音频"
        case .gif: return "GIF"
        case .image: return "图片"
        case .other: return "文件"
        }
    }

    var symbolName: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .gif: return "photo.on.rectangle.angled"
        case .image: return "photo"
        case .other: return "doc"
        }
    }

    var isMedia: Bool { self != .other }

    static func detect(from url: URL) -> MediaKind {
        let ext = url.pathExtension.lowercased()
        if ext == "gif" { return .gif }
        if ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "ts", "m2ts", "3gp", "wmv", "mpg", "mpeg"].contains(ext) {
            return .video
        }
        if ["m4a", "mp3", "aac", "wav", "aiff", "aif", "caf", "flac", "ogg", "opus", "wma"].contains(ext) {
            return .audio
        }
        if ["jpg", "jpeg", "png", "heic", "webp", "tiff", "bmp"].contains(ext) {
            return .image
        }
        return .other
    }
}

struct MediaFile: Identifiable, Equatable {
    var id: UUID = UUID()
    var url: URL
    var name: String
    var kind: MediaKind
    var bytes: Int64 = 0
    var duration: Double = 0
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var createdAt: Date = Date()

    var sizeText: String { SizeFormatter.format(bytes) }

    var durationText: String {
        guard kind != .image else { return "" }
        guard duration > 0 else { return "--:--" }
        return TimeFormatter.clock(duration)
    }

    var resolutionText: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "" }
        return "\(pixelWidth)×\(pixelHeight)"
    }

    var baseName: String {
        (name as NSString).deletingPathExtension
    }

    /// 实况照片的配对资源：静帧旁边同名 mov，或配对短片旁边同名静帧。
    /// 文件层面能配上的，就是一张完整的实况照片。
    var livePhotoPair: URL? {
        let fm = FileManager.default
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "heic", "heif"].contains(ext) {
            let candidate = url.deletingPathExtension().appendingPathExtension("mov")
            return fm.fileExists(atPath: candidate.path) ? candidate : nil
        }
        if ext == "mov" {
            for imageExt in ["heic", "jpg", "jpeg"] {
                let candidate = url.deletingPathExtension().appendingPathExtension(imageExt)
                if fm.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        return nil
    }

    /// 是否是实况照片的一对文件之一。
    var isLivePhotoAsset: Bool {
        kind == .image && livePhotoPair != nil
    }

    static func make(url: URL) -> MediaFile {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let created = (attributes?[.creationDate] as? Date) ?? Date()
        let probe = MediaProbe.info(for: url)
        return MediaFile(url: url,
                         name: url.lastPathComponent,
                         kind: MediaKind.detect(from: url),
                         bytes: bytes,
                         duration: probe.duration,
                         pixelWidth: probe.pixelWidth,
                         pixelHeight: probe.pixelHeight,
                         createdAt: created)
    }
}
