// Sources/App/Engine/ImageEngine.swift

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - 图片容器格式

/// 支持的目标与源图片容器格式
enum ImageContainer: String, Codable, CaseIterable, Identifiable, Sendable {
    case jpeg
    case png
    case heic
    case heif
    case tiff
    case bmp
    case webp
    case avif

    /// 唯一标识符
    var id: String { rawValue }

    /// 界面展示名称
    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .heif: return "HEIF"
        case .tiff: return "TIFF"
        case .bmp: return "BMP"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        }
    }

    /// 默认文件扩展名（不含点号）
    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .heif: return "heif"
        case .tiff: return "tiff"
        case .bmp: return "bmp"
        case .webp: return "webp"
        case .avif: return "avif"
        }
    }

    /// 格式特性说明
    var detail: String {
        switch self {
        case .jpeg:
            return "有损压缩，体积小，兼容性最佳，不支持透明通道"
        case .png:
            return "无损压缩，支持完整 Alpha 透明通道"
        case .heic:
            return "Apple 生态高效图像格式，高压缩比且支持透明"
        case .heif:
            return "高效图像容器格式，兼顾画质与存储体积"
        case .tiff:
            return "高质量无损存档格式，支持透明通道与完整元数据"
        case .bmp:
            return "无压缩位图格式，不支持透明通道"
        case .webp:
            return "现代网络图像格式，支持透明通道与高压缩率"
        case .avif:
            return "基于 AV1 的新一代高效图像格式，支持透明通道"
        }
    }

    /// 是否为有损格式（决定界面是否显示质量滑杆）
    var isLossy: Bool {
        switch self {
        case .jpeg, .heic, .heif, .webp, .avif:
            return true
        case .png, .tiff, .bmp:
            return false
        }
    }

    /// 是否支持 Alpha 透明通道
    var supportsAlpha: Bool {
        switch self {
        case .jpeg, .bmp:
            return false
        case .png, .heic, .heif, .tiff, .webp, .avif:
            return true
        }
    }

    /// 当前系统 ImageIO 是否原生支持编码该格式
    var isNative: Bool {
        guard let identifiers = CGImageDestinationCopyTypeIdentifiers() as? [String] else {
            return false
        }
        return identifiers.contains(utTypeIdentifier)
    }

    /// 对应的统一类型标识符（UTI）
    var utTypeIdentifier: String {
        switch self {
        case .jpeg:
            return UTType.jpeg.identifier
        case .png:
            return UTType.png.identifier
        case .heic:
            return UTType.heic.identifier
        case .heif:
            return UTType.heif.identifier
        case .tiff:
            return UTType.tiff.identifier
        case .bmp:
            return UTType.bmp.identifier
        case .webp:
            return UTType.webP.identifier
        case .avif:
            return UTType("public.avif")?.identifier ?? "public.avif"
        }
    }
}

// MARK: - 转换配置参数

/// 图片格式转换参数配置
struct ImageOptions: Codable, Equatable, Sendable {
    var container: ImageContainer = .jpeg
    var quality: Double = 0.9
    var maxDimension: CGFloat? = nil
    var keepMetadata: Bool = true
    var keepAlpha: Bool = true
    var backgroundHex: String = "#FFFFFF"

    init(
        container: ImageContainer = .jpeg,
        quality: Double = 0.9,
        maxDimension: CGFloat? = nil,
        keepMetadata: Bool = true,
        keepAlpha: Bool = true,
        backgroundHex: String = "#FFFFFF"
    ) {
        self.container = container
        self.quality = quality
        self.maxDimension = maxDimension
        self.keepMetadata = keepMetadata
        self.keepAlpha = keepAlpha
        self.backgroundHex = backgroundHex
    }
}

// MARK: - 图片探测信息

/// 源图片基础元数据与规格探测结果
struct ImageProbe: Equatable, Sendable {
    let width: Int
    let height: Int
    let format: String
    let hasAlpha: Bool
    let byteSize: Int64
    let orientation: Int
}

// MARK: - 图片处理错误

/// 图片解码、渲染与编码过程中的错误类型
enum ImageError: LocalizedError, Sendable {
    case cancelled
    case unsupported
    case invalidSource
    case decodeFailed
    case renderFailed
    case invalidOutputURL
    case destinationCreationFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "图片转换任务已取消。"
        case .unsupported:
            return "当前系统不支持编码所选的目标图片格式。"
        case .invalidSource:
            return "无法读取源图片文件，文件不存在或格式不受支持。"
        case .decodeFailed:
            return "解码源图片像素数据失败。"
        case .renderFailed:
            return "图像方向校正、缩放或色彩空间渲染失败。"
        case .invalidOutputURL:
            return "目标输出文件路径无效或无法创建输出目录。"
        case .destinationCreationFailed:
            return "无法创建目标图片编码器。"
        case .encodeFailed:
            return "写入目标图片文件失败。"
        }
    }
}

// MARK: - 图片格式转换引擎

/// 基于 ImageIO 与 CoreGraphics 的图片格式互转执行器
final class ImageExporter: JobCancellable, @unchecked Sendable {
    private let input: URL
    private let output: URL
    private let options: ImageOptions

    private let lock = NSLock()
    private var finished = false
    private var isCancelled = false
    private var isRunning = false
    private var lastProgress: Double = 0.0
    private var storedCompletion: ((Result<Void, Error>) -> Void)?

    /// 初始化图片转换任务
    init(input: URL, output: URL, options: ImageOptions) {
        self.input = input
        self.output = output
        self.options = options
    }

    /// 实时查询当前系统 ImageIO 支持编码的容器列表
    static var supportedContainers: [ImageContainer] {
        let supportedTypes = destinationTypeIdentifiers()
        return ImageContainer.allCases.filter { supportedTypes.contains($0.utTypeIdentifier) }
    }

    /// 探测指定图片文件的基础属性（宽、高、格式、透明通道、字节大小、EXIF 方向）
    static func describe(source url: URL) -> ImageProbe {
        let byteSize = fileByteSize(at: url)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]

        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            let fallbackFormat = url.pathExtension.isEmpty ? "UNKNOWN" : url.pathExtension.uppercased()
            return ImageProbe(
                width: 0,
                height: 0,
                format: fallbackFormat,
                hasAlpha: false,
                byteSize: byteSize,
                orientation: 1
            )
        }

        let format = resolveFormatName(for: source, url: url)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any]

        let rawWidth = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let rawHeight = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = extractOrientation(from: properties)

        // 若 EXIF 方向包含 90°/270° 旋转，宽高按视觉正向对齐
        let isTransposed = (5...8).contains(orientation)
        let width = isTransposed ? rawHeight : rawWidth
        let height = isTransposed ? rawWidth : rawHeight

        let hasAlpha: Bool
        if let alphaFlag = properties?[kCGImagePropertyHasAlpha] as? Bool {
            hasAlpha = alphaFlag
        } else if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions as CFDictionary) {
            hasAlpha = imageHasAlpha(cgImage)
        } else {
            hasAlpha = false
        }

        return ImageProbe(
            width: width,
            height: height,
            format: format,
            hasAlpha: hasAlpha,
            byteSize: byteSize,
            orientation: orientation
        )
    }

    /// 异步启动图片转换任务（立即返回，重计算在后台队列执行）
    func run(
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        lock.lock()
        if finished {
            let cancelled = isCancelled
            lock.unlock()
            if cancelled {
                DispatchQueue.main.async {
                    completion(.failure(ImageError.cancelled))
                }
            }
            return
        }

        if isCancelled {
            finished = true
            lock.unlock()
            DispatchQueue.main.async {
                completion(.failure(ImageError.cancelled))
            }
            return
        }

        if isRunning {
            lock.unlock()
            return
        }

        isRunning = true
        storedCompletion = completion
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.executePipeline(progress: progress)
        }
    }

    /// 取消转换任务（幂等，确保最多触发一次 `.failure(ImageError.cancelled)` 回调）
    func cancel() {
        lock.lock()
        isCancelled = true
        if finished {
            lock.unlock()
            return
        }
        guard let completion = storedCompletion else {
            lock.unlock()
            return
        }
        finished = true
        storedCompletion = nil
        lock.unlock()

        DispatchQueue.main.async {
            completion(.failure(ImageError.cancelled))
        }
    }

    // MARK: - 内部解码、变换与编码管线

    private func executePipeline(progress: @escaping (Double) -> Void) {
        if checkCancellation() { return }
        reportProgress(0.05, on: progress)

        // 1. 校验目标容器是否被当前系统支持（如 WebP / AVIF）
        let supportedTypes = Self.destinationTypeIdentifiers()
        guard supportedTypes.contains(options.container.utTypeIdentifier) else {
            finish(with: .failure(ImageError.unsupported), progress: progress)
            return
        }

        if checkCancellation() { return }
        reportProgress(0.15, on: progress)

        // 2. 创建 CGImageSource 并读取原始属性与方向
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(input as CFURL, sourceOptions as CFDictionary) else {
            finish(with: .failure(ImageError.invalidSource), progress: progress)
            return
        }

        let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any]
        let orientation = Self.extractOrientation(from: rawProperties)

        if checkCancellation() { return }
        reportProgress(0.25, on: progress)

        // 3. 解码全分辨率源位图
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decodedImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
            finish(with: .failure(ImageError.decodeFailed), progress: progress)
            return
        }

        if checkCancellation() { return }
        reportProgress(0.50, on: progress)

        // 4. 应用 EXIF 方向校正、等比缩放、ICC 色彩空间与 Alpha 背景合成
        guard let renderedImage = renderNormalizedImage(from: decodedImage, orientation: orientation) else {
            finish(with: .failure(ImageError.renderFailed), progress: progress)
            return
        }

        if checkCancellation() { return }
        reportProgress(0.75, on: progress)

        // 5. 准备输出目录与编码属性（按需保留元数据并剔除 Orientation）
        let outputDirectory = output.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            finish(with: .failure(ImageError.invalidOutputURL), progress: progress)
            return
        }

        let destinationProperties = buildDestinationProperties(
            from: rawProperties,
            targetWidth: renderedImage.width,
            targetHeight: renderedImage.height
        )

        if checkCancellation() { return }
        reportProgress(0.90, on: progress)

        // 6. 创建 CGImageDestination 并写入目标文件
        guard let destination = CGImageDestinationCreateWithURL(
            output as CFURL,
            options.container.utTypeIdentifier as CFString,
            1,
            nil
        ) else {
            finish(with: .failure(ImageError.destinationCreationFailed), progress: progress)
            return
        }

        CGImageDestinationAddImage(destination, renderedImage, destinationProperties as CFDictionary)

        if checkCancellation() {
            try? FileManager.default.removeItem(at: output)
            return
        }

        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            finish(with: .failure(ImageError.encodeFailed), progress: progress)
            return
        }

        if checkCancellation() {
            try? FileManager.default.removeItem(at: output)
            return
        }

        finish(with: .success(()), progress: progress)
    }

    /// 渲染经过 EXIF 方向校正、等比缩放、色彩空间匹配及透明底色合成后的 CGImage
    private func renderNormalizedImage(from cgImage: CGImage, orientation: Int) -> CGImage? {
        let rawWidth = CGFloat(cgImage.width)
        let rawHeight = CGFloat(cgImage.height)
        guard rawWidth > 0, rawHeight > 0 else { return nil }

        // 计算 EXIF 方向校正后的正向逻辑尺寸
        let isTransposed = (5...8).contains(orientation)
        let orientedWidth = isTransposed ? rawHeight : rawWidth
        let orientedHeight = isTransposed ? rawWidth : rawHeight

        // 计算目标输出尺寸（maxDimension 为 nil 不缩放；否则等比缩至长边不超限、短边至少 1px）
        let targetSize = Self.calculateTargetSize(
            orientedWidth: orientedWidth,
            orientedHeight: orientedHeight,
            maxDimension: options.maxDimension
        )
        let targetWidth = targetSize.width
        let targetHeight = targetSize.height

        // 确定色彩空间：优先保留源图 RGB ICC 配置文件，否则使用 sRGB / 设备 RGB
        let srgbFallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let preferredColorSpace: CGColorSpace
        if let sourceSpace = cgImage.colorSpace, sourceSpace.model == .rgb {
            preferredColorSpace = sourceSpace
        } else {
            preferredColorSpace = srgbFallback
        }

        // 判断输出是否保留 Alpha 通道
        let sourceHasAlpha = Self.imageHasAlpha(cgImage)
        let shouldPreserveAlpha = options.container.supportsAlpha && options.keepAlpha && sourceHasAlpha

        let bitmapInfo: UInt32
        if shouldPreserveAlpha {
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        } else {
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        }

        // 尝试用源 ICC 色彩空间创建位图上下文；若该 ICC 不支持位图绘制则回退至 sRGB
        let context: CGContext
        let activeColorSpace: CGColorSpace
        if let primaryContext = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredColorSpace,
            bitmapInfo: bitmapInfo
        ) {
            context = primaryContext
            activeColorSpace = preferredColorSpace
        } else if let fallbackContext = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgbFallback,
            bitmapInfo: bitmapInfo
        ) {
            context = fallbackContext
            activeColorSpace = srgbFallback
        } else {
            return nil
        }

        context.interpolationQuality = .high
        let canvasRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)

        if shouldPreserveAlpha {
            context.clear(canvasRect)
        } else {
            // 目标不支持 Alpha（如 JPEG/BMP）或关闭保留透明时，使用 backgroundHex 铺底合成，避免黑底
            let bgColor = Self.parseHexColor(options.backgroundHex, targetColorSpace: activeColorSpace)
            context.setFillColor(bgColor)
            context.fill(canvasRect)
        }

        // 先将定向空间映射至目标像素尺寸，再应用 EXIF 方向仿射变换
        let scaleX = CGFloat(targetWidth) / orientedWidth
        let scaleY = CGFloat(targetHeight) / orientedHeight
        context.scaleBy(x: scaleX, y: scaleY)

        let orientationTransform = Self.transformForOrientation(
            orientation,
            rawWidth: rawWidth,
            rawHeight: rawHeight
        )
        context.concatenate(orientationTransform)

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: rawWidth, height: rawHeight))
        return context.makeImage()
    }

    /// 构建写入 CGImageDestination 的属性字典
    private func buildDestinationProperties(
        from rawProperties: [CFString: Any]?,
        targetWidth: Int,
        targetHeight: Int
    ) -> [String: Any] {
        var properties: [String: Any] = [:]

        // 有损格式写入压缩质量
        switch options.container {
        case .jpeg, .heic, .heif, .webp, .avif:
            let clampedQuality = min(max(options.quality, 0.0), 1.0)
            properties[kCGImageDestinationLossyCompressionQuality as String] = clampedQuality
        case .png, .tiff, .bmp:
            break
        }

        if options.keepMetadata, let sourceProps = rawProperties {
            let metadataKeys: [CFString] = [
                kCGImagePropertyExifDictionary,
                kCGImagePropertyTIFFDictionary,
                kCGImagePropertyGPSDictionary,
                kCGImagePropertyIPTCDictionary,
                kCGImagePropertyMakerAppleDictionary,
                kCGImagePropertyJFIFDictionary,
                kCGImagePropertyPNGDictionary,
                kCGImagePropertyHEICSDictionary,
                kCGImageProperty8BIMDictionary,
                kCGImagePropertyDNGDictionary,
                kCGImagePropertyCIFFDictionary
            ]

            for key in metadataKeys {
                if let value = sourceProps[key] {
                    properties[key as String] = value
                }
            }

            // 像素已完成正向旋转，写回前必须删除方向标签防止二次旋转
            properties.removeValue(forKey: kCGImagePropertyOrientation as String)

            if var tiffDict = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiffDict.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
                tiffDict.removeValue(forKey: kCGImagePropertyOrientation as String)
                properties[kCGImagePropertyTIFFDictionary as String] = tiffDict
            }

            if var exifDict = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                if exifDict[kCGImagePropertyExifPixelXDimension as String] != nil {
                    exifDict[kCGImagePropertyExifPixelXDimension as String] = targetWidth
                }
                if exifDict[kCGImagePropertyExifPixelYDimension as String] != nil {
                    exifDict[kCGImagePropertyExifPixelYDimension as String] = targetHeight
                }
                properties[kCGImagePropertyExifDictionary as String] = exifDict
            }
        }

        return properties
    }

    // MARK: - 状态同步与线程安全回调

    private func checkCancellation() -> Bool {
        lock.lock()
        let cancelled = isCancelled || finished
        lock.unlock()
        return cancelled
    }

    private func reportProgress(
        _ rawValue: Double,
        on progress: @escaping (Double) -> Void
    ) {
        let clamped = min(max(rawValue, 0.0), 1.0)
        lock.lock()
        if finished || isCancelled || clamped <= lastProgress {
            lock.unlock()
            return
        }
        lastProgress = clamped
        lock.unlock()

        DispatchQueue.main.async {
            progress(clamped)
        }
    }

    private func finish(
        with result: Result<Void, Error>,
        progress: @escaping (Double) -> Void
    ) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }

        let resolvedResult: Result<Void, Error>
        if isCancelled {
            resolvedResult = .failure(ImageError.cancelled)
        } else {
            resolvedResult = result
        }

        finished = true
        let completion = storedCompletion
        storedCompletion = nil

        let shouldEmitFinalProgress: Bool
        if case .success = resolvedResult, lastProgress < 1.0 {
            lastProgress = 1.0
            shouldEmitFinalProgress = true
        } else {
            shouldEmitFinalProgress = false
        }
        lock.unlock()

        DispatchQueue.main.async {
            if shouldEmitFinalProgress {
                progress(1.0)
            }
            completion?(resolvedResult)
        }
    }

    // MARK: - 色彩、方向与探测辅助工具

    private static func destinationTypeIdentifiers() -> Set<String> {
        guard let identifiers = CGImageDestinationCopyTypeIdentifiers() as? [String] else {
            return []
        }
        return Set(identifiers)
    }

    private static func fileByteSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize {
            return Int64(fileSize)
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let sizeNumber = attributes[.size] as? NSNumber {
            return sizeNumber.int64Value
        }
        return 0
    }

    private static func resolveFormatName(for source: CGImageSource, url: URL) -> String {
        if let uti = CGImageSourceGetType(source) as String? {
            if let container = ImageContainer.allCases.first(where: { $0.utTypeIdentifier == uti }) {
                return container.title
            }
            if let utType = UTType(uti), let ext = utType.preferredFilenameExtension {
                return ext.uppercased()
            }
            return uti
        }
        return url.pathExtension.isEmpty ? "UNKNOWN" : url.pathExtension.uppercased()
    }

    private static func extractOrientation(from properties: [CFString: Any]?) -> Int {
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int,
           (1...8).contains(orientation) {
            return orientation
        }
        if let tiffDict = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffOrientation = tiffDict[kCGImagePropertyTIFFOrientation] as? Int,
           (1...8).contains(tiffOrientation) {
            return tiffOrientation
        }
        return 1
    }

    private static func imageHasAlpha(_ cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
    }

    private static func calculateTargetSize(
        orientedWidth: CGFloat,
        orientedHeight: CGFloat,
        maxDimension: CGFloat?
    ) -> (width: Int, height: Int) {
        guard let maxDim = maxDimension, maxDim > 0 else {
            return (
                width: max(1, Int(orientedWidth.rounded())),
                height: max(1, Int(orientedHeight.rounded()))
            )
        }

        let longest = max(orientedWidth, orientedHeight)
        guard longest > maxDim else {
            return (
                width: max(1, Int(orientedWidth.rounded())),
                height: max(1, Int(orientedHeight.rounded()))
            )
        }

        let scale = maxDim / longest
        let maxAllowedPixels = max(1, Int(floor(maxDim)))
        let scaledWidth = min(maxAllowedPixels, max(1, Int((orientedWidth * scale).rounded())))
        let scaledHeight = min(maxAllowedPixels, max(1, Int((orientedHeight * scale).rounded())))
        return (width: scaledWidth, height: scaledHeight)
    }

    /// 生成将原始像素坐标（CoreGraphics 左下角原点）映射至正向视觉空间的仿射变换
    private static func transformForOrientation(
        _ orientation: Int,
        rawWidth: CGFloat,
        rawHeight: CGFloat
    ) -> CGAffineTransform {
        switch orientation {
        case 2: // 水平镜像
            return CGAffineTransform(translationX: rawWidth, y: 0)
                .scaledBy(x: -1, y: 1)
        case 3: // 旋转 180°
            return CGAffineTransform(translationX: rawWidth, y: rawHeight)
                .rotated(by: .pi)
        case 4: // 垂直镜像
            return CGAffineTransform(translationX: 0, y: rawHeight)
                .scaledBy(x: 1, y: -1)
        case 5: // 主对角线镜像（逆时针 90° + 水平翻转）
            return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: rawHeight, ty: rawWidth)
        case 6: // 顺时针旋转 90°
            return CGAffineTransform(translationX: 0, y: rawWidth)
                .rotated(by: -.pi / 2)
        case 7: // 副对角线镜像（顺时针 90° + 水平翻转）
            return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: // 逆时针旋转 90°
            return CGAffineTransform(translationX: rawHeight, y: 0)
                .rotated(by: .pi / 2)
        default: // 1: 标准正向
            return .identity
        }
    }

    /// 解析十六进制背景颜色字符串（支持 #RGB / #RRGGBB / #RRGGBBAA），异常时默认白色
    private static func parseHexColor(_ hex: String, targetColorSpace: CGColorSpace) -> CGColor {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")

        var r: CGFloat = 1.0
        var g: CGFloat = 1.0
        var b: CGFloat = 1.0
        var a: CGFloat = 1.0

        var hexValue: UInt64 = 0
        if Scanner(string: cleaned).scanHexInt64(&hexValue) {
            switch cleaned.count {
            case 3:
                r = CGFloat((hexValue >> 8) & 0xF) / 15.0
                g = CGFloat((hexValue >> 4) & 0xF) / 15.0
                b = CGFloat(hexValue & 0xF) / 15.0
            case 6:
                r = CGFloat((hexValue >> 16) & 0xFF) / 255.0
                g = CGFloat((hexValue >> 8) & 0xFF) / 255.0
                b = CGFloat(hexValue & 0xFF) / 255.0
            case 8:
                r = CGFloat((hexValue >> 24) & 0xFF) / 255.0
                g = CGFloat((hexValue >> 16) & 0xFF) / 255.0
                b = CGFloat((hexValue >> 8) & 0xFF) / 255.0
                a = CGFloat(hexValue & 0xFF) / 255.0
            default:
                break
            }
        }

        let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let components = [r, g, b, a]
        if let srgbColor = CGColor(colorSpace: srgbSpace, components: components) {
            return srgbColor.converted(to: targetColorSpace, intent: .defaultIntent, options: nil) ?? srgbColor
        }
        return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [1.0, 1.0, 1.0, 1.0])!
    }
}