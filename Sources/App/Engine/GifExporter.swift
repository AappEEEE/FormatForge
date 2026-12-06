//
//  GifExporter.swift
//  FormatForge
//
//  视频 → GIF（AVAssetImageGenerator + ImageIO）
//  GIF → MP4（ImageIO 读取帧 + AVAssetWriter 写入）
//

import Foundation
import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

final class GifExporter {
    private let lock = NSLock()
    private var cancelled = false
    private var generator: AVAssetImageGenerator?
    private var writer: AVAssetWriter?

    func cancel() {
        lock.lock()
        cancelled = true
        let currentGenerator = generator
        let currentWriter = writer
        lock.unlock()
        currentGenerator?.cancelAllCGImageGeneration()
        currentWriter?.cancelWriting()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    // MARK: - 视频 → GIF

    func exportGIF(input: URL,
                   output: URL,
                   request: ConversionRequest,
                   progress: @escaping (Double) -> Void,
                   completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.makeGIF(input: input, output: output, request: request, progress: progress)
                DispatchQueue.main.async { progress(1) }
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func makeGIF(input: URL,
                         output: URL,
                         request: ConversionRequest,
                         progress: @escaping (Double) -> Void) throws {
        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard !asset.tracks(withMediaType: .video).isEmpty else { throw ExportError.noVideoTrack }
        let duration = CMTimeGetSeconds(asset.duration)
        let range = request.timeRange(duration: duration)
        let clipSeconds = max(0.1, CMTimeGetSeconds(range.duration))

        let maxFrames = 300
        let wantedFPS = max(1, min(request.gifFPS, 24))
        let frameCount = max(2, min(maxFrames, Int(clipSeconds * Double(wantedFPS))))
        let interval = clipSeconds / Double(frameCount)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let width = CGFloat(max(120, min(request.gifWidth, 1080)))
        generator.maximumSize = CGSize(width: width, height: width)
        generator.requestedTimeToleranceBefore = CMTime(seconds: max(0.02, interval * 0.4), preferredTimescale: 900)
        generator.requestedTimeToleranceAfter = CMTime(seconds: max(0.02, interval * 0.4), preferredTimescale: 900)

        lock.lock()
        self.generator = generator
        lock.unlock()
        defer {
            lock.lock()
            self.generator = nil
            lock.unlock()
        }

        let manager = FileManager.default
        if manager.fileExists(atPath: output.path) {
            try? manager.removeItem(at: output)
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL,
                                                                UTType.gif.identifier as CFString,
                                                                frameCount,
                                                                nil) else {
            throw ExportError.failed("无法创建 GIF 文件")
        }
        let loopProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, loopProperties as CFDictionary)

        let frameProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: interval,
                kCGImagePropertyGIFUnclampedDelayTime as String: interval
            ]
        ]

        var added = 0
        for index in 0..<frameCount {
            if isCancelled {
                try? manager.removeItem(at: output)
                throw ExportError.cancelled
            }
            let seconds = CMTimeGetSeconds(range.start) + Double(index) * interval + interval * 0.5
            let time = CMTime(seconds: seconds, preferredTimescale: 900)
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                CGImageDestinationAddImage(destination, image, frameProperties as CFDictionary)
                added += 1
            }
            let value = Double(index + 1) / Double(frameCount) * 0.98
            DispatchQueue.main.async { progress(value) }
        }

        guard added > 0 else { throw ExportError.failed("没有取到任何画面帧") }
        guard CGImageDestinationFinalize(destination) else {
            try? manager.removeItem(at: output)
            throw ExportError.failed("GIF 写入失败")
        }
    }

    // MARK: - GIF → MP4

    func exportMovieFromGIF(input: URL,
                            output: URL,
                            request: ConversionRequest,
                            progress: @escaping (Double) -> Void,
                            completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.makeMovie(input: input, output: output, request: request, progress: progress)
                DispatchQueue.main.async { progress(1) }
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func makeMovie(input: URL,
                           output: URL,
                           request: ConversionRequest,
                           progress: @escaping (Double) -> Void) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else {
            throw ExportError.failed("无法读取 GIF")
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw ExportError.failed("GIF 里没有画面") }

        var frames: [(image: CGImage, delay: Double)] = []
        frames.reserveCapacity(count)
        var firstSize = CGSize.zero

        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            if firstSize == .zero {
                firstSize = CGSize(width: image.width, height: image.height)
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double)
                ?? 0.1
            frames.append((image, max(0.02, min(delay, 1.0))))
        }
        guard !frames.isEmpty, firstSize != .zero else {
            throw ExportError.failed("GIF 里没有可用画面")
        }

        // 输出尺寸：不超过 1080 宽，保持偶数像素（H.264 要求）。
        let maxWidth = CGFloat(max(160, min(request.gifWidth * 2, 1080)))
        let scale = min(1, maxWidth / max(firstSize.width, firstSize.height))
        var width = Int((firstSize.width * scale).rounded())
        var height = Int((firstSize.height * scale).rounded())
        if width % 2 == 1 { width -= 1 }
        if height % 2 == 1 { height -= 1 }
        width = max(16, width)
        height = max(16, height)

        let manager = FileManager.default
        if manager.fileExists(atPath: output.path) {
            try? manager.removeItem(at: output)
        }
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        // GIF 源文件通常没有可搬的元数据，这里至少带上标题与创建时间，输出不会是一张白纸。
        let snapshot = MetadataKeeper.snapshot(of: input,
                                              fallbackTitle: input.deletingPathExtension().lastPathComponent)
        writer.metadata = MetadataKeeper.portableItems(snapshot, allowID3Metadata: false)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
                                                           sourcePixelBufferAttributes: [
                                                            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                                                            kCVPixelBufferWidthKey as String: width,
                                                            kCVPixelBufferHeightKey as String: height
                                                           ])
        guard writer.canAdd(videoInput) else { throw ExportError.failed("无法创建视频编码器") }
        writer.add(videoInput)

        lock.lock()
        self.writer = writer
        lock.unlock()
        defer {
            lock.lock()
            self.writer = nil
            lock.unlock()
        }

        guard writer.startWriting() else {
            throw ExportError.failed(writer.error?.localizedDescription ?? "视频写入失败")
        }
        writer.startSession(atSourceTime: .zero)

        var presentationTime = CMTime.zero
        let timescale: CMTimeScale = 600
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for (index, frame) in frames.enumerated() {
            if isCancelled {
                writer.cancelWriting()
                throw ExportError.cancelled
            }
            while !videoInput.isReadyForMoreMediaData {
                if isCancelled {
                    writer.cancelWriting()
                    throw ExportError.cancelled
                }
                usleep(3_000)
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pixelBufferOut: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
            guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else { break }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer),
                                       width: width,
                                       height: height,
                                       bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                       space: colorSpace,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                context.setFillColor(UIColor.black.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            if !adaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
                break
            }
            presentationTime = CMTimeAdd(presentationTime,
                                         CMTime(seconds: frame.delay, preferredTimescale: timescale))
            let value = Double(index + 1) / Double(frames.count) * 0.98
            DispatchQueue.main.async { progress(value) }
        }

        videoInput.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()

        if isCancelled { throw ExportError.cancelled }
        guard writer.status == .completed else {
            throw ExportError.failed(writer.error?.localizedDescription ?? "GIF 转视频失败")
        }
    }
}
