//
//  RootView.swift
//  FormatForge
//
//  三个标签页：转换 / 任务 / 设置。
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var jobs: JobStore
    @EnvironmentObject private var settings: AppSettings

    @State private var autoSaved: Set<UUID> = []

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("转换", systemImage: "arrow.left.arrow.right")
                }

            JobsView()
                .tabItem {
                    Label("任务", systemImage: jobs.activeCount > 0 ? "bolt.horizontal.circle.fill" : "square.stack.3d.down.right")
                }

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "slider.horizontal.3")
                }
        }
        .accentColor(Theme.accent)
        .onReceive(jobs.$jobs) { list in
            handleFinished(list)
        }
    }

    /// 完成后按设置自动保存到相册（音频结果不写入相册）。
    private func handleFinished(_ list: [ConversionJob]) {
        guard settings.autoSaveToPhotos else { return }
        for job in list where job.status == .completed {
            guard !autoSaved.contains(job.id) else { continue }
            autoSaved.insert(job.id)
            guard job.request.kind != .audio else { continue }

            // 实况照片必须成对写入，单独写视频会丢掉静帧。
            if job.request.kind == .livePhoto {
                let still = job.outputURL.deletingPathExtension()
                    .appendingPathExtension(job.request.livePhoto.stillFormat.fileExtension)
                LivePhotoSaver.save(still: still, video: job.outputURL) { _ in }
                continue
            }

            PhotoLibrary.saveVideo(at: job.outputURL) { _ in }
        }
    }
}
