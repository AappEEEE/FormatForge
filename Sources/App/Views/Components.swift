//
//  Components.swift
//  FormatForge
//
//  参数控件：选项方块、分段选择、裁剪滑块。
//

import SwiftUI

// MARK: - 图片尺寸档位

/// 图片最长边的缩放档位。原始尺寸用 0 表示，方便 Codable 与 UI 双向映射。
enum ImageSizeOption: Int, CaseIterable, Identifiable {
    case original = 0
    case px4096 = 4096
    case px2048 = 2048
    case px1024 = 1024

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .original: return "原尺寸"
        case .px4096: return "4096"
        case .px2048: return "2048"
        case .px1024: return "1024"
        }
    }

    /// nil 表示不缩放。
    var limit: CGFloat? {
        self == .original ? nil : CGFloat(rawValue)
    }

    init(limit: CGFloat?) {
        guard let limit = limit else {
            self = .original
            return
        }
        self = ImageSizeOption(rawValue: Int(limit.rounded())) ?? .original
    }
}

// MARK: - 实况时长档位

/// 实况照片的短片时长。Apple 默认 3 秒，1–5 秒都能被系统识别。
enum LivePhotoDuration: Double, CaseIterable, Identifiable {
    case one = 1.0
    case oneHalf = 1.5
    case two = 2.0
    case twoHalf = 2.5
    case three = 3.0
    case four = 4.0
    case five = 5.0

    var id: Double { rawValue }

    var title: String {
        String(format: "%gs", rawValue)
    }

    /// 把任意秒数吸附到最近的档位，保证 UI 选中态与数据一致。
    static func nearest(_ value: Double) -> LivePhotoDuration {
        allCases.min(by: { abs($0.rawValue - value) < abs($1.rawValue - value) }) ?? .three
    }
}

// MARK: - 选项方块

struct OptionTile: View {
    var title: String
    var subtitle: String?
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(selected ? .white : Theme.textPrimary)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(selected ? Color.white.opacity(0.75) : Theme.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.cardRaised))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? Color.white.opacity(0.22) : Theme.stroke, lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 横排 chips

struct ChipRow<Item: Hashable>: View {
    var title: String
    var items: [Item]
    var label: (Item) -> String
    @Binding var selection: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        let isSelected = item == selection
                        Button {
                            selection = item
                        } label: {
                            Text(label(item))
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .foregroundColor(isSelected ? Theme.background : Theme.textPrimary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule().fill(isSelected ? AnyShapeStyle(Color.white) : AnyShapeStyle(Theme.cardRaised))
                                )
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }
}

// MARK: - 参数编辑器

struct ConversionOptionsEditor: View {
    @Binding var request: ConversionRequest
    var duration: Double

    private var endLimit: Double {
        duration > 0.5 ? duration : 0
    }

    private var canTrim: Bool { endLimit > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            kindPicker

            switch request.kind {
            case .video:
                videoOptions
            case .audio:
                audioOptions
            case .image:
                imageOptions
            case .gif:
                gifOptions
            case .livePhoto:
                livePhotoOptions
            }

            if canTrim {
                trimSection
            }
        }
    }

    // MARK: 种类

    private var kindPicker: some View {
        HStack(spacing: 8) {
            ForEach(OutputKind.allCases) { kind in
                let selected = request.kind == kind
                Button {
                    request.kind = kind
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: kind.symbolName)
                            .font(.system(size: 17, weight: .medium))
                        Text(kind.title)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.cardRaised))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? Color.white.opacity(0.2) : Theme.stroke, lineWidth: 1)
                    )
                    .foregroundColor(selected ? .white : Theme.textSecondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    // MARK: 视频

    private var videoOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChipRow(title: "容器格式",
                    items: VideoContainer.allCases,
                    label: { $0.title },
                    selection: $request.videoContainer)

            VStack(alignment: .leading, spacing: 8) {
                Text("输出分辨率")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(VideoPreset.allCases) { preset in
                        OptionTile(title: preset.title,
                                   subtitle: nil,
                                   selected: request.videoPreset == preset) {
                            request.videoPreset = preset
                        }
                    }
                }
                Text(request.videoPreset.detail)
                    .font(.system(size: 11))
                    .foregroundColor(request.videoPreset == .copy ? Theme.mint : Theme.textTertiary)
            }

            Toggle(isOn: $request.removeAudio) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("移除音轨")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                    Text("输出纯画面视频，体积更小")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }
            .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
        }
    }

    // MARK: 音频

    private var audioOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChipRow(title: "音频格式",
                    items: AudioContainer.allCases,
                    label: { $0.title },
                    selection: $request.audioContainer)

            if request.audioContainer == .m4a {
                ChipRow(title: "码率",
                        items: [96_000, 128_000, 192_000, 256_000, 320_000],
                        label: { "\($0 / 1000) kbps" },
                        selection: $request.audioBitrate)
            }

            ChipRow(title: "采样率",
                    items: [22_050, 44_100, 48_000],
                    label: { "\($0 / 1000) kHz" },
                    selection: $request.audioSampleRate)

            ChipRow(title: "声道",
                    items: AudioChannelMode.allCases,
                    label: { $0.title },
                    selection: $request.audioChannels)

            Text(request.audioContainer.detail)
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
        }
    }

    // MARK: GIF

    private var gifOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChipRow(title: "帧率",
                    items: [6, 8, 10, 12, 15, 20],
                    label: { "\($0) fps" },
                    selection: $request.gifFPS)

            ChipRow(title: "宽度",
                    items: [240, 320, 480, 640, 800],
                    label: { "\($0) px" },
                    selection: $request.gifWidth)

            Text("帧率越高越流畅，文件也越大；宽度 320–480 适合聊天表情包。")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
        }
    }

    // MARK: 图片

    private var imageOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChipRow(title: "图片格式",
                    items: ImageExporter.supportedContainers.isEmpty ? ImageContainer.allCases : ImageExporter.supportedContainers,
                    label: { $0.title },
                    selection: Binding(get: { request.image.container },
                                       set: { request.image.container = $0 }))

            Text(request.image.container.detail)
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)

            if request.image.container.isLossy {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("质量")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.textSecondary)
                        Spacer()
                        Text("\(Int((request.image.quality * 100).rounded()))%")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.accent)
                    }
                    Slider(value: Binding(get: { request.image.quality },
                                          set: { request.image.quality = $0 }),
                           in: 0.3...1.0)
                        .tint(Theme.accent)
                }
            }

            ChipRow(title: "最大长边",
                    items: ImageSizeOption.allCases,
                    label: { $0.title },
                    selection: Binding(get: { ImageSizeOption(limit: request.image.maxDimension) },
                                       set: { request.image.maxDimension = $0.limit }))

            Toggle(isOn: Binding(get: { request.image.keepAlpha },
                                 set: { request.image.keepAlpha = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留透明通道")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                    Text(request.image.container.supportsAlpha
                         ? "PNG / HEIC / TIFF / WebP 支持透明"
                         : "当前格式不支持透明，会自动铺底色")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }
            .disabled(!request.image.container.supportsAlpha)
            .opacity(request.image.container.supportsAlpha ? 1 : 0.5)

            Toggle(isOn: Binding(get: { request.image.keepMetadata },
                                 set: { request.image.keepMetadata = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留 EXIF / GPS")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                    Text("关掉可以去掉拍摄地点与设备信息")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }

    // MARK: 实况照片

    private var livePhotoOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("实况照片 = 一张静帧 + 一段短片。设成锁屏壁纸时系统从静帧起播，静帧位置留在 0 秒才不会跳帧。")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            ChipRow(title: "实况时长",
                    items: LivePhotoDuration.allCases,
                    label: { $0.title },
                    selection: Binding(get: { LivePhotoDuration.nearest(request.livePhoto.duration) },
                                       set: { request.livePhoto.duration = $0.rawValue }))

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("起始位置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.textSecondary)
                    Spacer()
                    Text(TimeFormatter.clock(request.livePhoto.startTime))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.accent)
                }
                Slider(value: Binding(get: { request.livePhoto.startTime },
                                      set: { request.livePhoto.startTime = $0 }),
                       in: 0...max(0.5, endLimit - request.livePhoto.duration))
                    .tint(Theme.accent)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("静帧位置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.textSecondary)
                    Spacer()
                    Text(String(format: "%.1fs", request.livePhoto.stillTime))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(request.livePhoto.stillTime < 0.05 ? Theme.mint : Theme.amber)
                }
                Slider(value: Binding(get: { request.livePhoto.stillTime },
                                      set: { request.livePhoto.stillTime = $0 }),
                       in: 0...max(0.1, request.livePhoto.duration - 0.1))
                    .tint(Theme.accent)
                Text(request.livePhoto.stillTime < 0.05
                     ? "静帧与播放首帧对齐，适合做锁屏壁纸"
                     : "静帧不在首帧，壁纸解锁时会先闪一下再动")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }

            ChipRow(title: "壁纸尺寸",
                    items: ["不启用"] + WallpaperPreset.allCases.map { $0.title },
                    label: { $0 },
                    selection: Binding(get: { request.livePhotoWallpaperPreset?.title ?? "不启用" },
                                       set: { title in
                                           request.livePhotoWallpaperPreset = WallpaperPreset.allCases.first { $0.title == title }
                                       }))

            if request.livePhotoWallpaperPreset != nil {
                ChipRow(title: "壁纸适配",
                        items: WallpaperFit.allCases.map { $0.title },
                        label: { $0 },
                        selection: Binding(get: { (request.livePhotoWallpaperFit ?? .fill).title },
                                           set: { title in
                                               request.livePhotoWallpaperFit = WallpaperFit.allCases.first { $0.title == title }
                                           }))
                Text("壁纸模式会重编码成竖屏满屏、把静帧钉在首帧，锁屏解锁时不再跳帧。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.mint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ChipRow(title: "静帧格式",
                    items: StillFormat.allCases,
                    label: { $0.title },
                    selection: Binding(get: { request.livePhoto.stillFormat },
                                       set: { request.livePhoto.stillFormat = $0 }))

            ChipRow(title: "静帧长边",
                    items: ImageSizeOption.allCases,
                    label: { $0.title },
                    selection: Binding(get: { ImageSizeOption(limit: request.livePhoto.maxDimension) },
                                       set: { request.livePhoto.maxDimension = $0.limit }))

            Toggle(isOn: Binding(get: { request.livePhoto.keepOriginalAudio },
                                 set: { request.livePhoto.keepOriginalAudio = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留原声")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                    Text("壁纸不播声音，但相册里长按会播")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }

    // MARK: 裁剪

    private var trimSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("裁剪区间")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
                Button {
                    request.trimStart = 0
                    request.trimEnd = nil
                } label: {
                    Text("重置")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.accent)
                }
            }

            HStack {
                Text("起点")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: 32, alignment: .leading)
                Slider(value: Binding(get: { min(request.trimStart, endLimit) },
                                      set: { newValue in
                                        request.trimStart = max(0, min(newValue, endLimit - 0.5))
                                        if let end = request.trimEnd, end <= request.trimStart + 0.5 {
                                            request.trimEnd = min(endLimit, request.trimStart + 0.5)
                                        }
                                      }),
                       in: 0...max(1, endLimit - 0.5))
                    .accentColor(Theme.accent)
                Text(TimeFormatter.clock(request.trimStart))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(Theme.textPrimary)
                    .frame(width: 52, alignment: .trailing)
            }

            HStack {
                Text("终点")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: 32, alignment: .leading)
                Slider(value: Binding(get: { min(request.trimEnd ?? endLimit, endLimit) },
                                      set: { newValue in
                                        let value = max(request.trimStart + 0.5, min(newValue, endLimit))
                                        request.trimEnd = value >= endLimit - 0.01 ? nil : value
                                      }),
                       in: 0...max(1, endLimit))
                    .accentColor(Theme.violet)
                Text(TimeFormatter.clock(request.trimEnd ?? endLimit))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(Theme.textPrimary)
                    .frame(width: 52, alignment: .trailing)
            }

            Text("裁剪后时长 \(TimeFormatter.clock(clipDuration))")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
        }
    }

    private var clipDuration: Double {
        guard duration > 0 else { return 0 }
        let start = min(request.trimStart, duration)
        let end = min(request.trimEnd ?? duration, duration)
        return max(0, end - start)
    }
}
