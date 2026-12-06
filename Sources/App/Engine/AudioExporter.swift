//
//  AudioExporter.swift
//  FormatForge
//
//  音频导出：
//  - M4A（AAC）：AVAssetReader 解码 → AVAssetWriter 编码，可控制码率/采样率/声道。
//  - WAV / AIFF / CAF（PCM）：先用 AAC 中转统一采样率与声道，再用 AVAudioFile 写无损容器。
//

import Foundation
import AVFoundation

final class AudioExporter {
    private let lock = NSLock()
    private var cancelled = false
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private var exportSession: AVAssetExportSession?

    func cancel() {
        lock.lock()
        cancelled = true
        let currentReader = reader
        let currentWriter = writer
        let currentSession = exportSession
        lock.unlock()
        currentReader?.cancelReading()
        currentWriter?.cancelWriting()
        currentSession?.cancelExport()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func export(input: URL,
                output: URL,
                request: ConversionRequest,
                progress: @escaping (Double) -> Void,
                completion: @escaping (Result<Void, Error>) -> Void) {
        guard request.audioContainer.isNative else {
            completion(.failure(ExportError.failed("原生引擎不支持 \(request.audioContainer.title)，需要 FFmpeg 或 LAME")))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                if request.audioContainer == .m4a {
                    try self.performAAC(input: input, output: output, request: request, progress: progress)
                } else {
                    try self.performPCM(input: input, output: output, request: request, progress: progress)
                }
                DispatchQueue.main.async { progress(1) }
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    // MARK: - AAC

    private func performAAC(input: URL,
                            output: URL,
                            request: ConversionRequest,
                            progress: @escaping (Double) -> Void) throws {
        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = asset.tracks(withMediaType: .audio).first else { throw ExportError.noAudioTrack }

        let duration = CMTimeGetSeconds(asset.duration)
        let range = request.timeRange(duration: duration)
        let sampleRate = Double(request.audioSampleRate)
        let channels = request.audioChannels.channelCount
        let totalSeconds = max(0.05, CMTimeGetSeconds(range.duration))

        if FileManager.default.fileExists(atPath: output.path) {
            try? FileManager.default.removeItem(at: output)
        }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range

        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { throw ExportError.failed("无法读取音频轨道") }
        reader.add(trackOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
        // AVAssetWriter 不会自动带 metadata，源文件的标题/作者/拍摄信息要显式搬过去。
        writer.metadata = MetadataKeeper.portableItems(
            MetadataKeeper.snapshot(of: input, fallbackTitle: input.deletingPathExtension().lastPathComponent),
            allowID3Metadata: false
        )
        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: request.audioBitrate
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw ExportError.failed("无法创建 AAC 编码器") }
        writer.add(audioInput)

        lock.lock()
        self.reader = reader
        self.writer = writer
        lock.unlock()

        defer {
            lock.lock()
            self.reader = nil
            self.writer = nil
            lock.unlock()
        }

        guard reader.startReading() else {
            throw ExportError.failed(reader.error?.localizedDescription ?? "读取失败")
        }
        guard writer.startWriting() else {
            throw ExportError.failed(writer.error?.localizedDescription ?? "写入失败")
        }
        writer.startSession(atSourceTime: range.start)

        var appendedAny = false
        while reader.status == .reading {
            if isCancelled {
                reader.cancelReading()
                writer.cancelWriting()
                throw ExportError.cancelled
            }
            guard audioInput.isReadyForMoreMediaData else {
                usleep(5_000)
                continue
            }
            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else { break }
            if !audioInput.append(sampleBuffer) {
                break
            }
            appendedAny = true
            let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) - CMTimeGetSeconds(range.start)
            let value = min(max(time / totalSeconds, 0), 0.99)
            DispatchQueue.main.async { progress(value) }
        }

        if reader.status == .cancelled || isCancelled {
            writer.cancelWriting()
            throw ExportError.cancelled
        }
        guard appendedAny else {
            writer.cancelWriting()
            throw ExportError.failed("音频帧为空，可能是素材没有声音")
        }

        audioInput.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()

        if writer.status != .completed {
            throw ExportError.failed(writer.error?.localizedDescription ?? "音频写入失败")
        }
    }

    // MARK: - PCM（WAV / AIFF / CAF）

    private func performPCM(input: URL,
                            output: URL,
                            request: ConversionRequest,
                            progress: @escaping (Double) -> Void) throws {
        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard !asset.tracks(withMediaType: .audio).isEmpty else { throw ExportError.noAudioTrack }
        let duration = CMTimeGetSeconds(asset.duration)
        let range = request.timeRange(duration: duration)

        let manager = FileManager.default
        let tempM4A = manager.temporaryDirectory.appendingPathComponent("ff-pcm-\(UUID().uuidString).m4a")
        defer { try? manager.removeItem(at: tempM4A) }

        // 第一步：统一成 320kbps AAC，保证采样率与声道符合选项。
        var normalized = request
        normalized.audioBitrate = 320_000
        normalized.audioContainer = .m4a
        let snapshot = MetadataKeeper.snapshot(of: input, fallbackTitle: input.deletingPathExtension().lastPathComponent)
        try exportM4A(asset: asset, output: tempM4A, request: normalized, range: range, snapshot: snapshot) { value in
            progress(value * 0.7)
        }

        // 第二步：AAC → PCM 容器。
        let source = try AVAudioFile(forReading: tempM4A)
        let format = source.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: request.audioContainer == .aiff,
            AVLinearPCMIsNonInterleaved: false
        ]
        if manager.fileExists(atPath: output.path) {
            try? manager.removeItem(at: output)
        }
        let destination = try AVAudioFile(forWriting: output,
                                          settings: settings,
                                          commonFormat: .pcmFormatFloat32,
                                          interleaved: false)

        let capacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: capacity) else {
            throw ExportError.failed("无法分配音频缓冲")
        }

        let totalFrames = max(1, source.length)
        while true {
            if isCancelled { throw ExportError.cancelled }
            buffer.frameLength = 0
            try source.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try destination.write(from: buffer)
            let value = 0.7 + 0.29 * min(1, Double(source.framePosition) / Double(totalFrames))
            DispatchQueue.main.async { progress(value) }
        }

        // 纯 PCM 容器没有 AVFoundation 的 metadata 通道，只能手写 chunk（WAV 的 LIST/INFO、
        // AIFF 的 NAME/AUTH/ANNO）；CAF 没有通用的文本标签方案，保持裸文件。
        MetadataKeeper.writeSidecarTags(to: output, snapshot: snapshot, container: request.audioContainer)
    }

    /// 把任意带音轨的素材导出为 M4A（内部使用，同步等待）。
    private func exportM4A(asset: AVAsset,
                           output: URL,
                           request: ConversionRequest,
                           range: CMTimeRange,
                           snapshot: MetadataKeeper.Snapshot? = nil,
                           progress: @escaping (Double) -> Void) throws {
        let presets = AVAssetExportSession.exportPresets(compatibleWith: asset)
        var preset = AVAssetExportPresetAppleM4A
        if !presets.contains(preset) {
            if let first = presets.first(where: { $0.contains("M4A") || $0.contains("Audio") }) {
                preset = first
            } else if let any = presets.first {
                preset = any
            }
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ExportError.cannotCreateSession
        }
        if FileManager.default.fileExists(atPath: output.path) {
            try? FileManager.default.removeItem(at: output)
        }
        session.outputURL = output
        session.timeRange = range
        if let snapshot {
            session.metadata = MetadataKeeper.portableItems(snapshot, allowID3Metadata: false)
        }
        if session.supportedFileTypes.contains(.m4a) {
            session.outputFileType = .m4a
        } else if let first = session.supportedFileTypes.first {
            session.outputFileType = first
        } else {
            throw ExportError.incompatibleContainer
        }

        lock.lock()
        self.exportSession = session
        lock.unlock()
        defer {
            lock.lock()
            self.exportSession = nil
            lock.unlock()
        }

        let semaphore = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "formatforge.audio.temp"))
        timer.schedule(deadline: .now() + 0.2, repeating: 0.25)
        timer.setEventHandler {
            let value = Double(session.progress) * 0.7
            DispatchQueue.main.async { progress(value) }
        }
        timer.resume()
        session.exportAsynchronously { semaphore.signal() }
        semaphore.wait()
        timer.cancel()

        if isCancelled || session.status == .cancelled { throw ExportError.cancelled }
        guard session.status == .completed else {
            throw ExportError.failed(session.error?.localizedDescription ?? "音轨提取失败")
        }
    }
}
