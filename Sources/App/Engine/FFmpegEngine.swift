//
//  FFmpegEngine.swift
//  FormatForge
//
//  用 FFmpegKit 处理原生引擎做不到的组合：MKV / WEBM / AVI / TS / FLV 容器、
//  FLAC / ALAC / OGG / Opus / WMA / AC-3 音频，以及 AVFoundation 打不开的源文件。
//  能流拷贝就流拷贝，只有容器装不下时才软编。
//

import Foundation
import AVFoundation
#if canImport(ffmpegkit)
import ffmpegkit
#endif

final class FFmpegEngine: JobCancellable {

    /// 构建里是否真的链上了 FFmpeg（精简构建返回 false）。
    static var isAvailable: Bool {
        #if canImport(ffmpegkit)
        return true
        #else
        return false
        #endif
    }

    private enum Mode {
        case copy
        case reencode
    }

    private let inputURL: URL
    private let outputURL: URL
    private let request: ConversionRequest
    private let durationHint: Double
    /// 只要流拷贝，不做软编（用于「先原生转码再换容器」的第二段）。
    private let copyOnly: Bool
    /// 优先尝试流拷贝，失败后允许自动软编。
    private let preferCopy: Bool

    private let stateLock = NSLock()
    private var cancelled = false

    #if canImport(ffmpegkit)
    private var session: FFmpegSession?
    #endif

    init(input: URL,
         output: URL,
         request: ConversionRequest,
         duration: Double,
         copyOnly: Bool = false,
         preferCopy: Bool = false) {
        self.inputURL = input
        self.outputURL = output
        self.request = request
        self.durationHint = duration
        self.copyOnly = copyOnly
        self.preferCopy = preferCopy
    }

    // MARK: - 取消

    func cancel() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
        #if canImport(ffmpegkit)
        session?.cancel()
        #endif
    }

    private var isCancelled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    // MARK: - 执行

    func run(progress: @escaping (Double) -> Void,
             completion: @escaping (Result<Void, Error>) -> Void) {

        #if canImport(ffmpegkit)
        guard !isCancelled else {
            completion(.failure(ExportError.cancelled))
            return
        }

        let firstMode: Mode = (copyOnly || preferCopy || request.videoPreset == .copy || shouldStreamCopy) ? .copy : .reencode
        execute(mode: firstMode, progress: progress) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result, self.canRetryWithReencode(after: firstMode, error: error) {
                // 直通被容器拒绝（例如把 H.264 塞进 AVI/WebM），软编再试一次。
                self.execute(mode: .reencode, progress: progress, completion: completion)
            } else {
                completion(result)
            }
        }
        #else
        completion(.failure(ExportError.failed("当前构建未包含 FFmpeg 引擎")))
        #endif
    }

    private func canRetryWithReencode(after mode: Mode, error: Error) -> Bool {
        guard mode == .copy, !copyOnly else { return false }
        if let exportError = error as? ExportError, case .cancelled = exportError { return false }
        guard request.kind == .video else { return false }
        return true
    }

    /// 音频或「视频只剩音轨」时一律直通，没必要碰视频编码器。
    private var shouldStreamCopy: Bool {
        switch request.kind {
        case .audio: return true
        case .video: return request.videoContainer.supportsStreamCopy
        case .image: return true
        case .gif: return false
        case .livePhoto: return true
        }
    }

    #if canImport(ffmpegkit)

    // MARK: FFmpeg 执行

    private func execute(mode: Mode,
                         progress: @escaping (Double) -> Void,
                         completion: @escaping (Result<Void, Error>) -> Void) {

        let arguments = buildArguments(mode: mode)
        let expected = max(durationHint, 0.1)
        var lastReported = -1.0
        let reportLock = NSLock()

        let session = FFmpegKit.executeWithArgumentsAsync(
            arguments,
            withCompleteCallback: { [weak self] finished in
                guard self != nil else { return }
                let code = finished.getReturnCode()
                if let code, code.isValueSuccess() {
                    DispatchQueue.main.async { progress(1) }
                    completion(.success(()))
                } else if let code, code.isValueCancel() {
                    completion(.failure(ExportError.cancelled))
                } else {
                    completion(.failure(ExportError.failed(Self.tail(of: finished.getAllLogsAsString()))))
                }
            },
            withLogCallback: nil,
            withStatisticsCallback: { statistics in
                let seconds = statistics.getTime()
                guard seconds > 0, expected > 0 else { return }
                let value = min(0.99, max(0.01, seconds / expected))
                reportLock.lock()
                let shouldReport = value - lastReported >= 0.01
                if shouldReport { lastReported = value }
                reportLock.unlock()
                if shouldReport {
                    DispatchQueue.main.async { progress(value) }
                }
            }
        )
        self.session = session
    }

    private static func tail(of log: String, limit: Int = 500) -> String {
        let cleaned = log
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(6)
            .joined(separator: " / ")
        guard cleaned.count > limit else {
            return cleaned.isEmpty ? "FFmpeg 执行失败" : cleaned
        }
        return String(cleaned.suffix(limit))
    }

    // MARK: 参数拼装

    private func buildArguments(mode: Mode) -> [String] {
        var args = ["-hide_banner", "-nostdin", "-y"]

        if request.hasTrim {
            let start = max(0, request.trimStart)
            args += ["-ss", String(format: "%.3f", start)]
            if let end = request.trimEnd, end > start {
                args += ["-t", String(format: "%.3f", end - start)]
            }
        }
        args += ["-i", inputURL.path]

        // 元数据原样搬运（GPS、拍摄设备、创建时间、封面、语言标签）。
        // 章节单独一层：只有 mp4/mov/mkv 这类支持章节的容器才写，避免 flv/avi 写头失败。
        args += ["-map_metadata", "0"]

        switch request.kind {
        case .video: appendVideoArguments(&args, mode: mode)
        case .audio: appendAudioArguments(&args)
        case .image: appendAudioArguments(&args)
        case .gif: appendGIFArguments(&args)
        case .livePhoto: appendVideoArguments(&args, mode: mode)
        }

        args.append(outputURL.path)
        return args
    }

    private func appendVideoArguments(_ args: inout [String], mode: Mode) {
        args += ["-map", "0:v:0"]
        if request.removeAudio {
            args += ["-an"]
        } else {
            args += ["-map", "0:a:0?", "-c:a", mode == .copy ? "copy" : "aac"]
        }

        if mode == .copy {
            args += ["-c:v", "copy"]
        } else {
            if let limit = request.videoPreset.maxDimension {
                let side = Int(limit)
                args += ["-vf", "scale='min(\(side),iw)':'min(\(side),ih)':force_original_aspect_ratio=decrease"]
            }
            args += ["-c:v", "mpeg4", "-q:v", "4"]
            if !request.removeAudio {
                args += ["-b:a", "\(request.audioBitrate)"]
            }
        }

        switch request.videoContainer {
        case .mp4, .m4v:
            args += ["-map_chapters", "0", "-movflags", "+faststart+use_metadata_tags", "-f", "mp4"]
        case .mov:
            args += ["-map_chapters", "0", "-movflags", "+faststart+use_metadata_tags", "-f", "mov"]
        case .mkv:
            args += ["-map_chapters", "0", "-f", "matroska"]
        case .ts:
            args += ["-f", "mpegts"]
        case .flv:
            args += ["-f", "flv"]
        case .avi:
            args += ["-f", "avi"]
        case .webm:
            args += ["-f", "webm"]
        }
    }

    private func appendAudioArguments(_ args: inout [String]) {
        args += ["-vn"]

        switch request.audioContainer {
        case .m4a:
            args += ["-c:a", "aac", "-f", "mp4"]
        case .mp3:
            // ID3v2.3 + UTF-16 文本，中文标签在 iOS / 车机 / Windows 上都能读。
            args += ["-c:a", "libmp3lame", "-id3v2_version", "3", "-write_id3v1", "0", "-f", "mp3"]
        case .wav:
            args += ["-c:a", "pcm_s16le", "-f", "wav"]
        case .aiff:
            args += ["-c:a", "pcm_s16be", "-f", "aiff"]
        case .caf:
            args += ["-c:a", "pcm_s16le", "-f", "caf"]
        case .flac:
            args += ["-c:a", "flac", "-f", "flac"]
        case .alac:
            args += ["-c:a", "alac", "-f", "ipod"]
        case .ogg:
            args += ["-c:a", "vorbis", "-strict", "-2", "-f", "ogg"]
        case .opus:
            args += ["-c:a", "opus", "-strict", "-2", "-f", "opus"]
        case .ac3:
            args += ["-c:a", "ac3", "-f", "ac3"]
        case .wma:
            args += ["-c:a", "wmav2", "-f", "asf"]
        }

        args += ["-b:a", "\(request.audioBitrate)"]
        args += ["-ar", "\(request.audioSampleRate)"]
        args += ["-ac", "\(request.audioChannels.channelCount)"]
    }

    private func appendGIFArguments(_ args: inout [String]) {
        // 兜底：原生 GIF 路径不可用时的简单实现。
        let fps = max(1, request.gifFPS)
        let width = max(64, request.gifWidth)
        args += [
            "-vf", "fps=\(fps),scale=\(width):-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse",
            "-loop", "0"
        ]
        if request.hasTrim && request.trimEnd == nil {
            args += ["-t", String(format: "%.3f", max(0.1, durationHint - request.trimStart))]
        }
        args += ["-f", "gif"]
    }

    #endif
}
