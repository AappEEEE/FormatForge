// Sources/App/Engine/LivePhotoEngine.swift

import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import Photos
import PhotosUI

// MARK: - 静态封面格式定义

enum StillFormat: String, Codable, CaseIterable, Identifiable {
    case heic
    case jpeg

    var id: String { rawValue }

    var title: String {
        switch self {
        case .heic:
            return "HEIC"
        case .jpeg:
            return "JPEG"
        }
    }

    var fileExtension: String {
        switch self {
        case .heic:
            return "heic"
        case .jpeg:
            return "jpg"
        }
    }

    var detail: String {
        switch self {
        case .heic:
            return "苹果原生高效图像格式，体积更小且保留更佳动态范围"
        case .jpeg:
            return "通用兼容性最佳，适合跨平台分享与老旧设备查看"
        }
    }

    var utType: UTType {
        switch self {
        case .heic:
            return .heic
        case .jpeg:
            return .jpeg
        }
    }
}

// MARK: - 实况生成参数与诊断模型

struct LivePhotoOptions: Codable, Equatable {
    var startTime: Double = 0        // 从视频第几秒开始取，不要超过 duration
    var duration: Double = 3.0       // 实况长度，1.0–5.0
    var stillTime: Double = 0.6      // 关键帧落在片段内的第几秒（0 ≤ stillTime ≤ duration）
    var stillFormat: StillFormat = .heic
    var stillQuality: Double = 0.9
    var maxDimension: CGFloat? = nil // 关键帧长边上限，nil 表示原尺寸
    var keepOriginalAudio: Bool = true
}

struct LivePhotoDiagnostics: Equatable {
    var hasIdentifier: Bool
    var identifierMatch: Bool
    var identifier: String?
    var hasStillImageTimeTrack: Bool
    var stillTime: Double?
    var duration: Double
    var videoCodec: String
    var audioCodec: String?
    var stillPixelSize: CGSize
    var videoPixelSize: CGSize
    var issues: [String]
    var headline: String        // 「配对正确」「标识符不一致」这类一句话结论
    var advice: String          // 给用户的处理建议
    var canPlayAsLivePhoto: Bool
}

struct LivePhotoIdentifier: Equatable {
    var identifier: String
    var stillURL: URL
    var videoURL: URL
    var stillTime: Double
    var duration: Double
}

// MARK: - 错误定义

enum LivePhotoError: LocalizedError {
    case cancelled
    case invalidSource
    case noVideoTrack
    case noStillFrame
    case unsupportedContainer
    case notLivePhoto(String)
    case photoLibraryDenied
    case saveFailed(String)
    case buildFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "操作已取消"
        case .invalidSource:
            return "输入媒体文件无效或时间范围超出视频长度"
        case .noVideoTrack:
            return "未在源文件中检测到有效的视频轨道"
        case .noStillFrame:
            return "无法从指定时间点提取静态关键帧"
        case .unsupportedContainer:
            return "当前输出容器不支持直接无损封装，请关闭仅复制模式后重试"
        case .notLivePhoto(let reason):
            return "不是有效的实况照片：\(reason)"
        case .photoLibraryDenied:
            return "未获得系统相册写入权限，请在系统设置中允许访问照片"
        case .saveFailed(let reason):
            return "保存到系统相册失败：\(reason)"
        case .buildFailed(let reason):
            return "构建实况照片失败：\(reason)"
        }
    }
}

// MARK: - 内部任务状态协调器

private final class JobCoordinator<Output> {
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var highestProgress: Double = 0
    private let cleanupURLs: [URL]
    private let progressHandler: (Double) -> Void
    private let completionHandler: (Result<Output, Error>) -> Void

    init(
        cleanupURLs: [URL],
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Output, Error>) -> Void
    ) {
        self.cleanupURLs = cleanupURLs
        self.progressHandler = progress
        self.completionHandler = completion
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }

    var isFinished: Bool {
        lock.lock()
        let value = finished
        lock.unlock()
        return value
    }

    func reportProgress(_ rawValue: Double) {
        lock.lock()
        guard !finished && !cancelled else {
            lock.unlock()
            return
        }
        let clamped = min(max(rawValue, 0.0), 1.0)
        guard clamped > highestProgress else {
            lock.unlock()
            return
        }
        highestProgress = clamped
        let handler = progressHandler
        lock.unlock()

        DispatchQueue.main.async {
            handler(clamped)
        }
    }

    func succeed(_ output: Output) {
        lock.lock()
        guard !finished && !cancelled else {
            lock.unlock()
            return
        }
        finished = true
        let needFinalProgress = highestProgress < 1.0
        highestProgress = 1.0
        let pHandler = progressHandler
        let cHandler = completionHandler
        lock.unlock()

        DispatchQueue.main.async {
            if needFinalProgress {
                pHandler(1.0)
            }
            cHandler(.success(output))
        }
    }

    func fail(_ error: Error) {
        lock.lock()
        guard !finished && !cancelled else {
            lock.unlock()
            return
        }
        finished = true
        let urls = cleanupURLs
        let cHandler = completionHandler
        lock.unlock()

        Self.removeFiles(urls)
        DispatchQueue.main.async {
            cHandler(.failure(error))
        }
    }

    func cancel(onCancel: (() -> Void)? = nil) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        cancelled = true
        finished = true
        let urls = cleanupURLs
        let cHandler = completionHandler
        lock.unlock()

        onCancel?()
        Self.removeFiles(urls)
        DispatchQueue.main.async {
            cHandler(.failure(LivePhotoError.cancelled))
        }
    }

    static func removeFiles(_ urls: [URL]) {
        let fm = FileManager.default
        for url in urls where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }
}

// MARK: - 内部元数据与编码工具

private enum LivePhotoMetadataHelper {
    static let contentIdentifierKey = "com.apple.quicktime.content.identifier"
    static let stillImageTimeKey = "com.apple.quicktime.still-image-time"
    static let stillImageTimeSpecIdentifier = "mdta/com.apple.quicktime.still-image-time"
    static let appleMakerAssetIdentifierKey = "17"
    static let appleMakerNamespace = "http://ns.apple.com/maker/1.0/"
    static let appleMakerPrefix = "apple"

    /// 创建写入 MOV 文件级与视频轨级的 content.identifier 元数据项
    static func makeContentIdentifierItem(identifier: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = contentIdentifierKey as (NSCopying & NSObjectProtocol)
        item.value = identifier as (NSCopying & NSObjectProtocol)
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// 手工构造 mebx 轨道所需的 still-image-time 格式描述
    static func makeStillImageTimeFormatDescription() throws -> CMFormatDescription {
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: stillImageTimeSpecIdentifier,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var formatDescription: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr, let desc = formatDescription else {
            throw LivePhotoError.buildFailed("无法创建 still-image-time 元数据格式描述（错误码 \(status)）")
        }
        return desc
    }

    /// 构造在关键帧时间点写入的 AVTimedMetadataGroup
    static func makeStillImageTimeGroup(at presentationTime: CMTime) -> AVTimedMetadataGroup {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = stillImageTimeKey as (NSCopying & NSObjectProtocol)
        item.value = NSNumber(value: 0)
        item.dataType = kCMMetadataBaseDataType_SInt8 as String

        let timeRange = CMTimeRange(
            start: presentationTime,
            duration: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        return AVTimedMetadataGroup(items: [item], timeRange: timeRange)
    }

    /// 构造包含苹果 Maker / IPTC Extension / EXIF 标识符的 CGImageMetadata
    static func makeStillImageMetadata(identifier: String) -> CGImageMetadata {
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(
            metadata,
            appleMakerNamespace as CFString,
            appleMakerPrefix as CFString,
            nil
        )
        CGImageMetadataSetValueWithPath(
            metadata,
            nil,
            "\(appleMakerPrefix):\(appleMakerAssetIdentifierKey)" as CFString,
            identifier as CFString
        )

        CGImageMetadataRegisterNamespaceForPrefix(
            metadata,
            kCGImageMetadataNamespaceIPTCExtension,
            kCGImageMetadataPrefixIPTCExtension,
            nil
        )
        CGImageMetadataSetValueWithPath(
            metadata,
            nil,
            "\(kCGImageMetadataPrefixIPTCExtension as String):ContentIdentifier" as CFString,
            identifier as CFString
        )

        CGImageMetadataSetValueWithPath(
            metadata,
            nil,
            "exif:UserComment" as CFString,
            identifier as CFString
        )
        return metadata
    }

    /// 从 AVMetadataItem 列表中提取 content.identifier 字符串
    static func extractIdentifier(from items: [AVMetadataItem]) -> String? {
        for item in items {
            let isMatchingIdentifier = item.identifier == .quickTimeMetadataContentIdentifier
            let isMatchingKey = item.keySpace == .quickTimeMetadata &&
                (item.key as? String) == contentIdentifierKey
            let isMatchingCommonKey = item.commonKey == .commonKeyIdentifier

            if isMatchingIdentifier || isMatchingKey || isMatchingCommonKey {
                if let str = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                    return str
                }
                if let str = (item.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                    return str
                }
            }
        }
        return nil
    }

    /// 将 FourCharCode 转换为可读编码名称
    static func readableCodecName(for formatDescription: CMFormatDescription) -> String {
        let subType = CMFormatDescriptionGetMediaSubType(formatDescription)
        switch subType {
        case kCMVideoCodecType_H264:
            return "H.264"
        case kCMVideoCodecType_HEVC:
            return "HEVC"
        case 0x68657631: // 'hev1'
            return "HEVC (hev1)"
        case kCMVideoCodecType_AppleProRes422:
            return "ProRes 422"
        case kCMVideoCodecType_AppleProRes4444:
            return "ProRes 4444"
        case kCMVideoCodecType_MPEG4Video:
            return "MPEG-4"
        case kAudioFormatMPEG4AAC:
            return "AAC"
        case kAudioFormatAppleLossless:
            return "Apple Lossless"
        case kAudioFormatLinearPCM:
            return "Linear PCM"
        case kAudioFormatMPEGLayer3:
            return "MP3"
        default:
            return fourCCString(subType)
        }
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [CChar] = [
            CChar(bitPattern: UInt8((code >> 24) & 0xFF)),
            CChar(bitPattern: UInt8((code >> 16) & 0xFF)),
            CChar(bitPattern: UInt8((code >> 8) & 0xFF)),
            CChar(bitPattern: UInt8(code & 0xFF)),
            0
        ]
        let str = String(cString: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? "未知" : str
    }
}

// MARK: - 实况照片构建器

final class LivePhotoBuilder: JobCancellable {
    private let inputVideo: URL
    private let stillOutput: URL
    private let videoOutput: URL
    private let options: LivePhotoOptions

    private let stateLock = NSLock()
    private var coordinator: JobCoordinator<LivePhotoIdentifier>?
    private var activeReader: AVAssetReader?
    private var activeWriter: AVAssetWriter?
    private var isStarted = false
    private var isCancelledBeforeStart = false

    init(inputVideo: URL, stillOutput: URL, videoOutput: URL, options: LivePhotoOptions) {
        self.inputVideo = inputVideo
        self.stillOutput = stillOutput
        self.videoOutput = videoOutput
        self.options = options
    }

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Result<LivePhotoIdentifier, Error>) -> Void) {
        stateLock.lock()
        guard !isStarted else {
            stateLock.unlock()
            return
        }
        isStarted = true
        let cancelledEarly = isCancelledBeforeStart
        let job = JobCoordinator<LivePhotoIdentifier>(
            cleanupURLs: [stillOutput, videoOutput],
            progress: progress,
            completion: completion
        )
        self.coordinator = job
        stateLock.unlock()

        if cancelledEarly {
            job.cancel()
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.executeBuild(with: job)
        }
    }

    func cancel() {
        stateLock.lock()
        isCancelledBeforeStart = true
        let job = coordinator
        let reader = activeReader
        let writer = activeWriter
        stateLock.unlock()

        if let job = job {
            job.cancel {
                reader?.cancelReading()
                writer?.cancelWriting()
            }
        } else {
            JobCoordinator<LivePhotoIdentifier>.removeFiles([stillOutput, videoOutput])
        }
    }

    // MARK: 构建主流程

    private func executeBuild(with job: JobCoordinator<LivePhotoIdentifier>) {
        guard !job.isCancelled else { return }

        guard FileManager.default.fileExists(atPath: inputVideo.path) else {
            job.fail(LivePhotoError.invalidSource)
            return
        }

        let asset = AVURLAsset(url: inputVideo, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            job.fail(LivePhotoError.noVideoTrack)
            return
        }

        let totalDuration = CMTimeGetSeconds(asset.duration)
        guard totalDuration.isFinite && totalDuration > 0 else {
            job.fail(LivePhotoError.invalidSource)
            return
        }

        guard options.startTime >= 0 && options.startTime < totalDuration else {
            job.fail(LivePhotoError.invalidSource)
            return
        }

        let availableDuration = totalDuration - options.startTime
        let requestedDuration = min(max(options.duration, 0.1), 10.0)
        let effectiveDuration = min(requestedDuration, availableDuration)
        guard effectiveDuration > 0.05 else {
            job.fail(LivePhotoError.invalidSource)
            return
        }

        let clampedStillOffset = min(max(options.stillTime, 0.0), effectiveDuration)
        let identifier = UUID().uuidString

        job.reportProgress(0.05)

        // 1. 提取并编码静态封面图
        do {
            try generateStillImage(
                from: asset,
                identifier: identifier,
                stillOffset: clampedStillOffset,
                job: job
            )
        } catch {
            if !job.isCancelled {
                job.fail(error)
            }
            return
        }

        guard !job.isCancelled else { return }
        job.reportProgress(0.25)

        // 2. 构建配对 MOV（包含视频轨、可选音频轨、content.identifier 与 mebx 关键帧时间轨）
        do {
            try buildPairedMOV(
                from: asset,
                videoTrack: videoTrack,
                identifier: identifier,
                effectiveDuration: effectiveDuration,
                stillOffset: clampedStillOffset,
                job: job
            )
        } catch {
            if !job.isCancelled {
                job.fail(error)
            }
            return
        }
    }

    // MARK: 静态关键帧提取与写入

    private func generateStillImage(
        from asset: AVAsset,
        identifier: String,
        stillOffset: Double,
        job: JobCoordinator<LivePhotoIdentifier>
    ) throws {
        guard !job.isCancelled else { throw LivePhotoError.cancelled }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let primaryTime = CMTime(seconds: options.startTime + stillOffset, preferredTimescale: 600)
        let extractedCGImage: CGImage
        if let frame = try? generator.copyCGImage(at: primaryTime, actualTime: nil) {
            extractedCGImage = frame
        } else {
            let fallbackTime = CMTime(seconds: options.startTime, preferredTimescale: 600)
            guard let fallbackFrame = try? generator.copyCGImage(at: fallbackTime, actualTime: nil) else {
                throw LivePhotoError.noStillFrame
            }
            extractedCGImage = fallbackFrame
        }

        guard !job.isCancelled else { throw LivePhotoError.cancelled }

        let finalImage = resizeIfNeeded(extractedCGImage, maxDimension: options.maxDimension)

        let directory = stillOutput.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        JobCoordinator<LivePhotoIdentifier>.removeFiles([stillOutput])

        let quality = min(max(options.stillQuality, 0.05), 1.0)
        let utTypeIdentifier = options.stillFormat.utType.identifier as CFString

        let imageMetadata = LivePhotoMetadataHelper.makeStillImageMetadata(identifier: identifier)
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyMakerAppleDictionary: [
                LivePhotoMetadataHelper.appleMakerAssetIdentifierKey: identifier
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: identifier
            ],
            kCGImagePropertyIPTCDictionary: [
                LivePhotoMetadataHelper.contentIdentifierKey: identifier
            ]
        ]

        // 优先使用 CGImageDestinationAddImageAndMetadata 写入完整元数据，失败时降级写入基础属性保证流程成功
        if let destination = CGImageDestinationCreateWithURL(stillOutput as CFURL, utTypeIdentifier, 1, nil) {
            CGImageDestinationAddImageAndMetadata(destination, finalImage, imageMetadata, properties as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return
            }
        }

        JobCoordinator<LivePhotoIdentifier>.removeFiles([stillOutput])
        guard let fallbackDestination = CGImageDestinationCreateWithURL(stillOutput as CFURL, utTypeIdentifier, 1, nil) else {
            throw LivePhotoError.buildFailed("无法创建静态封面图像输出目标")
        }
        CGImageDestinationAddImage(fallbackDestination, finalImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(fallbackDestination) else {
            throw LivePhotoError.buildFailed("写入静态封面图像文件失败")
        }
    }

    private func resizeIfNeeded(_ image: CGImage, maxDimension: CGFloat?) -> CGImage {
        guard let maxDim = maxDimension, maxDim > 0 else {
            return image
        }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longest = max(width, height)
        guard longest > maxDim else {
            return image
        }

        let scale = maxDim / longest
        let targetWidth = max(1, Int((width * scale).rounded()))
        let targetHeight = max(1, Int((height * scale).rounded()))

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage() ?? image
    }

    // MARK: 配对 MOV 构建（AVAssetReader + AVAssetWriter）

    private func buildPairedMOV(
        from asset: AVAsset,
        videoTrack: AVAssetTrack,
        identifier: String,
        effectiveDuration: Double,
        stillOffset: Double,
        job: JobCoordinator<LivePhotoIdentifier>
    ) throws {
        let directory = videoOutput.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        JobCoordinator<LivePhotoIdentifier>.removeFiles([videoOutput])

        let startCMTime = CMTime(seconds: options.startTime, preferredTimescale: 600)
        let durationCMTime = CMTime(seconds: effectiveDuration, preferredTimescale: 600)
        let clipTimeRange = CMTimeRange(start: startCMTime, duration: durationCMTime)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw LivePhotoError.buildFailed("初始化媒体读取器失败：\(error.localizedDescription)")
        }
        reader.timeRange = clipTimeRange

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: videoOutput, fileType: .mov)
        } catch {
            throw LivePhotoError.buildFailed("初始化 MOV 写入器失败：\(error.localizedDescription)")
        }

        stateLock.lock()
        self.activeReader = reader
        self.activeWriter = writer
        stateLock.unlock()

        // 1. 写入文件级 content.identifier
        let contentIDItem = LivePhotoMetadataHelper.makeContentIdentifierItem(identifier: identifier)
        writer.metadata = [contentIDItem]

        // 2. 配置视频轨（兼容编码直通复制，不兼容则重编码为 H.264）
        let videoFormatDesc = videoTrack.formatDescriptions.first.map { $0 as! CMFormatDescription }
        let canPassthroughVideo = canDirectCopyVideo(formatDescription: videoFormatDesc, writer: writer)

        let videoReaderOutput: AVAssetReaderTrackOutput
        let videoWriterInput: AVAssetWriterInput
        var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

        if canPassthroughVideo, let desc = videoFormatDesc {
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            videoReaderOutput = output

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
            input.expectsMediaDataInRealTime = false
            input.transform = videoTrack.preferredTransform
            input.metadata = [contentIDItem]
            videoWriterInput = input
        } else {
            let naturalSize = videoTrack.naturalSize
            let targetWidth = max(16, (Int(abs(naturalSize.width).rounded()) / 2) * 2)
            let targetHeight = max(16, (Int(abs(naturalSize.height).rounded()) / 2) * 2)
            let frameRate = max(24, Int((videoTrack.nominalFrameRate > 0 ? videoTrack.nominalFrameRate : 30).rounded()))

            let readerSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
            output.alwaysCopiesSampleData = false
            videoReaderOutput = output

            let writerSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: targetWidth,
                AVVideoHeightKey: targetHeight,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(2_500_000, targetWidth * targetHeight * 4),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: frameRate
                ]
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: writerSettings)
            input.expectsMediaDataInRealTime = false
            input.transform = videoTrack.preferredTransform
            input.metadata = [contentIDItem]
            videoWriterInput = input

            let adaptorAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: targetWidth,
                kCVPixelBufferHeightKey as String: targetHeight
            ]
            pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: adaptorAttributes
            )
        }

        guard reader.canAdd(videoReaderOutput), writer.canAdd(videoWriterInput) else {
            throw LivePhotoError.buildFailed("无法将视频轨添加到读写管线")
        }
        reader.add(videoReaderOutput)
        writer.add(videoWriterInput)

        // 3. 配置音频轨（保留原声时直通复制，不兼容则转码为 AAC）
        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?

        if options.keepOriginalAudio, let audioTrack = asset.tracks(withMediaType: .audio).first {
            let audioFormatDesc = audioTrack.formatDescriptions.first.map { $0 as! CMFormatDescription }
            if canDirectCopyAudio(formatDescription: audioFormatDesc, writer: writer), let desc = audioFormatDesc {
                let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
                aOut.alwaysCopiesSampleData = false
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
                aIn.expectsMediaDataInRealTime = false
                if reader.canAdd(aOut), writer.canAdd(aIn) {
                    reader.add(aOut)
                    writer.add(aIn)
                    audioReaderOutput = aOut
                    audioWriterInput = aIn
                }
            } else {
                let pcmSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
                let aacSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000
                ]
                let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: pcmSettings)
                aOut.alwaysCopiesSampleData = false
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                aIn.expectsMediaDataInRealTime = false
                if reader.canAdd(aOut), writer.canAdd(aIn) {
                    reader.add(aOut)
                    writer.add(aIn)
                    audioReaderOutput = aOut
                    audioWriterInput = aIn
                }
            }
        }

        // 4. 配置 mebx 关键帧时间元数据轨
        let mebxFormatDesc = try LivePhotoMetadataHelper.makeStillImageTimeFormatDescription()
        let metadataWriterInput = AVAssetWriterInput(
            mediaType: .metadata,
            outputSettings: nil,
            sourceFormatHint: mebxFormatDesc
        )
        metadataWriterInput.expectsMediaDataInRealTime = false
        let metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataWriterInput)

        guard writer.canAdd(metadataWriterInput) else {
            throw LivePhotoError.buildFailed("无法添加 still-image-time 元数据轨")
        }
        writer.add(metadataWriterInput)

        // 5. 启动读写并精确对齐会话起始时间戳
        guard reader.startReading() else {
            throw LivePhotoError.buildFailed(reader.error?.localizedDescription ?? "媒体读取器启动失败")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw LivePhotoError.buildFailed(writer.error?.localizedDescription ?? "MOV 写入器启动失败")
        }

        let firstVideoSample = videoReaderOutput.copyNextSampleBuffer()
        let firstAudioSample = audioReaderOutput?.copyNextSampleBuffer()

        guard let initialVideoSample = firstVideoSample else {
            reader.cancelReading()
            writer.cancelWriting()
            throw LivePhotoError.noVideoTrack
        }

        let videoFirstPTS = CMSampleBufferGetPresentationTimeStamp(initialVideoSample)
        var sessionStartTime = videoFirstPTS
        if let audioSample = firstAudioSample {
            let audioFirstPTS = CMSampleBufferGetPresentationTimeStamp(audioSample)
            if audioFirstPTS.isValid && audioFirstPTS < sessionStartTime {
                sessionStartTime = audioFirstPTS
            }
        }

        writer.startSession(atSourceTime: sessionStartTime)

        // 在 stillTime 位置写入 mebx 定时元数据组
        let stillPresentationTime = CMTimeAdd(
            sessionStartTime,
            CMTime(seconds: stillOffset, preferredTimescale: 600)
        )
        let stillTimeGroup = LivePhotoMetadataHelper.makeStillImageTimeGroup(at: stillPresentationTime)
        metadataAdaptor.append(stillTimeGroup)
        metadataWriterInput.markAsFinished()

        // 6. 并行泵送视频与音频样本
        let group = DispatchGroup()
        let videoQueue = DispatchQueue(label: "com.formatforge.livephoto.video", qos: .userInitiated)
        let audioQueue = DispatchQueue(label: "com.formatforge.livephoto.audio", qos: .userInitiated)
        let sessionStartSeconds = CMTimeGetSeconds(sessionStartTime)

        var pendingFirstVideo: CMSampleBuffer? = initialVideoSample
        group.enter()
        videoWriterInput.requestMediaDataWhenReady(on: videoQueue) {
            while videoWriterInput.isReadyForMoreMediaData {
                if job.isCancelled {
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                let sample: CMSampleBuffer?
                if let first = pendingFirstVideo {
                    sample = first
                    pendingFirstVideo = nil
                } else {
                    sample = videoReaderOutput.copyNextSampleBuffer()
                }

                guard let buffer = sample else {
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
                if let adaptor = pixelBufferAdaptor {
                    if let pixelBuffer = CMSampleBufferGetImageBuffer(buffer) {
                        adaptor.append(pixelBuffer, withPresentationTime: pts)
                    }
                } else {
                    videoWriterInput.append(buffer)
                }

                let elapsed = max(0, CMTimeGetSeconds(pts) - sessionStartSeconds)
                let fraction = min(1.0, elapsed / effectiveDuration)
                job.reportProgress(0.25 + fraction * 0.65)
            }
        }

        if let aReaderOut = audioReaderOutput, let aWriterIn = audioWriterInput {
            var pendingFirstAudio: CMSampleBuffer? = firstAudioSample
            group.enter()
            aWriterIn.requestMediaDataWhenReady(on: audioQueue) {
                while aWriterIn.isReadyForMoreMediaData {
                    if job.isCancelled {
                        aWriterIn.markAsFinished()
                        group.leave()
                        return
                    }

                    let sample: CMSampleBuffer?
                    if let first = pendingFirstAudio {
                        sample = first
                        pendingFirstAudio = nil
                    } else {
                        sample = aReaderOut.copyNextSampleBuffer()
                    }

                    guard let buffer = sample else {
                        aWriterIn.markAsFinished()
                        group.leave()
                        return
                    }

                    aWriterIn.append(buffer)
                }
            }
        }

        group.wait()

        if job.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            return
        }

        if reader.status == .failed {
            writer.cancelWriting()
            job.fail(LivePhotoError.buildFailed(reader.error?.localizedDescription ?? "读取源视频样本失败"))
            return
        }

        job.reportProgress(0.95)

        let finishSemaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finishSemaphore.signal()
        }
        finishSemaphore.wait()

        if job.isCancelled {
            return
        }

        if writer.status == .completed {
            let result = LivePhotoIdentifier(
                identifier: identifier,
                stillURL: stillOutput,
                videoURL: videoOutput,
                stillTime: stillOffset,
                duration: effectiveDuration
            )
            job.succeed(result)
        } else {
            job.fail(LivePhotoError.buildFailed(writer.error?.localizedDescription ?? "封装 MOV 文件失败"))
        }
    }

    private func canDirectCopyVideo(formatDescription: CMFormatDescription?, writer: AVAssetWriter) -> Bool {
        guard let desc = formatDescription else { return false }
        let subType = CMFormatDescriptionGetMediaSubType(desc)
        let isSupportedCodec = (subType == kCMVideoCodecType_H264 || subType == kCMVideoCodecType_HEVC)
        return isSupportedCodec && writer.canApply(outputSettings: nil, forMediaType: .video)
    }

    private func canDirectCopyAudio(formatDescription: CMFormatDescription?, writer: AVAssetWriter) -> Bool {
        guard let desc = formatDescription else { return false }
        let subType = CMFormatDescriptionGetMediaSubType(desc)
        let isSupportedCodec = (
            subType == kAudioFormatMPEG4AAC ||
            subType == kAudioFormatAppleLossless ||
            subType == kAudioFormatLinearPCM
        )
        return isSupportedCodec && writer.canApply(outputSettings: nil, forMediaType: .audio)
    }
}

// MARK: - 实况照片提取普通视频

final class LivePhotoExtractor: JobCancellable {
    private let videoInput: URL
    private let stillInput: URL?
    private let output: URL
    private let container: VideoContainer
    private let copyOnly: Bool
    /// 需要裁剪时传进来的区间；nil 表示整段导出。
    private let trimRange: CMTimeRange?

    private let stateLock = NSLock()
    private var coordinator: JobCoordinator<Void>?
    private var exportSession: AVAssetExportSession?
    private var progressTimer: DispatchSourceTimer?
    private var isStarted = false
    private var isCancelledBeforeStart = false

    init(videoInput: URL,
         stillInput: URL?,
         output: URL,
         container: VideoContainer,
         copyOnly: Bool,
         trimRange: CMTimeRange? = nil) {
        self.videoInput = videoInput
        self.stillInput = stillInput
        self.output = output
        self.container = container
        self.copyOnly = copyOnly
        self.trimRange = trimRange
    }

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        stateLock.lock()
        guard !isStarted else {
            stateLock.unlock()
            return
        }
        isStarted = true
        let cancelledEarly = isCancelledBeforeStart
        let job = JobCoordinator<Void>(
            cleanupURLs: [output],
            progress: progress,
            completion: completion
        )
        self.coordinator = job
        stateLock.unlock()

        if cancelledEarly {
            job.cancel()
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.executeExtraction(with: job)
        }
    }

    func cancel() {
        stateLock.lock()
        isCancelledBeforeStart = true
        let job = coordinator
        let session = exportSession
        let timer = progressTimer
        progressTimer = nil
        stateLock.unlock()

        timer?.cancel()
        if let job = job {
            job.cancel {
                session?.cancelExport()
            }
        } else {
            JobCoordinator<Void>.removeFiles([output])
        }
    }

    private func executeExtraction(with job: JobCoordinator<Void>) {
        guard !job.isCancelled else { return }

        guard FileManager.default.fileExists(atPath: videoInput.path) else {
            job.fail(LivePhotoError.invalidSource)
            return
        }

        // 若传入了静态封面图，安全预检其可用性，避免无效路径引发异常
        if let stillURL = stillInput, FileManager.default.fileExists(atPath: stillURL.path) {
            _ = CGImageSourceCreateWithURL(stillURL as CFURL, nil)
        }

        let asset = AVURLAsset(url: videoInput, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard !asset.tracks(withMediaType: .video).isEmpty else {
            job.fail(LivePhotoError.noVideoTrack)
            return
        }

        let targetFileType = container.avFileType
        let compatiblePresets = AVAssetExportSession.exportPresets(compatibleWith: asset)
        let preferredPreset = (copyOnly || container.isNative)
            ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality

        let chosenPreset: String
        if compatiblePresets.contains(preferredPreset) {
            chosenPreset = preferredPreset
        } else if copyOnly {
            job.fail(LivePhotoError.unsupportedContainer)
            return
        } else if compatiblePresets.contains(AVAssetExportPresetHighestQuality) {
            chosenPreset = AVAssetExportPresetHighestQuality
        } else if let first = compatiblePresets.first {
            chosenPreset = first
        } else {
            job.fail(LivePhotoError.unsupportedContainer)
            return
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: chosenPreset) else {
            job.fail(LivePhotoError.unsupportedContainer)
            return
        }

        guard session.supportedFileTypes.contains(targetFileType) else {
            if copyOnly {
                job.fail(LivePhotoError.unsupportedContainer)
                return
            }
            // 若直通模式不支持目标容器，尝试切换至高质量重编码会话
            guard let transcodeSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
                  transcodeSession.supportedFileTypes.contains(targetFileType) else {
                job.fail(LivePhotoError.unsupportedContainer)
                return
            }
            startExport(session: transcodeSession, fileType: targetFileType, job: job)
            return
        }

        startExport(session: session, fileType: targetFileType, job: job)
    }

    private func startExport(
        session: AVAssetExportSession,
        fileType: AVFileType,
        job: JobCoordinator<Void>
    ) {
        let directory = output.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        JobCoordinator<Void>.removeFiles([output])

        session.outputURL = output
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        // 裁剪：只在需要时设置，整段导出不碰它。
        if let range = trimRange, range.duration.seconds > 0.05 {
            session.timeRange = range
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self, weak session] in
            guard let self = self, let activeSession = session else { return }
            if job.isCancelled {
                self.stopTimer()
                return
            }
            let current = Double(activeSession.progress)
            if current > 0 {
                job.reportProgress(min(current, 0.99))
            }
        }

        stateLock.lock()
        if job.isCancelled {
            stateLock.unlock()
            return
        }
        self.exportSession = session
        self.progressTimer = timer
        stateLock.unlock()

        timer.resume()
        job.reportProgress(0.05)

        session.exportAsynchronously { [weak self] in
            self?.stopTimer()
            if job.isCancelled {
                return
            }

            switch session.status {
            case .completed:
                job.succeed(())
            case .cancelled:
                job.cancel()
            case .failed:
                job.fail(LivePhotoError.buildFailed(session.error?.localizedDescription ?? "导出视频失败"))
            default:
                job.fail(LivePhotoError.buildFailed("导出视频异常中断"))
            }
        }
    }

    private func stopTimer() {
        stateLock.lock()
        let timer = progressTimer
        progressTimer = nil
        stateLock.unlock()
        timer?.cancel()
    }
}

// MARK: - 实况元数据读取与诊断

enum LivePhotoIO {
    /// 读取配对视频中的 com.apple.quicktime.content.identifier
    static func identifier(inVideo url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)

        if let assetID = LivePhotoMetadataHelper.extractIdentifier(from: asset.metadata) {
            return assetID
        }
        for track in asset.tracks(withMediaType: .video) {
            if let trackID = LivePhotoMetadataHelper.extractIdentifier(from: track.metadata) {
                return trackID
            }
        }
        return nil
    }

    /// 读取静态封面图中的资产标识符（支持 Apple MakerNote 17、IPTC Extension 与 EXIF UserComment）
    static func identifier(inStill url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            if let makerApple = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any],
               let appleID = makerApple[LivePhotoMetadataHelper.appleMakerAssetIdentifierKey] as? String {
                let trimmed = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }

            if let iptc = properties[kCGImagePropertyIPTCDictionary as String] as? [String: Any] {
                if let iptcID = iptc[LivePhotoMetadataHelper.contentIdentifierKey] as? String {
                    let trimmed = iptcID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
                if let iptcContentID = iptc["ContentIdentifier"] as? String {
                    let trimmed = iptcContentID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }

            if let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
               let comment = exif[kCGImagePropertyExifUserComment as String] as? String {
                let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }

        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            let candidatePaths = [
                "\(LivePhotoMetadataHelper.appleMakerPrefix):\(LivePhotoMetadataHelper.appleMakerAssetIdentifierKey)",
                "\(kCGImageMetadataPrefixIPTCExtension as String):ContentIdentifier",
                "exif:UserComment"
            ]
            for path in candidatePaths {
                if let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, path as CFString) as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }

            var enumeratedValue: String?
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
                let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
                if name == LivePhotoMetadataHelper.appleMakerAssetIdentifierKey ||
                    name == "ContentIdentifier" ||
                    name == LivePhotoMetadataHelper.contentIdentifierKey {
                    if let str = CGImageMetadataTagCopyValue(tag) as? String {
                        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            enumeratedValue = trimmed
                            return false
                        }
                    }
                }
                return true
            }
            if let found = enumeratedValue {
                return found
            }
        }

        return nil
    }

    /// 读取配对视频 mebx 轨道中的 still-image-time 关键帧时刻（秒）
    static func stillTime(inVideo url: URL) -> Double? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        guard let metadataTrack = findStillImageTimeTrack(in: asset) else {
            return nil
        }

        guard let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let trackOutput = AVAssetReaderTrackOutput(track: metadataTrack, outputSettings: nil)
        let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: trackOutput)

        guard reader.canAdd(trackOutput) else { return nil }
        reader.add(trackOutput)
        guard reader.startReading() else { return nil }

        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        while let group = adaptor.nextTimedMetadataGroup() {
            for item in group.items {
                let isStillTimeItem = item.identifier == AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.still-image-time") ||
                    (item.keySpace == .quickTimeMetadata && (item.key as? String) == LivePhotoMetadataHelper.stillImageTimeKey)
                if isStillTimeItem {
                    let startSeconds = CMTimeGetSeconds(group.timeRange.start)
                    if startSeconds.isFinite && startSeconds >= 0 {
                        return startSeconds
                    }
                    if let num = item.numberValue?.doubleValue, num.isFinite {
                        return num
                    }
                }
            }
        }
        return nil
    }

    /// 全面检查静态封面图与配对视频的实况兼容性与元数据完整性
    static func inspect(still: URL?, video: URL) -> LivePhotoDiagnostics {
        let asset = AVURLAsset(url: video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videoTrack = asset.tracks(withMediaType: .video).first
        let audioTrack = asset.tracks(withMediaType: .audio).first

        let assetLevelID = LivePhotoMetadataHelper.extractIdentifier(from: asset.metadata)
        let trackLevelID = videoTrack.flatMap { LivePhotoMetadataHelper.extractIdentifier(from: $0.metadata) }
        let videoID = assetLevelID ?? trackLevelID
        let stillID = still.flatMap { identifier(inStill: $0) }

        let hasStillTimeTrack = findStillImageTimeTrack(in: asset) != nil
        let resolvedStillTime = hasStillTimeTrack ? stillTime(inVideo: video) : nil

        let rawDuration = CMTimeGetSeconds(asset.duration)
        let duration = (rawDuration.isFinite && rawDuration > 0) ? rawDuration : 0

        let videoCodec: String
        if let vTrack = videoTrack, let desc = vTrack.formatDescriptions.first {
            videoCodec = LivePhotoMetadataHelper.readableCodecName(for: desc as! CMFormatDescription)
        } else {
            videoCodec = "未知"
        }

        let audioCodec: String?
        if let aTrack = audioTrack, let desc = aTrack.formatDescriptions.first {
            audioCodec = LivePhotoMetadataHelper.readableCodecName(for: desc as! CMFormatDescription)
        } else {
            audioCodec = nil
        }

        let videoPixelSize: CGSize
        if let vTrack = videoTrack {
            let transformed = vTrack.naturalSize.applying(vTrack.preferredTransform)
            videoPixelSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        } else {
            videoPixelSize = .zero
        }

        let stillPixelSize: CGSize
        if let stillURL = still,
           FileManager.default.fileExists(atPath: stillURL.path),
           let source = CGImageSourceCreateWithURL(stillURL as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let w = props[kCGImagePropertyPixelWidth as String] as? CGFloat,
           let h = props[kCGImagePropertyPixelHeight as String] as? CGFloat {
            stillPixelSize = CGSize(width: w, height: h)
        } else {
            stillPixelSize = .zero
        }

        var issues: [String] = []

        if videoTrack == nil {
            issues.append("配对视频中未检测到有效视频轨。")
        }

        if videoID == nil {
            issues.append("视频缺少 com.apple.quicktime.content.identifier，iOS 不会认成实况照片。")
        } else if assetLevelID == nil || trackLevelID == nil {
            issues.append("视频的 content.identifier 未同时写入文件级与视频轨元数据，部分系统版本可能无法识别。")
        }

        if let stillURL = still {
            if !FileManager.default.fileExists(atPath: stillURL.path) || stillPixelSize == .zero {
                issues.append("静态封面图无法读取或文件已损坏。")
            } else if stillID == nil {
                issues.append("静态封面图缺少资产标识符（Asset Identifier），无法与视频配对。")
            }
            if let vID = videoID, let sID = stillID, vID != sID {
                issues.append("封面图与视频的标识符不一致（封面：\(sID)，视频：\(vID)），相册无法合并为实况照片。")
            }
        }

        if !hasStillTimeTrack {
            issues.append("视频缺少 still-image-time（mebx）元数据轨，相册无法定位封面关键帧时刻。")
        }

        if duration > 5.0 {
            issues.append(String(format: "配对视频时长 %.1f 秒，超出实况照片常规的 3 秒，微信等 App 可能只显示静态图。", duration))
        } else if duration > 0 && duration < 0.5 {
            issues.append(String(format: "配对视频时长仅 %.2f 秒，过短可能导致实况播放不流畅。", duration))
        }

        if videoTrack != nil && videoCodec != "H.264" && videoCodec != "HEVC" {
            issues.append("视频编码为 \(videoCodec)，iOS 实况照片推荐使用 H.264 或 HEVC 编码。")
        }

        if video.pathExtension.lowercased() != "mov" {
            issues.append("配对视频扩展名为 .\(video.pathExtension.lowercased())，标准实况照片视频应为 .mov 容器。")
        }

        let hasIdentifier: Bool
        let identifierMatch: Bool
        let canPlayAsLivePhoto: Bool

        if still != nil {
            hasIdentifier = (videoID != nil || stillID != nil)
            if let vID = videoID, let sID = stillID {
                identifierMatch = (vID == sID)
            } else {
                identifierMatch = false
            }
            canPlayAsLivePhoto = (videoTrack != nil) &&
                identifierMatch &&
                hasStillTimeTrack &&
                (stillPixelSize != .zero)
        } else {
            hasIdentifier = (videoID != nil)
            identifierMatch = (videoID != nil)
            canPlayAsLivePhoto = (videoTrack != nil) && (videoID != nil) && hasStillTimeTrack
        }

        let headline: String
        let advice: String

        if videoTrack == nil {
            headline = "视频文件无效"
            advice = "请选择包含有效视频轨的 MOV 文件重新检测。"
        } else if let vID = videoID, let sID = stillID, vID != sID {
            headline = "标识符不一致"
            advice = "封面图与配对视频的 content.identifier 不匹配，请重新生成配对文件以统一标识符。"
        } else if videoID == nil && (still == nil || stillID == nil) {
            headline = "缺少实况标识符"
            advice = "当前文件缺少 com.apple.quicktime.content.identifier 与实况元数据，属于普通媒体文件，可通过转换功能重建实况结构。"
        } else if videoID == nil {
            headline = "视频缺少标识符"
            advice = "视频未写入 com.apple.quicktime.content.identifier，建议重新构建配对 MOV 文件。"
        } else if still != nil && stillID == nil {
            headline = "封面图缺少标识符"
            advice = "静态封面图未写入配对标识符，请重新导出带标识符的 HEIC 或 JPEG 封面。"
        } else if !hasStillTimeTrack {
            headline = "缺少关键帧时间轨"
            advice = "视频缺少 mebx（still-image-time）元数据轨，无法作为实况照片导入相册，请重新生成 MOV。"
        } else if canPlayAsLivePhoto && issues.isEmpty {
            headline = "配对正确"
            advice = still != nil
                ? "封面图与配对视频元数据完整且标识符一致，可直接保存到系统相册作为实况照片。"
                : "视频包含完整的实况标识符与关键帧时间轨，搭配同标识符封面图即可保存为实况照片。"
        } else {
            headline = "配对正确（存在兼容性提示）"
            advice = "核心实况元数据完整，可正常识别为实况照片；若需跨平台分享，建议将视频时长控制在 3 秒左右。"
        }

        return LivePhotoDiagnostics(
            hasIdentifier: hasIdentifier,
            identifierMatch: identifierMatch,
            identifier: videoID ?? stillID,
            hasStillImageTimeTrack: hasStillTimeTrack,
            stillTime: resolvedStillTime,
            duration: duration,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            stillPixelSize: stillPixelSize,
            videoPixelSize: videoPixelSize,
            issues: issues,
            headline: headline,
            advice: advice,
            canPlayAsLivePhoto: canPlayAsLivePhoto
        )
    }

    private static func findStillImageTimeTrack(in asset: AVAsset) -> AVAssetTrack? {
        for track in asset.tracks(withMediaType: .metadata) {
            for rawDesc in track.formatDescriptions {
                let desc = rawDesc as! CMFormatDescription
                if let identifiers = CMMetadataFormatDescriptionGetIdentifiers(desc) as? [String],
                   identifiers.contains(LivePhotoMetadataHelper.stillImageTimeSpecIdentifier) {
                    return track
                }
            }
        }
        return nil
    }
}

// MARK: - 实况照片写入系统相册

enum LivePhotoSaver {
    static func save(still: URL, video: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: still.path), fm.fileExists(atPath: video.path) else {
            DispatchQueue.main.async {
                completion(.failure(LivePhotoError.invalidSource))
            }
            return
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion(.failure(LivePhotoError.photoLibraryDenied))
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let photoOptions = PHAssetResourceCreationOptions()
                photoOptions.shouldMoveFile = false
                request.addResource(with: .photo, fileURL: still, options: photoOptions)

                let videoOptions = PHAssetResourceCreationOptions()
                videoOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: video, options: videoOptions)
            }, completionHandler: { success, error in
                DispatchQueue.main.async {
                    if success {
                        completion(.success(()))
                    } else {
                        let message = error?.localizedDescription ?? "未知相册保存错误"
                        completion(.failure(LivePhotoError.saveFailed(message)))
                    }
                }
            })
        }
    }
}