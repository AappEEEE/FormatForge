//
//  MP3Encoder.swift
//  FormatForge
//
//  MP3 输出：AVFoundation 没有 MP3 编码器，这里用 LAME 直接编。
//  解码仍然走 AVAssetReader（硬件/系统解码器，快），只把编码环节交给 LAME，
//  因此任意输入（视频里的音轨、FLAC、OGG…只要系统能解）都能转成 MP3。
//

import Foundation
import AVFoundation
#if canImport(lame)
import lame
#endif

final class MP3Encoder: JobCancellable {

    static var isAvailable: Bool {
        #if canImport(lame)
        return true
        #else
        return false
        #endif
    }

    private let inputURL: URL
    private let outputURL: URL
    private let request: ConversionRequest
    private let durationHint: Double

    private let stateLock = NSLock()
    private var cancelled = false

    init(input: URL, output: URL, request: ConversionRequest, duration: Double) {
        self.inputURL = input
        self.outputURL = output
        self.request = request
        self.durationHint = duration
    }

    func cancel() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
    }

    private var isCancelled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    // MARK: - 入口

    func run(progress: @escaping (Double) -> Void,
             completion: @escaping (Result<Void, Error>) -> Void) {
        #if canImport(lame)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            guard !self.isCancelled else {
                DispatchQueue.main.async { completion(.failure(ExportError.cancelled)) }
                return
            }
            do {
                try self.encodeSynchronously(progress: progress)
                if self.isCancelled {
                    try? FileManager.default.removeItem(at: self.outputURL)
                    DispatchQueue.main.async { completion(.failure(ExportError.cancelled)) }
                } else {
                    DispatchQueue.main.async {
                        progress(1)
                        completion(.success(()))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
        #else
        completion(.failure(ExportError.failed("当前构建未包含 LAME 编码器")))
        #endif
    }

    #if canImport(lame)

    // MARK: - 解码 + LAME 编码

    private func encodeSynchronously(progress: @escaping (Double) -> Void) throws {
        let asset = AVURLAsset(url: inputURL)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            throw ExportError.noAudioTrack
        }

        let sampleRate = max(8_000, min(request.audioSampleRate, 48_000))
        let requestedChannels = request.audioChannels.channelCount

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw ExportError.cannotCreateSession
        }

        let assetDuration = asset.duration.seconds
        let range = request.hasTrim
            ? request.timeRange(duration: max(assetDuration, durationHint))
            : CMTimeRange(start: .zero, duration: asset.duration)
        if request.hasTrim {
            reader.timeRange = range
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: requestedChannels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError.cannotCreateSession }
        reader.add(output)
        guard reader.startReading() else { throw ExportError.failed("无法读取音轨") }

        let totalSeconds = max(0.1, request.hasTrim ? range.duration.seconds : assetDuration)
        let totalFrames = totalSeconds * Double(sampleRate)

        try? FileManager.default.removeItem(at: outputURL)
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
            throw ExportError.failed("无法创建输出文件")
        }
        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }

        guard let lame = lame_init() else {
            throw ExportError.failed("LAME 初始化失败")
        }
        defer { lame_close(lame) }

        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, Int32(requestedChannels))
        lame_set_brate(lame, Int32(max(32, request.audioBitrate / 1000)))
        lame_set_quality(lame, 2)
        guard lame_init_params(lame) >= 0 else {
            throw ExportError.failed("LAME 参数无效")
        }

        var mp3Buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var written: Int64 = 0
        var processedFrames: Double = 0

        while reader.status == .reading && !isCancelled {
            guard let sample = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sample) }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }

            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(block,
                                                     atOffset: 0,
                                                     lengthAtOffsetOut: nil,
                                                     totalLengthOut: &length,
                                                     dataPointerOut: &pointer)
            guard status == kCMBlockBufferNoErr, let pointer, length > 0 else { continue }

            let frameCount = length / (2 * requestedChannels)
            guard frameCount > 0 else { continue }

            let produced: Int32 = pointer.withMemoryRebound(to: Int16.self, capacity: frameCount * requestedChannels) { pcm in
                if requestedChannels == 1 {
                    return lame_encode_buffer(lame, pcm, pcm, Int32(frameCount),
                                              &mp3Buffer, Int32(mp3Buffer.count))
                }
                return lame_encode_buffer_interleaved(lame, pcm, Int32(frameCount),
                                                      &mp3Buffer, Int32(mp3Buffer.count))
            }

            if produced > 0 {
                handle.write(Data(bytes: mp3Buffer, count: Int(produced)))
                written += Int64(produced)
            }

            processedFrames += Double(frameCount)
            let value = min(0.99, processedFrames / totalFrames)
            DispatchQueue.main.async { progress(value) }
        }

        let flushed = lame_encode_flush(lame, &mp3Buffer, Int32(mp3Buffer.count))
        if flushed > 0 {
            handle.write(Data(bytes: mp3Buffer, count: Int(flushed)))
            written += Int64(flushed)
        }

        if reader.status == .failed {
            throw ExportError.failed(reader.error?.localizedDescription ?? "读取音轨失败")
        }
        guard written > 0 else {
            throw ExportError.failed("没有写出任何音频数据")
        }

        // MP3 没有 AVFoundation 的 metadata 通道，标签只能写 ID3v2；先关句柄再回写文件头。
        try? handle.close()
        MetadataKeeper.writeID3v2(
            to: outputURL,
            snapshot: MetadataKeeper.snapshot(
                of: inputURL,
                fallbackTitle: inputURL.deletingPathExtension().lastPathComponent
            )
        )
    }

    #endif
}
