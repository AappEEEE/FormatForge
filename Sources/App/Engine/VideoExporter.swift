//
//  VideoExporter.swift
//  FormatForge
//
//  基于 AVAssetExportSession 的视频转码：支持容器切换、清晰度降档、裁剪与去音轨。
//

import Foundation
import AVFoundation

enum ExportError: LocalizedError {
    case noVideoTrack
    case noAudioTrack
    case cannotCreateSession
    case incompatibleContainer
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "素材里没有视频轨道"
        case .noAudioTrack: return "素材里没有音频轨道"
        case .cannotCreateSession: return "无法创建转码会话"
        case .incompatibleContainer: return "目标容器与素材编码不兼容"
        case .cancelled: return "已取消"
        case .failed(let message): return message
        }
    }
}

final class VideoExporter {
    private let lock = NSLock()
    private var session: AVAssetExportSession?
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        let current = session
        lock.unlock()
        current?.cancelExport()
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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.perform(input: input, output: output, request: request, progress: progress)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func perform(input: URL,
                         output: URL,
                         request: ConversionRequest,
                         progress: @escaping (Double) -> Void) throws {
        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videoTracks = asset.tracks(withMediaType: .video)
        guard let firstVideoTrack = videoTracks.first else { throw ExportError.noVideoTrack }

        let duration = CMTimeGetSeconds(asset.duration)
        let range = request.timeRange(duration: duration)

        // 去音轨：用 composition 只保留视频轨。
        var exportAsset: AVAsset = asset
        if request.removeAudio {
            let composition = AVMutableComposition()
            guard let track = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ExportError.cannotCreateSession
            }
            try track.insertTimeRange(range, of: firstVideoTrack, at: .zero)
            track.preferredTransform = firstVideoTrack.preferredTransform
            exportAsset = composition
        }

        var presetName = request.videoPreset.exportPreset
        let compatible = AVAssetExportSession.exportPresets(compatibleWith: exportAsset)
        if !compatible.contains(presetName) {
            if compatible.contains(AVAssetExportPresetHighestQuality) {
                presetName = AVAssetExportPresetHighestQuality
            } else if let first = compatible.first {
                presetName = first
            } else {
                throw ExportError.cannotCreateSession
            }
        }

        guard let session = AVAssetExportSession(asset: exportAsset, presetName: presetName) else {
            throw ExportError.cannotCreateSession
        }

        lock.lock()
        if cancelled {
            lock.unlock()
            throw ExportError.cancelled
        }
        self.session = session
        lock.unlock()

        defer {
            lock.lock()
            self.session = nil
            lock.unlock()
        }

        session.shouldOptimizeForNetworkUse = true
        // 导出会话默认丢弃源 metadata（GPS、拍摄设备、创建时间、标题都会没），要显式回写。
        session.metadata = MetadataKeeper.portableItems(
            MetadataKeeper.snapshot(of: input, fallbackTitle: input.deletingPathExtension().lastPathComponent),
            allowID3Metadata: false
        )
        if !request.removeAudio && request.hasTrim {
            session.timeRange = range
        }

        let preferredType = request.videoContainer.avFileType
        if session.supportedFileTypes.contains(preferredType) {
            session.outputFileType = preferredType
        } else if let fallback = session.supportedFileTypes.first(where: { $0 == .mp4 || $0 == .mov }) {
            session.outputFileType = fallback
        } else if let any = session.supportedFileTypes.first {
            session.outputFileType = any
        } else {
            throw ExportError.incompatibleContainer
        }

        if FileManager.default.fileExists(atPath: output.path) {
            try? FileManager.default.removeItem(at: output)
        }
        session.outputURL = output

        let timerQueue = DispatchQueue(label: "formatforge.video.progress")
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
        var lastReported = -1.0
        timer.setEventHandler {
            let value = Double(session.progress)
            if value - lastReported >= 0.01 {
                lastReported = value
                DispatchQueue.main.async { progress(min(max(value, 0), 1)) }
            }
        }
        timer.resume()

        let semaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously {
            semaphore.signal()
        }
        semaphore.wait()
        timer.cancel()

        switch session.status {
        case .completed:
            DispatchQueue.main.async { progress(1) }
        case .cancelled:
            throw ExportError.cancelled
        case .failed:
            throw ExportError.failed(session.error?.localizedDescription ?? "转码失败")
        default:
            throw ExportError.failed("转码未完成（状态 \(session.status.rawValue)）")
        }
    }
}
