//
//  JobsView.swift
//  FormatForge
//
//  任务页：进度、结果、分享与重试。
//

import SwiftUI
import UIKit

struct JobsView: View {
    @EnvironmentObject private var jobs: JobStore
    @EnvironmentObject private var settings: AppSettings

    @State private var shareURL: URL?
    @State private var toast: String?

    private struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var shareItem: ShareItem?

    var body: some View {
        NavigationView {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        header

                        if jobs.jobs.isEmpty {
                            GlassCard {
                                EmptyStateView(symbol: "square.stack.3d.down.right",
                                               title: "队列是空的",
                                               message: "在「转换」页选择素材和目标格式，任务会在这里排队执行。")
                            }
                        } else {
                            ForEach(jobs.jobs) { job in
                                JobRow(job: job,
                                       onCancel: { jobs.cancel(job.id) },
                                       onRetry: { jobs.retry(job.id) },
                                       onRemove: { jobs.remove(job.id) },
                                       onShare: { shareItem = ShareItem(url: job.outputURL) },
                                       onSaveToPhotos: { saveToPhotos(job) })
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarTitle("")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if jobs.jobs.contains(where: { $0.status.isFinished }) {
                        Button("清理") {
                            jobs.clearFinished()
                        }
                        .foregroundColor(Theme.textSecondary)
                    }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityView(items: [item.url])
            }
            .overlay(alignment: .bottom) {
                if let toast = toast {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(
                            Capsule().fill(Theme.cardRaised)
                        )
                        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("任务")
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(Theme.textPrimary)
            Text("串行执行，进度实时更新；切换 App 不会中断正在进行的转换。")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func saveToPhotos(_ job: ConversionJob) {
        let url = job.outputURL
        PhotoLibrary.saveVideo(at: url) { success in
            showToast(success ? "已保存到相册" : "保存失败，请检查相册权限")
            _ = settings
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toast == text {
                withAnimation(.easeIn(duration: 0.2)) { toast = nil }
            }
        }
    }
}

// MARK: - 任务行

private struct JobRow: View {
    var job: ConversionJob
    var onCancel: () -> Void
    var onRetry: () -> Void
    var onRemove: () -> Void
    var onShare: () -> Void
    var onSaveToPhotos: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(statusColor.opacity(0.14))
                    Image(systemName: job.request.kind.symbolName)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(statusColor)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(job.outputName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("\(job.inputName) · \(job.request.summary)")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !job.message.isEmpty {
                        Text(job.message)
                            .font(.system(size: 11))
                            .foregroundColor(job.status == .failed ? Theme.danger : Theme.textSecondary)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 4)

                Menu {
                    switch job.status {
                    case .queued:
                        Button(action: onCancel) { Label("取消", systemImage: "xmark.circle") }
                    case .running:
                        Button(action: onCancel) { Label("停止", systemImage: "stop.circle") }
                    case .completed:
                        Button(action: onShare) { Label("分享 / 存储到文件", systemImage: "square.and.arrow.up") }
                        if job.request.kind != .audio {
                            Button(action: onSaveToPhotos) { Label("保存到相册", systemImage: "photo.badge.plus") }
                        }
                        Button(role: .destructive, action: onRemove) { Label("删除结果", systemImage: "trash") }
                    default:
                        Button(action: onRetry) { Label("重试", systemImage: "arrow.clockwise") }
                        Button(role: .destructive, action: onRemove) { Label("删除", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                        .frame(width: 30, height: 30)
                }
            }

            if job.status == .running || job.status == .queued {
                progressBar
            }

            HStack(spacing: 8) {
                statusPill
                Spacer()
                if let finishedAt = job.finishedAt {
                    Text(TimeFormatter.date(finishedAt))
                        .font(.system(size: 10))
                        .foregroundColor(Theme.textTertiary)
                }
                if job.outputBytes > 0 {
                    Text(SizeFormatter.format(job.outputBytes))
                        .font(.system(size: 10))
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.stroke, lineWidth: 1)
        )
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(AnyShapeStyle(Theme.accentGradient))
                    .frame(width: max(4, geometry.size.width * CGFloat(job.status == .queued ? 0.02 : job.progress)))
            }
        }
        .frame(height: 5)
    }

    private var statusPill: some View {
        HStack(spacing: 4) {
            if job.status == .running {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: statusColor))
                    .scaleEffect(0.55)
                    .frame(width: 10, height: 10)
            } else {
                Image(systemName: job.status.symbolName)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(job.status.title)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundColor(statusColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(statusColor.opacity(0.12)))
    }

    private var statusColor: Color {
        switch job.status {
        case .queued: return Theme.textSecondary
        case .running: return Theme.accent
        case .completed: return Theme.mint
        case .failed: return Theme.danger
        case .cancelled: return Theme.textTertiary
        }
    }
}
