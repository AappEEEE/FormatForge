//
//  FormatSheet.swift
//  FormatForge
//
//  单文件/批量转换的参数面板。
//

import SwiftUI

struct FormatSheet: View {
    var files: [MediaFile]
    var onConfirm: (ConversionRequest) -> Void

    @State private var request: ConversionRequest
    @State private var report: ContainerReport?
    @State private var sourceInfo: MediaInfo?
    @Environment(\.presentationMode) private var presentationMode

    init(files: [MediaFile], initial: ConversionRequest, onConfirm: @escaping (ConversionRequest) -> Void) {
        self.files = files
        self.onConfirm = onConfirm
        var start = initial
        if let first = files.first {
            if first.kind == .audio {
                start.kind = .audio
            } else if first.kind == .gif {
                start.kind = .gif
            } else if start.kind == .gif && first.kind != .gif {
                start.kind = .video
            }
        }
        _request = State(initialValue: start)
    }

    private var sourceDuration: Double {
        let durations = files.map { $0.duration }.filter { $0 > 0 }
        return durations.max() ?? 0
    }

    private var clipDuration: Double {
        guard sourceDuration > 0 else { return 0 }
        let start = min(request.trimStart, sourceDuration)
        let end = min(request.trimEnd ?? sourceDuration, sourceDuration)
        return max(0, end - start)
    }

    private var estimatedBytes: Int64 {
        let seconds = clipDuration > 0 ? clipDuration : sourceDuration
        guard seconds > 0 else { return 0 }
        switch request.kind {
        case .video:
            if request.videoPreset == .copy {
                // 原样封装不改变码流，输出体积基本等于源文件。
                return files.reduce(Int64(0)) { partial, file in
                    let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path)
                    return partial + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
                }
            }
            let audioBitrate = request.removeAudio ? 0 : 128_000
            return QualityEstimate.bytes(duration: seconds,
                                         bitrate: request.videoPreset.estimatedBitrate * files.count,
                                         audioBitrate: audioBitrate * files.count)
        case .audio:
            if request.audioContainer == .m4a {
                return QualityEstimate.bytes(duration: seconds * Double(files.count),
                                             bitrate: 0,
                                             audioBitrate: request.audioBitrate)
            }
            let bytesPerSecond = Double(request.audioSampleRate) * Double(request.audioChannels.channelCount) * 2
            return Int64(bytesPerSecond * seconds * Double(files.count))
        case .image:
            // 按源文件体积粗估：有损格式约 0.7 倍，无损格式基本等于原体积。
            let factor: Double = request.image.container.isLossy ? 0.7 : 1.0
            let total = files.reduce(Int64(0)) { partial, file in
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path)
                return partial + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
            }
            return Int64(Double(total) * factor)
        case .gif:
            let frames = seconds * Double(request.gifFPS)
            let perFrame = Double(request.gifWidth) * Double(request.gifWidth) * 0.05
            return Int64(frames * perFrame * Double(files.count))
        case .livePhoto:
            // 视频码率按 6 Mbps 估，静帧按长边平方估，两者相加。
            let video = request.livePhoto.duration * 6_000_000 / 8
            let side = Double(request.livePhoto.maxDimension ?? 1600)
            let still = side * side * 0.12
            return Int64((video + still) * Double(files.count))
        }
    }

    private var outputName: String {
        guard let first = files.first else { return "" }
        let base = files.count > 1 ? "\(first.baseName) 等 \(files.count) 个" : first.baseName
        return "\(base)-\(request.shortTag).\(request.fileExtension)"
    }

    /// 这次转换会走哪个引擎（纯计算，不碰磁盘）。
    private var enginePlan: EnginePlan {
        let playable = (sourceInfo?.hasVideo ?? false) || (sourceInfo?.hasAudio ?? false)
        return EngineRouter.plan(for: request, sourceIsPlayable: playable)
    }

    private var engineWarning: String? {
        EngineRouter.warning(for: request)
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    header

                    if let report = report, request.kind == .video, request.videoPreset != .copy {
                        ContainerDiagnosisCard(report: report) {
                            request.videoPreset = .copy
                        }
                    }

                    EngineStatusCard(plan: enginePlan, warning: engineWarning)

                    GlassCard {
                        ConversionOptionsEditor(request: $request, duration: sourceDuration)
                    }

                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("输出预览")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Theme.textSecondary)
                                Spacer()
                                Text(request.summary)
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.textTertiary)
                            }
                            Text(outputName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Theme.textPrimary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            if estimatedBytes > 0 {
                                Text("预计体积约 \(SizeFormatter.format(estimatedBytes))")
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.mint)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider().background(Theme.stroke)
                HStack(spacing: 12) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Text("取消")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .frame(width: 76)
                            .padding(.vertical, 15)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Theme.cardRaised)
                            )
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button {
                        onConfirm(request)
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Text(files.count > 1 ? "开始转换 · \(files.count) 个文件" : "开始转换")
                    }
                    .buttonStyle(PrimaryButtonStyle(enabled: enginePlan.isFeasible))
                    .disabled(!enginePlan.isFeasible)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(Theme.background.opacity(0.96))
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: inspectContainer)
    }

    /// 只在单个视频文件时做容器体检，结果用来提示「这文件为什么打不开」。
    private func inspectContainer() {
        guard let first = files.first else { return }
        let url = first.url
        let needsReport = files.count == 1 && first.kind == .video
        DispatchQueue.global(qos: .userInitiated).async {
            let info = MediaProbe.info(for: url)
            let result = needsReport ? ContainerDoctor.inspect(url: url) : nil
            DispatchQueue.main.async {
                self.sourceInfo = info
                self.report = result
            }
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            if let first = files.first {
                MediaThumbnail(file: first, width: 62, height: 62)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(files.count > 1 ? "\(files.first?.name ?? "素材") 等 \(files.count) 个" : (files.first?.name ?? "素材"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if sourceDuration > 0 {
                        Text(TimeFormatter.clock(sourceDuration))
                    }
                    if let first = files.first, !first.resolutionText.isEmpty {
                        Text(first.resolutionText)
                    }
                    Text(files.first?.kind.title ?? "素材")
                }
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 容器体检卡片

/// 解释「这个文件为什么 iOS 打不开」，并在可以无损修复时给出一个按钮。
struct ContainerDiagnosisCard: View {
    var report: ContainerReport
    var onUseCopy: () -> Void

    private var tint: Color {
        if report.isHealthy { return Theme.mint }
        return report.canRepairWithoutReencoding ? Theme.amber : Theme.danger
    }

    private var icon: String {
        if report.isHealthy { return "checkmark.seal" }
        return report.canRepairWithoutReencoding ? "wand.and.stars" : "exclamationmark.triangle"
    }

    var body: some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tint)
                    Text(report.headline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 6)
                    Text("\(report.videoCodecLabel) · \(report.audioCodecLabel)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(Theme.textTertiary)
                }

                Text(report.advice)
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !report.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.issues.prefix(3)) { issue in
                            HStack(alignment: .top, spacing: 7) {
                                Circle()
                                    .fill(tint.opacity(0.9))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(Theme.textPrimary)
                                    Text(issue.detail)
                                        .font(.system(size: 11))
                                        .foregroundColor(Theme.textTertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }

                if report.canRepairWithoutReencoding {
                    Button {
                        onUseCopy()
                    } label: {
                        Label("切到原样封装", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(GlassButtonStyle(compact: true))
                }
            }
        }
    }
}

// MARK: - 引擎状态卡片

/// 让用户在点「开始转换」之前就知道会走哪个引擎、可能踩什么坑。
struct EngineStatusCard: View {
    var plan: EnginePlan
    var warning: String?

    private var tint: Color {
        if !plan.isFeasible { return Theme.danger }
        if warning != nil { return Theme.amber }
        return Theme.mint
    }

    private var statusText: String {
        if !plan.isFeasible { return "不可用" }
        return warning == nil ? "就绪" : "注意"
    }

    var body: some View {
        GlassCard(padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: plan.engine.symbolName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(tint)
                    Text(plan.badge)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 6)
                    Text(statusText)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous).fill(tint.opacity(0.14))
                        )
                }

                Text(plan.note)
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let warning {
                    Text(warning)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !plan.isFeasible && !plan.engine.unavailableHint.isEmpty {
                    Text(plan.engine.unavailableHint)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

