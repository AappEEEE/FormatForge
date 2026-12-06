import Foundation
import UIKit
import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

// MARK: - 相册实况导出结果模型

struct LivePhotoAssetBundle: Equatable, Identifiable {
    let id: String
    let stillURL: URL
    let videoURL: URL
    let identifier: String?
    let duration: Double
    let pixelWidth: Int
    let pixelHeight: Int
    var displayName: String
}

// MARK: - 相册实况导入错误定义

enum LivePhotoLibraryError: LocalizedError {
    case notLivePhoto
    case missingResource(String)
    case exportFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notLivePhoto:
            return "所选相册项目不是实况照片（Live Photo）"
        case .missingResource(let detail):
            return "缺少实况照片必要资源：\(detail)"
        case .exportFailed(let reason):
            return "从系统相册导出实况资源失败：\(reason)"
        case .cancelled:
            return "相册实况导入操作已取消"
        }
    }
}

// MARK: - 写回系统相册便捷扩展

extension LivePhotoSaver {
    /// 将引擎生成的实况配对结果直接写入系统相册
    static func save(_ bundle: LivePhotoIdentifier, completion: @escaping (Result<Void, Error>) -> Void) {
        save(still: bundle.stillURL, video: bundle.videoURL, completion: completion)
    }

    /// 将从相册导出的实况资源包重新写入系统相册
    static func save(_ bundle: LivePhotoAssetBundle, completion: @escaping (Result<Void, Error>) -> Void) {
        save(still: bundle.stillURL, video: bundle.videoURL, completion: completion)
    }
}

// MARK: - 系统相册实况照片导入器

final class LivePhotoImporter: JobCancellable {
    private let assets: [PHAsset]
    private let destination: URL
    private let isPartialAllowed: Bool

    private let lock = NSLock()
    private var isStarted = false
    private var isCancelled = false
    private var finished = false
    private var highestProgress: Double = 0
    private var activeRequestIDs: Set<PHAssetResourceDataRequestID> = []
    private var createdDirectories: [URL] = []
    private var partialLogs: [String] = []
    private var activeProgress: ((Double) -> Void)?
    private var activeCompletion: ((Result<[LivePhotoAssetBundle], Error>) -> Void)?

    init(assets: [PHAsset], destination: URL, isPartialAllowed: Bool = true) {
        self.assets = assets
        self.destination = destination
        self.isPartialAllowed = isPartialAllowed
    }

    /// 获取部分成功模式下的单条失败日志
    var partialFailureLogs: [String] {
        lock.lock()
        let logs = partialLogs
        lock.unlock()
        return logs
    }

    // MARK: 任务启动与取消

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Result<[LivePhotoAssetBundle], Error>) -> Void) {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true

        if isCancelled {
            finished = true
            lock.unlock()
            DispatchQueue.main.async {
                completion(.failure(LivePhotoError.cancelled))
            }
            return
        }

        activeProgress = progress
        activeCompletion = completion
        lock.unlock()

        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            guard let self = self else { return }
            guard !self.checkCancelled() else { return }

            guard status == .authorized || status == .limited else {
                self.finishWithFailure(LivePhotoError.photoLibraryDenied)
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                self.executeImport()
            }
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
        let requestIDs = activeRequestIDs
        activeRequestIDs.removeAll()
        let dirs = createdDirectories
        createdDirectories.removeAll()
        let completion = activeCompletion
        activeCompletion = nil
        activeProgress = nil
        lock.unlock()

        for requestID in requestIDs {
            PHAssetResourceManager.default().cancelDataRequest(requestID)
        }
        Self.removeDirectories(dirs)

        if started, let completion = completion {
            DispatchQueue.main.async {
                completion(.failure(LivePhotoError.cancelled))
            }
        }
    }

    // MARK: 查询相册实况照片列表

    static func fetchLivePhotoAssets(limit: Int, completion: @escaping ([PHAsset]) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion([])
                }
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let options = PHFetchOptions()
                options.predicate = NSPredicate(
                    format: "(mediaSubtype & %d) != 0",
                    PHAssetMediaSubtype.photoLive.rawValue
                )
                options.sortDescriptors = [
                    NSSortDescriptor(key: "creationDate", ascending: false)
                ]
                if limit > 0 {
                    options.fetchLimit = limit
                }

                let fetchResult = PHAsset.fetchAssets(with: .image, options: options)
                var results: [PHAsset] = []
                results.reserveCapacity(fetchResult.count)

                fetchResult.enumerateObjects { asset, _, stop in
                    if asset.mediaSubtypes.contains(.photoLive) {
                        results.append(asset)
                    }
                    if limit > 0 && results.count >= limit {
                        stop.pointee = true
                    }
                }

                DispatchQueue.main.async {
                    completion(results)
                }
            }
        }
    }

    // MARK: 后台批量导出逻辑

    private func executeImport() {
        guard !checkCancelled() else { return }

        if assets.isEmpty {
            finishWithSuccess([])
            return
        }

        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            finishWithFailure(LivePhotoLibraryError.exportFailed("无法创建目标导出目录：\(error.localizedDescription)"))
            return
        }

        let totalCount = Double(assets.count)
        var bundles: [LivePhotoAssetBundle] = []
        bundles.reserveCapacity(assets.count)

        for (index, asset) in assets.enumerated() {
            guard !checkCancelled() else { return }

            let baseProgress = Double(index) / totalCount
            let sliceWeight = 1.0 / totalCount
            reportProgress(baseProgress)

            switch exportSingleAsset(asset, baseProgress: baseProgress, sliceWeight: sliceWeight) {
            case .success(let bundle):
                bundles.append(bundle)
                reportProgress(Double(index + 1) / totalCount)

            case .failure(let error):
                if checkCancelled() {
                    return
                }
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                let logEntry = "资产 [\(asset.localIdentifier)] 导出失败：\(reason)"
                appendPartialLog(logEntry)

                if !isPartialAllowed {
                    cleanupAllCreatedDirectories()
                    finishWithFailure(error)
                    return
                }
                reportProgress(Double(index + 1) / totalCount)
            }
        }

        guard !checkCancelled() else { return }
        finishWithSuccess(bundles)
    }

    private func exportSingleAsset(
        _ asset: PHAsset,
        baseProgress: Double,
        sliceWeight: Double
    ) -> Result<LivePhotoAssetBundle, Error> {
        guard asset.mediaSubtypes.contains(.photoLive) else {
            return .failure(LivePhotoLibraryError.notLivePhoto)
        }

        let resources = PHAssetResource.assetResources(for: asset)

        // 分流提取静态图片资源与配对视频资源（.fullSizePairedVideo 优先于 .pairedVideo）
        guard let stillResource = resources.first(where: { $0.type == .photo })
            ?? resources.first(where: { $0.type == .fullSizePhoto }) else {
            return .failure(LivePhotoLibraryError.missingResource("未找到静态封面图像资源 (.photo)"))
        }

        guard let videoResource = resources.first(where: { $0.type == .fullSizePairedVideo })
            ?? resources.first(where: { $0.type == .pairedVideo }) else {
            return .failure(LivePhotoLibraryError.missingResource("未找到实况配对视频资源 (.pairedVideo)"))
        }

        let safeAssetID = Self.sanitizeIdentifier(asset.localIdentifier)
        let subDirectory = destination.appendingPathComponent("livephoto-\(safeAssetID)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: subDirectory, withIntermediateDirectories: true)
            registerCreatedDirectory(subDirectory)
        } catch {
            return .failure(LivePhotoLibraryError.exportFailed("创建实况子目录失败：\(error.localizedDescription)"))
        }

        let stillExtension = Self.inferExtension(from: stillResource.uniformTypeIdentifier, fallback: "heic")
        let videoExtension = Self.inferExtension(from: videoResource.uniformTypeIdentifier, fallback: "mov")

        let stillURL = subDirectory.appendingPathComponent("\(safeAssetID).\(stillExtension)", isDirectory: false)
        let videoURL = subDirectory.appendingPathComponent("\(safeAssetID).\(videoExtension)", isDirectory: false)

        // 1. 导出静态封面图（占当前资产进度的 0% ~ 45%）
        let stillResult = writeResource(stillResource, to: stillURL) { [weak self] fraction in
            self?.reportProgress(baseProgress + sliceWeight * (fraction * 0.45))
        }
        if case .failure(let error) = stillResult {
            Self.removeDirectories([subDirectory])
            return .failure(error)
        }

        guard !checkCancelled() else {
            Self.removeDirectories([subDirectory])
            return .failure(LivePhotoLibraryError.cancelled)
        }

        // 2. 导出配对视频（占当前资产进度的 45% ~ 95%）
        let videoResult = writeResource(videoResource, to: videoURL) { [weak self] fraction in
            self?.reportProgress(baseProgress + sliceWeight * (0.45 + fraction * 0.50))
        }
        if case .failure(let error) = videoResult {
            Self.removeDirectories([subDirectory])
            return .failure(error)
        }

        guard !checkCancelled() else {
            Self.removeDirectories([subDirectory])
            return .failure(LivePhotoLibraryError.cancelled)
        }

        // 3. 解析元数据与尺寸信息
        let resolvedIdentifier = LivePhotoIO.identifier(inVideo: videoURL)
            ?? LivePhotoIO.identifier(inStill: stillURL)

        let avAsset = AVURLAsset(url: videoURL)
        let rawSeconds = CMTimeGetSeconds(avAsset.duration)
        let duration: Double
        if rawSeconds.isFinite && rawSeconds > 0 {
            duration = rawSeconds
        } else if asset.duration.isFinite && asset.duration > 0 {
            duration = asset.duration
        } else {
            duration = 0
        }

        let pixelWidth = asset.pixelWidth > 0 ? asset.pixelWidth : Self.readImagePixelSize(at: stillURL).width
        let pixelHeight = asset.pixelHeight > 0 ? asset.pixelHeight : Self.readImagePixelSize(at: stillURL).height
        let displayName = Self.resolveDisplayName(for: stillResource, fallbackID: safeAssetID)

        let bundle = LivePhotoAssetBundle(
            id: asset.localIdentifier,
            stillURL: stillURL,
            videoURL: videoURL,
            identifier: resolvedIdentifier,
            duration: duration,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            displayName: displayName
        )
        return .success(bundle)
    }

    private func writeResource(
        _ resource: PHAssetResource,
        to targetURL: URL,
        onFraction: @escaping (Double) -> Void
    ) -> Result<Void, Error> {
        guard !checkCancelled() else {
            return .failure(LivePhotoLibraryError.cancelled)
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: targetURL.path) {
            try? fm.removeItem(at: targetURL)
        }
        guard fm.createFile(atPath: targetURL.path, contents: nil) else {
            return .failure(LivePhotoLibraryError.exportFailed("无法创建目标文件 \(targetURL.lastPathComponent)"))
        }

        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forWritingTo: targetURL)
        } catch {
            try? fm.removeItem(at: targetURL)
            return .failure(LivePhotoLibraryError.exportFailed("无法打开文件写入句柄：\(error.localizedDescription)"))
        }

        let expectedBytes = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        var receivedBytes: Int64 = 0
        var streamWriteError: Error?
        var requestResult: Result<Void, Error> = .success(())
        let semaphore = DispatchSemaphore(value: 0)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { progress in
            onFraction(min(max(progress, 0.0), 0.99))
        }

        var capturedRequestID: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID

        capturedRequestID = PHAssetResourceManager.default().requestData(
            for: resource,
            options: options,
            dataReceivedHandler: { [weak self] data in
                guard let self = self else { return }
                if self.checkCancelled() {
                    return
                }
                guard streamWriteError == nil else { return }

                do {
                    if #available(iOS 13.4, *) {
                        try fileHandle.write(contentsOf: data)
                    } else {
                        fileHandle.write(data)
                    }
                    receivedBytes += Int64(data.count)
                    if expectedBytes > 0 {
                        let fraction = min(Double(receivedBytes) / Double(expectedBytes), 0.99)
                        onFraction(fraction)
                    }
                } catch {
                    streamWriteError = error
                }
            },
            completionHandler: { [weak self] error in
                if #available(iOS 13.0, *) {
                    try? fileHandle.close()
                } else {
                    fileHandle.closeFile()
                }

                if let self = self {
                    self.unregisterRequestID(capturedRequestID)
                    if self.checkCancelled() {
                        try? fm.removeItem(at: targetURL)
                        requestResult = .failure(LivePhotoLibraryError.cancelled)
                        semaphore.signal()
                        return
                    }
                }

                if let error = error {
                    try? fm.removeItem(at: targetURL)
                    let nsError = error as NSError
                    if nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.userCancelled.rawValue {
                        requestResult = .failure(LivePhotoLibraryError.cancelled)
                    } else {
                        requestResult = .failure(LivePhotoLibraryError.exportFailed(error.localizedDescription))
                    }
                } else if let writeErr = streamWriteError {
                    try? fm.removeItem(at: targetURL)
                    requestResult = .failure(LivePhotoLibraryError.exportFailed("写入本地文件失败：\(writeErr.localizedDescription)"))
                } else if receivedBytes <= 0 {
                    try? fm.removeItem(at: targetURL)
                    requestResult = .failure(LivePhotoLibraryError.exportFailed("导出的资源数据为空"))
                } else {
                    onFraction(1.0)
                    requestResult = .success(())
                }

                semaphore.signal()
            }
        )

        registerRequestID(capturedRequestID)
        if checkCancelled() {
            PHAssetResourceManager.default().cancelDataRequest(capturedRequestID)
        }

        semaphore.wait()
        return requestResult
    }

    // MARK: 线程安全状态管理与辅助方法

    private func checkCancelled() -> Bool {
        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        return cancelled
    }

    private func registerRequestID(_ id: PHAssetResourceDataRequestID) {
        guard id != PHInvalidAssetResourceDataRequestID else { return }
        lock.lock()
        if !isCancelled {
            activeRequestIDs.insert(id)
        }
        lock.unlock()
    }

    private func unregisterRequestID(_ id: PHAssetResourceDataRequestID) {
        guard id != PHInvalidAssetResourceDataRequestID else { return }
        lock.lock()
        activeRequestIDs.remove(id)
        lock.unlock()
    }

    private func registerCreatedDirectory(_ url: URL) {
        lock.lock()
        createdDirectories.append(url)
        lock.unlock()
    }

    private func cleanupAllCreatedDirectories() {
        lock.lock()
        let dirs = createdDirectories
        createdDirectories.removeAll()
        lock.unlock()
        Self.removeDirectories(dirs)
    }

    private func appendPartialLog(_ message: String) {
        lock.lock()
        partialLogs.append(message)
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
        let handler = activeProgress
        lock.unlock()

        if let handler = handler {
            DispatchQueue.main.async {
                handler(clamped)
            }
        }
    }

    private func finishWithSuccess(_ bundles: [LivePhotoAssetBundle]) {
        lock.lock()
        guard !finished && !isCancelled else {
            lock.unlock()
            return
        }
        finished = true
        let needFinalProgress = highestProgress < 1.0
        highestProgress = 1.0
        let progressHandler = activeProgress
        let completionHandler = activeCompletion
        activeProgress = nil
        activeCompletion = nil
        lock.unlock()

        DispatchQueue.main.async {
            if needFinalProgress {
                progressHandler?(1.0)
            }
            completionHandler?(.success(bundles))
        }
    }

    private func finishWithFailure(_ error: Error) {
        lock.lock()
        guard !finished && !isCancelled else {
            lock.unlock()
            return
        }
        finished = true
        let progressHandler = activeProgress
        let completionHandler = activeCompletion
        activeProgress = nil
        activeCompletion = nil
        lock.unlock()

        DispatchQueue.main.async {
            _ = progressHandler
            completionHandler?(.failure(error))
        }
    }

    private static func removeDirectories(_ urls: [URL]) {
        let fm = FileManager.default
        for url in urls where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    private static func sanitizeIdentifier(_ localIdentifier: String) -> String {
        let replaced = localIdentifier
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "_")

        let sanitizedScalars = replaced.unicodeScalars.map { scalar -> Character in
            let value = scalar.value
            let isAlphaNum = (value >= 48 && value <= 57) ||
                (value >= 65 && value <= 90) ||
                (value >= 97 && value <= 122)
            let isSafeSymbol = value == 45 || value == 95 || value == 46 // '-' '_' '.'
            if isAlphaNum || isSafeSymbol {
                return Character(scalar)
            }
            return "_"
        }

        let result = String(sanitizedScalars)
        return result.isEmpty ? "unknown_asset" : result
    }

    private static func inferExtension(from uniformTypeIdentifier: String, fallback: String) -> String {
        if let utType = UTType(uniformTypeIdentifier),
           let ext = utType.preferredFilenameExtension,
           !ext.isEmpty {
            return ext.lowercased()
        }

        let lower = uniformTypeIdentifier.lowercased()
        if lower.contains("heic") || lower.contains("heif") {
            return "heic"
        }
        if lower.contains("jpeg") || lower.contains("jpg") {
            return "jpg"
        }
        if lower.contains("png") {
            return "png"
        }
        if lower.contains("quicktime") {
            return "mov"
        }
        if lower.contains("mpeg-4") || lower.contains("mp4") {
            return "mp4"
        }
        return fallback
    }

    private static func readImagePixelSize(at url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = props[kCGImagePropertyPixelWidth as String] as? Int,
              let height = props[kCGImagePropertyPixelHeight as String] as? Int else {
            return (0, 0)
        }
        return (width, height)
    }

    private static func resolveDisplayName(for resource: PHAssetResource, fallbackID: String) -> String {
        let rawName = resource.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawName.isEmpty {
            let stem = (rawName as NSString).deletingPathExtension
            if !stem.isEmpty {
                return stem
            }
        }
        let prefix = String(fallbackID.prefix(12))
        return "LivePhoto-\(prefix)"
    }
}

// MARK: - SwiftUI 系统实况照片选择器

struct LivePhotoPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    var selectionLimit: Int
    let onPick: ([PHAsset]) -> Void

    init(selectionLimit: Int = 1, onPick: @escaping ([PHAsset]) -> Void) {
        self.selectionLimit = selectionLimit
        self.onPick = onPick
    }

    func makeCoordinator() -> LivePhotoPickerCoordinator {
        LivePhotoPickerCoordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .livePhotos
        configuration.selectionLimit = selectionLimit
        configuration.preferredAssetRepresentationMode = .current

        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
        // 无需动态更新配置
    }

    // MARK: PHPicker 代理协调器

    final class LivePhotoPickerCoordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: LivePhotoPicker

        init(parent: LivePhotoPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let identifiers = results.compactMap { $0.assetIdentifier }
            parent.dismiss()

            guard !identifiers.isEmpty else {
                parent.onPick([])
                return
            }

            let callback = parent.onPick
            DispatchQueue.global(qos: .userInitiated).async {
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
                var assetMap: [String: PHAsset] = [:]
                assetMap.reserveCapacity(fetchResult.count)

                fetchResult.enumerateObjects { asset, _, _ in
                    if asset.mediaSubtypes.contains(.photoLive) {
                        assetMap[asset.localIdentifier] = asset
                    }
                }

                // 按用户勾选顺序还原 PHAsset 列表
                let orderedAssets = identifiers.compactMap { assetMap[$0] }
                DispatchQueue.main.async {
                    callback(orderedAssets)
                }
            }
        }
    }
}
