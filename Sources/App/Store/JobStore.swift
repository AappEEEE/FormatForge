//
//  JobStore.swift
//  FormatForge
//
//  转换队列：串行执行、进度广播、取消、持久化与后台保活。
//

import Foundation
import CoreMedia
import UIKit

protocol JobCancellable: AnyObject {
    func cancel()
}

extension VideoExporter: JobCancellable {}
extension AudioExporter: JobCancellable {}
extension GifExporter: JobCancellable {}

final class JobStore: ObservableObject {
    @Published private(set) var jobs: [ConversionJob] = []
    @Published var backgroundMessage: String = ""

    private let stateURL: URL
    private let lock = NSLock()
    private var currentExporter: JobCancellable?
    private var currentJobID: UUID?
    private var processing = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        let support = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stateDir = support.appendingPathComponent("State", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        stateURL = stateDir.appendingPathComponent("jobs.json")
        load()
    }

    // MARK: - 查询

    var activeCount: Int {
        jobs.filter { !$0.status.isFinished }.count
    }

    var runningJob: ConversionJob? {
        jobs.first(where: { $0.status == .running })
    }

    var pendingCount: Int {
        jobs.filter { $0.status == .queued }.count
    }

    // MARK: - 入队

    func enqueue(_ job: ConversionJob) {
        DispatchQueue.main.async {
            self.jobs.append(job)
            self.persist()
            self.processNext()
        }
    }

    func enqueue(_ newJobs: [ConversionJob]) {
        DispatchQueue.main.async {
            self.jobs.append(contentsOf: newJobs)
            self.persist()
            self.processNext()
        }
    }

    // MARK: - 取消 / 删除

    func cancel(_ id: UUID) {
        DispatchQueue.main.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            switch self.jobs[index].status {
            case .queued:
                self.jobs[index].status = .cancelled
                self.jobs[index].finishedAt = Date()
                self.jobs[index].message = "已取消"
                self.persist()
            case .running:
                self.jobs[index].message = "正在取消…"
                if self.currentJobID == id {
                    self.currentExporter?.cancel()
                }
            default:
                break
            }
        }
    }

    func retry(_ id: UUID) {
        DispatchQueue.main.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            self.jobs[index].status = .queued
            self.jobs[index].progress = 0
            self.jobs[index].message = ""
            self.jobs[index].finishedAt = nil
            self.jobs[index].outputBytes = 0
            self.persist()
            self.processNext()
        }
    }

    func remove(_ id: UUID) {
        DispatchQueue.main.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            if self.jobs[index].status == .running {
                self.currentExporter?.cancel()
            }
            let job = self.jobs[index]
            if job.status == .completed {
                try? FileManager.default.removeItem(at: job.outputURL)
            }
            self.jobs.remove(at: index)
            self.persist()
        }
    }

    func clearFinished() {
        DispatchQueue.main.async {
            let finished = self.jobs.filter { $0.status.isFinished }
            for job in finished {
                if job.status == .completed {
                    try? FileManager.default.removeItem(at: job.outputURL)
                }
            }
            self.jobs.removeAll { $0.status.isFinished }
            self.persist()
        }
    }

    // MARK: - 执行

    private func processNext() {
        lock.lock()
        if processing {
            lock.unlock()
            return
        }
        guard let next = jobs.first(where: { $0.status == .queued }) else {
            lock.unlock()
            return
        }
        processing = true
        lock.unlock()

        beginBackgroundTask()
        run(next.id)
    }

    private func run(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else {
            finishProcessing()
            return
        }
        jobs[index].status = .running
        jobs[index].progress = 0
        jobs[index].message = ""
        let job = jobs[index]
        currentJobID = id
        persist()

        let progressHandler: (Double) -> Void = { [weak self] value in
            guard let self = self else { return }
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            self.jobs[index].progress = min(max(value, 0), 1)
        }

        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            self?.complete(id, result: result)
        }

        let request = job.request
        let input = job.inputURL
        let output = job.outputURL

        // 清理可能残留的半成品
        try? FileManager.default.removeItem(at: output)

        // 图片是独立通道：不进音视频引擎路由，ImageIO 直接搞定。
        if request.kind == .image {
            let exporter = ImageExporter(input: input, output: output, options: request.image)
            currentExporter = exporter
            exporter.run(progress: progressHandler, completion: completion)
            return
        }

        // 实况照片：一段视频拆成「静帧 + 带标识符的 MOV」，两条轨各自带 ContentIdentifier。
        if request.kind == .livePhoto {
            let options = request.livePhoto
            let still = output.deletingPathExtension()
                .appendingPathExtension(options.stillFormat.fileExtension)
            try? FileManager.default.removeItem(at: still)

            // 壁纸模式：先按机型屏幕分辨率重编码成竖屏满屏短片，静帧随后由 builder 锚定在首帧。
            if let preset = request.livePhotoWallpaperPreset {
                let folder = output.deletingLastPathComponent()
                let tempVideo = folder.appendingPathComponent("wallpaper-\(UUID().uuidString).mov")
                let tempStill = folder.appendingPathComponent("wallpaper-\(UUID().uuidString).\(options.stillFormat.fileExtension)")
                let range = CMTimeRange(start: CMTime(seconds: max(0, options.startTime), preferredTimescale: 600),
                                        duration: CMTime(seconds: max(0.5, options.duration), preferredTimescale: 600))
                let renderer = LivePhotoWallpaperRenderer(input: input,
                                                         outputVideo: tempVideo,
                                                         outputStill: tempStill,
                                                         preset: preset,
                                                         fit: request.livePhotoWallpaperFit ?? .fill,
                                                         trimRange: range,
                                                         stillFormat: options.stillFormat,
                                                         stillQuality: options.stillQuality)
                currentExporter = renderer
                renderer.run(progress: { value in progressHandler(value * 0.55) }) { [weak self] (result: Result<Void, Error>) in
                    switch result {
                    case .failure(let error):
                        try? FileManager.default.removeItem(at: tempVideo)
                        try? FileManager.default.removeItem(at: tempStill)
                        self?.complete(id, result: .failure(error))
                    case .success:
                        var trimmed = options
                        trimmed.startTime = 0
                        trimmed.stillTime = 0
                        let builder = LivePhotoBuilder(inputVideo: tempVideo,
                                                       stillOutput: still,
                                                       videoOutput: output,
                                                       options: trimmed)
                        self?.currentExporter = builder
                        builder.run(progress: { value in progressHandler(0.55 + value * 0.45) }) { buildResult in
                            try? FileManager.default.removeItem(at: tempVideo)
                            try? FileManager.default.removeItem(at: tempStill)
                            self?.complete(id, result: buildResult.map { _ in () })
                        }
                    }
                }
                return
            }

            let builder = LivePhotoBuilder(inputVideo: input,
                                           stillOutput: still,
                                           videoOutput: output,
                                           options: options)
            currentExporter = builder
            builder.run(progress: progressHandler) { [weak self] result in
                switch result {
                case .success:
                    self?.complete(id, result: .success(()))
                case .failure(let error):
                    self?.complete(id, result: .failure(error))
                }
            }
            return
        }

        // 反向：输入本来就是实况照片的配对短片，导出时顺手剥掉关键帧轨与标识符，
        // 否则相册和第三方播放器会把它认成「半张实况照片」。
        if request.kind == .video,
           MediaKind.detect(from: input) == .video,
           LivePhotoIO.stillTime(inVideo: input) != nil {
            let total = MediaProbe.info(for: input).duration
            let range = request.hasTrim ? request.timeRange(duration: total) : nil
            let extractor = LivePhotoExtractor(videoInput: input,
                                               stillInput: nil,
                                               output: output,
                                               container: request.videoContainer,
                                               copyOnly: !request.hasTrim && request.videoPreset == .source,
                                               trimRange: range)
            currentExporter = extractor
            extractor.run(progress: progressHandler, completion: completion)
            return
        }

        let media = MediaProbe.info(for: input)
        let isGIFSource = MediaKind.detect(from: input) == .gif
        let playable = media.hasVideo || media.hasAudio || isGIFSource
        let plan = EngineRouter.plan(for: request, sourceIsPlayable: playable)

        guard plan.isFeasible else {
            let reason = plan.note.isEmpty ? "当前构建不支持该格式" : plan.note
            complete(id, result: .failure(ExportError.failed(reason)))
            return
        }

        switch plan.engine {
        case .native:
            runNative(request: request, input: input, output: output,
                      progress: progressHandler, completion: completion)
        case .lame:
            let encoder = MP3Encoder(input: input, output: output, request: request, duration: media.duration)
            currentExporter = encoder
            encoder.run(progress: progressHandler, completion: completion)
        case .ffmpeg:
            if plan.remuxAfterNative {
                runRemuxAfterNative(request: request, input: input, output: output,
                                    mediaDuration: media.duration,
                                    progress: progressHandler, completion: completion)
            } else {
                let engine = FFmpegEngine(input: input, output: output, request: request,
                                          duration: media.duration, preferCopy: plan.preferCopy)
                currentExporter = engine
                engine.run(progress: progressHandler, completion: completion)
            }
        }
    }

    /// 全原生路径：原样封装、硬件转码、音频、GIF。
    private func runNative(request: ConversionRequest,
                           input: URL,
                           output: URL,
                           progress: @escaping (Double) -> Void,
                           completion: @escaping (Result<Void, Error>) -> Void) {
        switch request.kind {
        case .video:
            if request.videoPreset == .copy {
                let repair = ContainerRepair()
                currentExporter = repair
                repair.run(input: input, output: output, request: request,
                           progress: progress, completion: completion)
                return
            }
            let exporter = VideoExporter()
            currentExporter = exporter
            exporter.export(input: input, output: output, request: request,
                            progress: progress, completion: completion)
        case .audio:
            let exporter = AudioExporter()
            currentExporter = exporter
            exporter.export(input: input, output: output, request: request,
                            progress: progress, completion: completion)
        case .image:
            // 图片走 ImageExporter，由 run() 提前分派，这里只做兜底。
            let exporter = ImageExporter(input: input, output: output, options: request.image)
            currentExporter = exporter
            exporter.run(progress: progress, completion: completion)
        case .gif:
            let exporter = GifExporter()
            currentExporter = exporter
            if MediaKind.detect(from: input) == .gif {
                exporter.exportMovieFromGIF(input: input, output: output, request: request,
                                            progress: progress, completion: completion)
            } else {
                exporter.exportGIF(input: input, output: output, request: request,
                                   progress: progress, completion: completion)
            }
        case .livePhoto:
            // 实况照片由 run() 提前分派，这里兜底走同一套构建器。
            let still = output.deletingPathExtension()
                .appendingPathExtension(request.livePhoto.stillFormat.fileExtension)
            let builder = LivePhotoBuilder(inputVideo: input, stillOutput: still,
                                           videoOutput: output, options: request.livePhoto)
            currentExporter = builder
            builder.run(progress: progress) { result in
                switch result {
                case .success: completion(.success(()))
                case .failure(let error): completion(.failure(error))
                }
            }
        }
    }

    /// 先硬件转码到临时 MP4（吃满 VideoToolbox），再由 FFmpeg 流拷贝换成目标容器。
    private func runRemuxAfterNative(request: ConversionRequest,
                                     input: URL,
                                     output: URL,
                                     mediaDuration: Double,
                                     progress: @escaping (Double) -> Void,
                                     completion: @escaping (Result<Void, Error>) -> Void) {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("ff-intermediate-\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: temporary)

        var nativeRequest = request
        nativeRequest.videoContainer = .mp4

        let exporter = VideoExporter()
        currentExporter = exporter
        exporter.export(input: input, output: temporary, request: nativeRequest,
                        progress: { value in progress(value * 0.82) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                try? FileManager.default.removeItem(at: temporary)
                completion(.failure(error))
            case .success:
                let engine = FFmpegEngine(input: temporary, output: output,
                                          request: request,
                                          duration: max(mediaDuration, 0.1),
                                          copyOnly: true)
                self.currentExporter = engine
                engine.run(progress: { value in progress(0.82 + value * 0.18) }) { finalResult in
                    try? FileManager.default.removeItem(at: temporary)
                    completion(finalResult)
                }
            }
        }
    }

    private func complete(_ id: UUID, result: Result<Void, Error>) {
        DispatchQueue.main.async {
            defer { self.finishProcessing() }
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            let output = self.jobs[index].outputURL
            switch result {
            case .success:
                self.jobs[index].status = .completed
                self.jobs[index].progress = 1
                self.jobs[index].finishedAt = Date()
                self.jobs[index].message = ""
                let attributes = try? FileManager.default.attributesOfItem(atPath: output.path)
                self.jobs[index].outputBytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            case .failure(let error):
                try? FileManager.default.removeItem(at: output)
                if let exportError = error as? ExportError, case .cancelled = exportError {
                    self.jobs[index].status = .cancelled
                    self.jobs[index].message = "已取消"
                } else {
                    self.jobs[index].status = .failed
                    self.jobs[index].message = error.localizedDescription
                }
                self.jobs[index].finishedAt = Date()
            }
            self.persist()
        }
    }

    private func finishProcessing() {
        lock.lock()
        processing = false
        currentExporter = nil
        currentJobID = nil
        lock.unlock()
        endBackgroundTask()
        processNext()
    }

    // MARK: - 后台保活

    private func beginBackgroundTask() {
        DispatchQueue.main.async {
            if self.backgroundTask != .invalid { return }
            self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FormatForgeConversion") { [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        DispatchQueue.main.async {
            guard self.backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(self.backgroundTask)
            self.backgroundTask = .invalid
        }
    }

    // MARK: - 持久化

    private func persist() {
        let snapshot = jobs
        let url = stateURL
        DispatchQueue.global(qos: .utility).async {
            do {
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                // 持久化失败不影响转换本身。
            }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode([ConversionJob].self, from: data) else {
            jobs = []
            return
        }
        var restored = decoded
        for index in restored.indices {
            if restored[index].status == .running || restored[index].status == .queued {
                restored[index].status = .failed
                restored[index].message = "App 重启，任务已中断"
                restored[index].finishedAt = Date()
            }
        }
        jobs = restored
    }
}
