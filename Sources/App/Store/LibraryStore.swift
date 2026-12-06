//
//  LibraryStore.swift
//  FormatForge
//
//  素材库：Documents/Media 下的源文件、Documents/Output 下的转换结果。
//

import Foundation
import UIKit

final class LibraryStore: ObservableObject {
    @Published private(set) var files: [MediaFile] = []
    @Published var importing = false

    let mediaDirectory: URL
    let outputDirectory: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        mediaDirectory = documents.appendingPathComponent("Media", isDirectory: true)
        outputDirectory = documents.appendingPathComponent("Output", isDirectory: true)
        let manager = FileManager.default
        try? manager.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        try? manager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        refresh()
    }

    func refresh() {
        let manager = FileManager.default
        let urls = (try? manager.contentsOfDirectory(at: mediaDirectory,
                                                     includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                                                     options: [.skipsHiddenFiles])) ?? []
        var list: [MediaFile] = urls
            .filter { !$0.hasDirectoryPath }
            .map { MediaFile.make(url: $0) }
            .filter { $0.kind.isMedia }
        list.sort { $0.createdAt > $1.createdAt }
        files = list
    }

    /// 把外部文件复制进 App 的 Media 目录，返回新的素材描述。
    @discardableResult
    func importFile(at url: URL) -> MediaFile? {
        let manager = FileManager.default
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let destination = FileNameTools.uniqueURL(in: mediaDirectory,
                                                   base: (url.lastPathComponent as NSString).deletingPathExtension,
                                                   ext: url.pathExtension.lowercased())
        do {
            try manager.copyItem(at: url, to: destination)
        } catch {
            return nil
        }
        let file = MediaFile.make(url: destination)
        DispatchQueue.main.async {
            self.files.insert(file, at: 0)
        }
        return file
    }

    func importFiles(at urls: [URL], completion: (([MediaFile]) -> Void)? = nil) {
        importing = true
        let mediaDir = mediaDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var imported: [MediaFile] = []
            for url in urls {
                let needsScope = url.startAccessingSecurityScopedResource()
                defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
                let destination = FileNameTools.uniqueURL(in: mediaDir,
                                                          base: (url.lastPathComponent as NSString).deletingPathExtension,
                                                          ext: url.pathExtension.lowercased())
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    imported.append(MediaFile.make(url: destination))
                } catch {
                    continue
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.importing = false
                if !imported.isEmpty {
                    self.files.insert(contentsOf: imported, at: 0)
                }
                completion?(imported)
            }
        }
    }

    func delete(_ file: MediaFile) {
        try? FileManager.default.removeItem(at: file.url)
        ThumbnailCache.shared.drop(file.url)
        files.removeAll { $0.id == file.id }
    }

    func rename(_ file: MediaFile, to newName: String) -> Bool {
        let base = FileNameTools.sanitize((newName as NSString).deletingPathExtension)
        let ext = file.url.pathExtension
        guard !base.isEmpty else { return false }
        let destination = FileNameTools.uniqueURL(in: mediaDirectory, base: base, ext: ext)
        do {
            try FileManager.default.moveItem(at: file.url, to: destination)
        } catch {
            return false
        }
        ThumbnailCache.shared.drop(file.url)
        refresh()
        return true
    }

    /// 生成输出路径（不落地文件）。
    func outputURL(for file: MediaFile, request: ConversionRequest, suffix: String? = nil) -> URL {
        let tag = suffix ?? request.shortTag
        let base = "\(file.baseName)-\(tag)"
        return FileNameTools.uniqueURL(in: outputDirectory, base: base, ext: request.fileExtension)
    }

    /// 结果目录里所有已产出文件。
    func outputs() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: outputDirectory,
                                                                 includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter { !$0.hasDirectoryPath }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return l > r
            }
    }
}

extension ConversionRequest {
    /// 输出文件名里的短标签，例如 MP4-720p / M4A-192k / GIF-12fps。
    var shortTag: String {
        switch kind {
        case .video:
            let presetTag: String
            switch videoPreset {
            case .copy: presetTag = "封装"
            case .source: presetTag = "源"
            case .p1080: presetTag = "1080p"
            case .p720: presetTag = "720p"
            case .p540: presetTag = "540p"
            case .p480: presetTag = "480p"
            case .p360: presetTag = "360p"
            }
            return "\(videoContainer.title)-\(presetTag)"
        case .audio:
            if audioContainer == .m4a {
                return "\(audioContainer.title)-\(audioBitrate / 1000)k"
            }
            return audioContainer.title
        case .image:
            var tag = image.container.title
            if let side = image.maxDimension {
                tag += "-\(Int(side))"
            }
            return tag
        case .gif:
            return "GIF-\(gifFPS)fps"
        case .livePhoto:
            return "实况-\(String(format: "%g", livePhoto.duration))s"
        }
    }
}

// MARK: - 缩略图缓存

final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "formatforge.thumbs", attributes: .concurrent)

    private init() {
        cache.countLimit = 120
    }

    func thumbnail(for url: URL, completion: @escaping (UIImage?) -> Void) {
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }
        queue.async {
            let image = MediaProbe.thumbnail(for: url)
            if let image = image {
                self.cache.setObject(image, forKey: key)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    func drop(_ url: URL) {
        cache.removeObject(forKey: url.absoluteString as NSString)
    }
}
