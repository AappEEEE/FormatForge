import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import AVFoundation

// MARK: - 锁屏壁纸机型尺寸预设

enum WallpaperPreset: String, Codable, CaseIterable, Identifiable {
    case iPhone16ProMax
    case iPhone16Pro
    case iPhone15
    case iPhonePlus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iPhone16ProMax:
            return "iPhone 16 Pro Max"
        case .iPhone16Pro:
            return "iPhone 16 Pro"
        case .iPhone15:
            return "iPhone 15 · 16"
        case .iPhonePlus:
            return "Plus 机型"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .iPhone16ProMax:
            return CGSize(width: 1320, height: 2868)
        case .iPhone16Pro:
            return CGSize(width: 1206, height: 2622)
        case .iPhone15:
            return CGSize(width: 1179, height: 2556)
        case .iPhonePlus:
            return CGSize(width: 1290, height: 2796)
        }
    }
}

// MARK: - 壁纸画面适配模式

enum WallpaperFit: String, Codable, CaseIterable, Identifiable {
    case fill
    case fit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fill:
            return "铺满裁切"
        case .fit:
            return "完整留边"
        }
    }
}

// MARK: - 锁屏实况壁纸渲染器

final class LivePhotoWallpaperRenderer: JobCancellable {
    private let input: URL
    private let outputVideo: URL
    private let outputStill: URL
    private let preset: WallpaperPreset
    private let fit: WallpaperFit
    private let trimRange: CMTimeRange?
    private let stillFormat: StillFormat
    private let stillQuality: Double

    private let lock = NSLock()
    private var isStarted = false
    private var isCancelled = false
    private var finished = false
    private var highestProgress: Double = 0
    private var activeReader: AVAssetReader?
    private var activeWriter: AVAssetWriter?
    private var fallbackStillURL: URL?
    private var progressHandler: ((Double) -> Void)?
    private var completionHandler: ((Result<Void, Error>) -> Void)?

    init(
        input: URL,
        outputVideo: URL,
        outputStill: URL,
        preset: WallpaperPreset,
        fit: WallpaperFit,
        trimRange: CMTimeRange?,
        stillFormat: StillFormat,
        stillQuality: Double
    ) {
        self.input = input
        self.outputVideo = outputVideo
        self.outputStill = outputStill
        self.preset = preset
        self.fit = fit
        self.trimRange = trimRange
        self.stillFormat = stillFormat
        self.stillQuality = stillQuality
    }

    // MARK: 任务启动与取消

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true

        if isCancelled {
            finished = true
            lock.unlock()
            removeOutputFiles()
            DispatchQueue.main.async {
                completion(.failure(LivePhotoError.cancelled))
            }
            return
        }

        self.progressHandler = progress
        self.completionHandler = completion
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.executeRender()
        }
    }

    func cancel() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        isCancelled = true
        let started = isStarted
        if started {
            finished = true
        }
        let reader = activeReader
        let writer = activeWriter
        activeReader = nil
        activeWriter = nil
        let completion = completionHandler
        completionHandler = nil
        progressHandler = nil
        lock.unlock()

        reader?.cancelReading()
        writer?.cancelWriting()
        removeOutputFiles()

        if started, let completion = completion {
            DispatchQueue.main.async {
                completion(.failure(LivePhotoError.cancelled))
            }
        }
    }

    // MARK: 核心渲染管线

    private func executeRender() {
        guard !checkCancelled() else { return }

        guard FileManager.default.fileExists(atPath: input.path) else {
            fail(LivePhotoError.invalidSource)
            return
        }

        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            fail(LivePhotoError.noVideoTrack)
            return
        }

        let assetDurationSeconds = CMTimeGetSeconds(asset.duration)
        guard assetDurationSeconds.isFinite && assetDurationSeconds > 0 else {
            fail(LivePhotoError.invalidSource)
            return
        }

        // 解析裁剪时间区间并校验最小时长
        let effectiveRange: CMTimeRange
        if let trim = trimRange {
            guard trim.isValid && !trim.isIndefinite else {
                fail(LivePhotoError.invalidSource)
                return
            }
            let clampedStart = max(CMTime.zero, trim.start)
            guard CMTimeCompare(clampedStart, asset.duration) < 0 else {
                fail(LivePhotoError.invalidSource)
                return
            }
            let maxAvailable = CMTimeSubtract(asset.duration, clampedStart)
            let desiredDuration = (trim.duration.isValid && !trim.duration.isIndefinite) ? trim.duration : maxAvailable
            let clampedDuration = min(desiredDuration, maxAvailable)
            effectiveRange = CMTimeRange(start: clampedStart, duration: clampedDuration)
        } else {
            effectiveRange = CMTimeRange(start: .zero, duration: asset.duration)
        }

        let effectiveDurationSeconds = CMTimeGetSeconds(effectiveRange.duration)
        guard effectiveDurationSeconds.isFinite && effectiveDurationSeconds >= 0.5 else {
            fail(LivePhotoError.buildFailed("素材太短，无法当壁纸"))
            return
        }

        let identifier = UUID().uuidString
        let targetSize = preset.pixelSize
        let preferredTransform = videoTrack.preferredTransform

        // 1. 提取精确首帧图像，确保静帧与视频首帧画面完全一致
        let stillResult = extractFirstFrameImage(
            from: asset,
            at: effectiveRange.start
        )

        guard !checkCancelled() else { return }

        // 2. 渲染并编码竖屏目标尺寸的配对 MOV（0.0 ~ 0.85 进度）
        let firstVideoFrameFallback: CGImage?
        switch encodeWallpaperMOV(
            asset: asset,
            videoTrack: videoTrack,
            timeRange: effectiveRange,
            targetSize: targetSize,
            preferredTransform: preferredTransform,
            identifier: identifier,
            needsFallbackFirstFrame: (stillResult == nil)
        ) {
        case .success(let capturedFirstFrame):
            firstVideoFrameFallback = capturedFirstFrame
        case .failure(let error):
            if !checkCancelled() {
                fail(error)
            }
            return
        }

        guard !checkCancelled() else { return }

        // 3. 按同一 fill/fit 规则绘制并写入静帧文件（0.85 -> 1.0 进度）
        let baseStillCGImage: CGImage
        let stillNeedsTrackTransform: Bool
        if let extracted = stillResult {
            baseStillCGImage = extracted
            stillNeedsTrackTransform = false
        } else if let fallbackFrame = firstVideoFrameFallback {
            baseStillCGImage = fallbackFrame
            stillNeedsTrackTransform = true
        } else {
            fail(LivePhotoError.noStillFrame)
            return
        }

        do {
            try renderAndWriteStillImage(
                sourceImage: baseStillCGImage,
                applyTransform: stillNeedsTrackTransform ? preferredTransform : .identity,
                targetSize: targetSize,
                identifier: identifier
            )
        } catch {
            if !checkCancelled() {
                fail(error)
            }
            return
        }

        guard !checkCancelled() else { return }
        succeed()
    }

    // MARK: 提取首帧静图

    private func extractFirstFrameImage(from asset: AVAsset, at startTime: CMTime) -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try? generator.copyCGImage(at: startTime, actualTime: nil)
    }

    private func renderAndWriteStillImage(
        sourceImage: CGImage,
        applyTransform: CGAffineTransform,
        targetSize: CGSize,
        identifier: String
    ) throws {
        guard !checkCancelled() else { throw LivePhotoError.cancelled }

        let targetWidth = Int(targetSize.width)
        let targetHeight = Int(targetSize.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw LivePhotoError.buildFailed("无法创建静态封面图渲染上下文")
        }

        Self.draw(
            cgImage: sourceImage,
            into: context,
            targetSize: targetSize,
            preferredTransform: applyTransform,
            fit: fit
        )

        guard let renderedStill = context.makeImage() else {
            throw LivePhotoError.noStillFrame
        }

        guard !checkCancelled() else { throw LivePhotoError.cancelled }

        let directory = outputStill.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeFileIfExists(outputStill)

        let quality = min(max(stillQuality, 0.05), 1.0)
        let supportedTypes = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        let wantsHEIC = (stillFormat == .heic)
        let isHEICSupported = supportedTypes.contains(UTType.heic.identifier)

        let effectiveUTType: UTType
        let primaryOutputURL: URL
        let secondaryMirrorURL: URL?

        if wantsHEIC && !isHEICSupported {
            // 系统不支持 HEIC 编码时自动回退 JPEG 并输出 .jpg 文件
            effectiveUTType = .jpeg
            let jpgURL = outputStill.deletingPathExtension().appendingPathExtension("jpg")
            removeFileIfExists(jpgURL)
            if jpgURL != outputStill {
                registerFallbackStillURL(jpgURL)
                primaryOutputURL = jpgURL
                secondaryMirrorURL = outputStill
            } else {
                primaryOutputURL = outputStill
                secondaryMirrorURL = nil
            }
        } else {
            effectiveUTType = stillFormat.utType
            primaryOutputURL = outputStill
            secondaryMirrorURL = nil
        }

        let imageMetadata = Self.makeStillImageMetadata(identifier: identifier)
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyMakerAppleDictionary: [
                "17": identifier
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: identifier
            ],
            kCGImagePropertyIPTCDictionary: [
                "com.apple.quicktime.content.identifier": identifier
            ]
        ]

        try writeCGImage(
            renderedStill,
            to: primaryOutputURL,
            utType: effectiveUTType,
            metadata: imageMetadata,
            properties: properties
        )

        if let mirrorURL = secondaryMirrorURL {
            try? FileManager.default.copyItem(at: primaryOutputURL, to: mirrorURL)
        }
    }

    private func writeCGImage(
        _ image: CGImage,
        to url: URL,
        utType: UTType,
        metadata: CGImageMetadata,
        properties: [CFString: Any]
    ) throws {
        let typeID = utType.identifier as CFString
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, typeID, 1, nil) {
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, properties as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return
            }
        }

        removeFileIfExists(url)
        guard let fallbackDestination = CGImageDestinationCreateWithURL(url as CFURL, typeID, 1, nil) else {
            throw LivePhotoError.buildFailed("无法创建壁纸静帧输出文件")
        }
        CGImageDestinationAddImage(fallbackDestination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(fallbackDestination) else {
            throw LivePhotoError.buildFailed("写入壁纸静帧文件失败")
        }
    }

    // MARK: 配对 MOV 编码

    private func encodeWallpaperMOV(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        timeRange: CMTimeRange,
        targetSize: CGSize,
        preferredTransform: CGAffineTransform,
        identifier: String,
        needsFallbackFirstFrame: Bool
    ) -> Result<CGImage?, Error> {
        let directory = outputVideo.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeFileIfExists(outputVideo)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return .failure(LivePhotoError.buildFailed("初始化视频读取器失败：\(error.localizedDescription)"))
        }
        reader.timeRange = timeRange

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputVideo, fileType: .mov)
        } catch {
            return .failure(LivePhotoError.buildFailed("初始化壁纸 MOV 写入器失败：\(error.localizedDescription)"))
        }

        lock.lock()
        if isCancelled {
            lock.unlock()
            return .failure(LivePhotoError.cancelled)
        }
        self.activeReader = reader
        self.activeWriter = writer
        lock.unlock()

        // 写入实况照片资产级标识符
        let contentIDItem = Self.makeContentIdentifierItem(identifier: identifier)
        writer.metadata = [contentIDItem]

        let targetWidth = Int(targetSize.width)
        let targetHeight = Int(targetSize.height)

        // 配置解码器输出 32BGRA
        let readerOutputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerOutputSettings)
        videoReaderOutput.alwaysCopiesSampleData = false

        // 配置 H.264 编码器（9 Mbps / 30 fps / MaxKeyFrameInterval 15 / High Auto Level）
        let compressionProperties: [String: Any] = [
            AVVideoAverageBitRateKey: 9_000_000,
            AVVideoExpectedSourceFrameRateKey: 30,
            AVVideoMaxKeyFrameIntervalKey: 15,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
        ]
        let videoWriterSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: targetWidth,
            AVVideoHeightKey: targetHeight,
            AVVideoCompressionPropertiesKey: compressionProperties
        ]

        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriterSettings)
        videoWriterInput.expectsMediaDataInRealTime = false
        videoWriterInput.metadata = [contentIDItem]

        let sourceBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: targetWidth,
            kCVPixelBufferHeightKey as String: targetHeight,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoWriterInput,
            sourcePixelBufferAttributes: sourceBufferAttributes
        )

        guard reader.canAdd(videoReaderOutput), writer.canAdd(videoWriterInput) else {
            return .failure(LivePhotoError.buildFailed("无法配置壁纸视频读写管线"))
        }
        reader.add(videoReaderOutput)
        writer.add(videoWriterInput)

        // 添加 mebx 关键帧时间元数据轨，确保相册识别为实况壁纸
        let metadataWriterInput: AVAssetWriterInput?
        let metadataAdaptor: AVAssetWriterInputMetadataAdaptor?
        if let mebxDesc = try? Self.makeStillImageTimeFormatDescription() {
            let metaInput = AVAssetWriterInput(
                mediaType: .metadata,
                outputSettings: nil,
                sourceFormatHint: mebxDesc
            )
            metaInput.expectsMediaDataInRealTime = false
            if writer.canAdd(metaInput) {
                writer.add(metaInput)
                metadataWriterInput = metaInput
                metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metaInput)
            } else {
                metadataWriterInput = nil
                metadataAdaptor = nil
            }
        } else {
            metadataWriterInput = nil
            metadataAdaptor = nil
        }

        guard reader.startReading() else {
            return .failure(LivePhotoError.buildFailed(reader.error?.localizedDescription ?? "读取源视频失败"))
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            return .failure(LivePhotoError.buildFailed(writer.error?.localizedDescription ?? "启动视频写入失败"))
        }

        guard let firstSample = videoReaderOutput.copyNextSampleBuffer() else {
            reader.cancelReading()
            writer.cancelWriting()
            return .failure(LivePhotoError.noVideoTrack)
        }

        let firstPTS = CMSampleBufferGetPresentationTimeStamp(firstSample)
        writer.startSession(atSourceTime: firstPTS)

        // 写入实况关键帧时间标记（落在首帧时刻）
        if let metaInput = metadataWriterInput, let metaAdaptor = metadataAdaptor {
            let stillGroup = Self.makeStillImageTimeGroup(at: firstPTS)
            metaAdaptor.append(stillGroup)
            metaInput.markAsFinished()
        }

        // 首帧作为关键帧立即渲染并写入适配器
        var capturedFirstRawImage: CGImage?
        if let firstSourcePB = CMSampleBufferGetImageBuffer(firstSample),
           let firstRawCGImage = Self.makeCGImage(from: firstSourcePB) {
            if needsFallbackFirstFrame {
                capturedFirstRawImage = firstRawCGImage
            }
            if let firstTargetPB = Self.createTargetPixelBuffer(
                from: pixelBufferAdaptor.pixelBufferPool,
                width: targetWidth,
                height: targetHeight
            ) {
                Self.renderFrame(
                    cgImage: firstRawCGImage,
                    into: firstTargetPB,
                    targetSize: targetSize,
                    preferredTransform: preferredTransform,
                    fit: fit
                )
                pixelBufferAdaptor.append(firstTargetPB, withPresentationTime: firstPTS)
            }
        }

        let effectiveDurationSeconds = max(0.5, CMTimeGetSeconds(timeRange.duration))
        let nominalFPS = Double(videoTrack.nominalFrameRate > 0 ? videoTrack.nominalFrameRate : 30)
        let estimatedTotalFrames = max(1, Int((effectiveDurationSeconds * nominalFPS).rounded()))
        var writtenFrames = 1
        reportProgress(min(0.85, (Double(writtenFrames) / Double(estimatedTotalFrames)) * 0.85))

        // 泵送剩余视频帧
        let encodeQueue = DispatchQueue(label: "com.formatforge.wallpaper.encode", qos: .userInitiated)
        let group = DispatchGroup()
        var appendFailedError: Error?

        group.enter()
        videoWriterInput.requestMediaDataWhenReady(on: encodeQueue) { [weak self] in
            guard let self = self else {
                videoWriterInput.markAsFinished()
                group.leave()
                return
            }

            while videoWriterInput.isReadyForMoreMediaData {
                if self.checkCancelled() {
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                guard let sampleBuffer = videoReaderOutput.copyNextSampleBuffer() else {
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard let sourcePB = CMSampleBufferGetImageBuffer(sampleBuffer),
                      let rawCGImage = Self.makeCGImage(from: sourcePB) else {
                    continue
                }

                guard let targetPB = Self.createTargetPixelBuffer(
                    from: pixelBufferAdaptor.pixelBufferPool,
                    width: targetWidth,
                    height: targetHeight
                ) else {
                    appendFailedError = LivePhotoError.buildFailed("无法从缓冲池分配目标像素缓冲区")
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                Self.renderFrame(
                    cgImage: rawCGImage,
                    into: targetPB,
                    targetSize: targetSize,
                    preferredTransform: preferredTransform,
                    fit: self.fit
                )

                if !pixelBufferAdaptor.append(targetPB, withPresentationTime: pts) {
                    appendFailedError = LivePhotoError.buildFailed(
                        writer.error?.localizedDescription ?? "写入编码视频帧失败"
                    )
                    videoWriterInput.markAsFinished()
                    group.leave()
                    return
                }

                writtenFrames += 1
                let ratio = min(1.0, Double(writtenFrames) / Double(max(estimatedTotalFrames, writtenFrames)))
                self.reportProgress(ratio * 0.85)
            }
        }

        group.wait()

        if checkCancelled() {
            reader.cancelReading()
            writer.cancelWriting()
            return .failure(LivePhotoError.cancelled)
        }

        if let frameError = appendFailedError {
            reader.cancelReading()
            writer.cancelWriting()
            return .failure(frameError)
        }

        if reader.status == .failed {
            writer.cancelWriting()
            return .failure(LivePhotoError.buildFailed(reader.error?.localizedDescription ?? "解码源视频流异常"))
        }

        let finishSemaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finishSemaphore.signal()
        }
        finishSemaphore.wait()

        if checkCancelled() {
            return .failure(LivePhotoError.cancelled)
        }

        if writer.status == .completed {
            reportProgress(0.85)
            return .success(capturedFirstRawImage)
        } else {
            return .failure(LivePhotoError.buildFailed(writer.error?.localizedDescription ?? "封装壁纸 MOV 文件失败"))
        }
    }

    // MARK: Core Graphics 像素渲染与坐标系变换

    private static func createTargetPixelBuffer(
        from pool: CVPixelBufferPool?,
        width: Int,
        height: Int
    ) -> CVPixelBuffer? {
        if let pool = pool {
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            if status == kCVReturnSuccess, let buffer = pixelBuffer {
                return buffer
            }
        }

        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        var fallbackBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &fallbackBuffer
        )
        return status == kCVReturnSuccess ? fallbackBuffer : nil
    }

    private static func makeCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let byteCount = bytesPerRow * height
        guard byteCount > 0 else { return nil }

        let copiedData = Data(bytes: baseAddress, count: byteCount)
        guard let provider = CGDataProvider(data: copiedData as CFData) else {
            return nil
        }

        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )

        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func renderFrame(
        cgImage: CGImage,
        into targetPixelBuffer: CVPixelBuffer,
        targetSize: CGSize,
        preferredTransform: CGAffineTransform,
        fit: WallpaperFit
    ) {
        CVPixelBufferLockBaseAddress(targetPixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(targetPixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(targetPixelBuffer) else {
            return
        }

        let width = CVPixelBufferGetWidth(targetPixelBuffer)
        let height = CVPixelBufferGetHeight(targetPixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(targetPixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            return
        }

        draw(
            cgImage: cgImage,
            into: context,
            targetSize: targetSize,
            preferredTransform: preferredTransform,
            fit: fit
        )
    }

    /// 将源图像按 preferredTransform 矫正方向，并以 fill（铺满裁切）或 fit（完整留边填黑）绘制到目标画布
    private static func draw(
        cgImage: CGImage,
        into context: CGContext,
        targetSize: CGSize,
        preferredTransform: CGAffineTransform,
        fit: WallpaperFit
    ) {
        let targetW = targetSize.width
        let targetH = targetSize.height
        let canvasRect = CGRect(x: 0, y: 0, width: targetW, height: targetH)

        // 先填充纯黑底色（fit 模式下自动形成四周黑边）
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(canvasRect)

        context.saveGState()
        context.interpolationQuality = .high
        context.clip(to: canvasRect)

        // 切换至与 AVFoundation 一致的左上角原点坐标系
        context.translateBy(x: 0, y: targetH)
        context.scaleBy(x: 1, y: -1)

        let rawW = CGFloat(cgImage.width)
        let rawH = CGFloat(cgImage.height)
        let rawRect = CGRect(x: 0, y: 0, width: rawW, height: rawH)
        let orientedRect = rawRect.applying(preferredTransform)
        let srcW = max(1, abs(orientedRect.width))
        let srcH = max(1, abs(orientedRect.height))

        let scaleX = targetW / srcW
        let scaleY = targetH / srcH
        let scale: CGFloat
        switch fit {
        case .fill:
            scale = max(scaleX, scaleY)
        case .fit:
            scale = min(scaleX, scaleY)
        }

        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawX = (targetW - drawW) * 0.5
        let drawY = (targetH - drawH) * 0.5

        context.translateBy(x: drawX, y: drawY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -orientedRect.minX, y: -orientedRect.minY)
        context.concatenate(preferredTransform)

        // 局部翻转 Y 轴以正向绘制 CGImage
        context.translateBy(x: 0, y: rawH)
        context.scaleBy(x: 1, y: -1)
        context.draw(cgImage, in: rawRect)

        context.restoreGState()
    }

    // MARK: 实况元数据构造辅助

    private static func makeContentIdentifierItem(identifier: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = "com.apple.quicktime.content.identifier" as (NSCopying & NSObjectProtocol)
        item.value = identifier as (NSCopying & NSObjectProtocol)
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func makeStillImageTimeFormatDescription() throws -> CMFormatDescription {
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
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
            throw LivePhotoError.buildFailed("无法创建关键帧时间元数据描述")
        }
        return desc
    }

    private static func makeStillImageTimeGroup(at presentationTime: CMTime) -> AVTimedMetadataGroup {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = "com.apple.quicktime.still-image-time" as (NSCopying & NSObjectProtocol)
        item.value = NSNumber(value: 0)
        item.dataType = kCMMetadataBaseDataType_SInt8 as String

        let timeRange = CMTimeRange(
            start: presentationTime,
            duration: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        return AVTimedMetadataGroup(items: [item], timeRange: timeRange)
    }

    private static func makeStillImageMetadata(identifier: String) -> CGImageMetadata {
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(
            metadata,
            "http://ns.apple.com/maker/1.0/" as CFString,
            "apple" as CFString,
            nil
        )
        CGImageMetadataSetValueWithPath(
            metadata,
            nil,
            "apple:17" as CFString,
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

    // MARK: 线程安全状态与文件清理

    private func checkCancelled() -> Bool {
        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        return cancelled
    }

    private func registerFallbackStillURL(_ url: URL) {
        lock.lock()
        fallbackStillURL = url
        lock.unlock()
    }

    private func reportProgress(_ rawValue: Double) {
        lock.lock()
        guard !finished && !isCancelled else {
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

        if let handler = handler {
            DispatchQueue.main.async {
                handler(clamped)
            }
        }
    }

    private func succeed() {
        lock.lock()
        guard !finished && !isCancelled else {
            lock.unlock()
            return
        }
        finished = true
        let needFinalProgress = highestProgress < 1.0
        highestProgress = 1.0
        let pHandler = progressHandler
        let cHandler = completionHandler
        progressHandler = nil
        completionHandler = nil
        lock.unlock()

        DispatchQueue.main.async {
            if needFinalProgress {
                pHandler?(1.0)
            }
            cHandler?(.success(()))
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        guard !finished && !isCancelled else {
            lock.unlock()
            return
        }
        finished = true
        let cHandler = completionHandler
        progressHandler = nil
        completionHandler = nil
        lock.unlock()

        removeOutputFiles()
        DispatchQueue.main.async {
            cHandler?(.failure(error))
        }
    }

    private func removeOutputFiles() {
        lock.lock()
        let extraStill = fallbackStillURL
        lock.unlock()

        removeFileIfExists(outputVideo)
        removeFileIfExists(outputStill)
        if let extraStill = extraStill {
            removeFileIfExists(extraStill)
        }
    }

    private func removeFileIfExists(_ url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }
}
