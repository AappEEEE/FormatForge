//
//  MediaProbe.swift
//  FormatForge
//
//  读取素材元数据与缩略图。所有方法都设计为在后台队列调用。
//

import Foundation
import AVFoundation
import UIKit
import ImageIO

struct MediaInfo {
    var duration: Double = 0
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var hasVideo: Bool = false
    var hasAudio: Bool = false
    var fps: Double = 0
    var rotationDegrees: Int = 0
    var audioSampleRate: Double = 0
    var audioChannels: Int = 0
}

enum MediaProbe {
    static func info(for url: URL) -> MediaInfo {
        var info = MediaInfo()
        if MediaKind.detect(from: url) == .gif {
            if let gif = gifInfo(for: url) {
                info.duration = gif.duration
                info.pixelWidth = Int(gif.size.width)
                info.pixelHeight = Int(gif.size.height)
                info.hasVideo = true
            }
            return info
        }

        let kind = MediaKind.detect(from: url)
        if kind == .image {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                // EXIF 方向为 5–8 时是旋转 90°，展示尺寸要对调。
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let rotated = orientation >= 5
                info.pixelWidth = rotated ? height : width
                info.pixelHeight = rotated ? width : height
                info.hasVideo = true
            }
            return info
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = CMTimeGetSeconds(asset.duration)
        info.duration = duration.isFinite ? duration : 0

        if let video = asset.tracks(withMediaType: .video).first {
            info.hasVideo = true
            let size = video.naturalSize.applying(video.preferredTransform)
            info.pixelWidth = Int(abs(size.width).rounded())
            info.pixelHeight = Int(abs(size.height).rounded())
            info.fps = Double(video.nominalFrameRate)
            let transform = video.preferredTransform
            info.rotationDegrees = Int((atan2(transform.b, transform.a) * 180.0 / .pi).rounded())
        }

        if let audio = asset.tracks(withMediaType: .audio).first {
            info.hasAudio = true
            if let description = audio.formatDescriptions.first {
                let format = description as! CMAudioFormatDescription
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                    info.audioSampleRate = asbd.mSampleRate
                    info.audioChannels = Int(asbd.mChannelsPerFrame)
                }
            }
        }
        return info
    }

    static func gifInfo(for url: URL) -> (frames: Int, duration: Double, size: CGSize)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var total = 0.0
        var size = CGSize.zero
        for index in 0..<count {
            if let image = CGImageSourceCreateImageAtIndex(source, index, nil), index == 0 {
                size = CGSize(width: image.width, height: image.height)
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double)
                ?? 0.1
            total += max(0.02, delay)
        }
        return (count, total, size)
    }

    static func thumbnail(for url: URL, maxSize: CGSize = CGSize(width: 480, height: 480)) -> UIImage? {
        let kind = MediaKind.detect(from: url)
        if kind == .gif || kind == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(max(maxSize.width, maxSize.height)),
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary)
            else { return nil }
            return UIImage(cgImage: image)
        }

        let asset = AVURLAsset(url: url)
        guard !asset.tracks(withMediaType: .video).isEmpty else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let duration = CMTimeGetSeconds(asset.duration)
        let time = duration > 2 ? min(duration * 0.1, 5) : 0
        guard let cgImage = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
