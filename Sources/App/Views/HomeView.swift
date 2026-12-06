//
//  HomeView.swift
//  FormatForge
//
//  首页：导入素材、批量选择、进入转换参数。
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI
import Photos

struct HomeView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var jobs: JobStore
    @EnvironmentObject private var settings: AppSettings

    @State private var showFilePicker = false
    @State private var showPhotoPicker = false
    @State private var showLivePhotoPicker = false
    @State private var livePhotoImporter: LivePhotoImporter?
    @State private var sheetTarget: SheetTarget?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var toast: String?

    private enum SheetTarget: Identifiable {
        case single(MediaFile)
        case batch([MediaFile])

        var id: String {
            switch self {
            case .single(let file): return file.id.uuidString
            case .batch(let files): return "batch-\(files.count)-\(files.first?.id.uuidString ?? "")"
            }
        }

        var files: [MediaFile] {
            switch self {
            case .single(let file): return [file]
            case .batch(let files): return files
            }
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        header

                        if library.importing {
                            importingBanner
                        }

                        importRow

                        if jobs.activeCount > 0 || jobs.pendingCount > 0 {
                            queueBanner
                        }

                        fileList
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }

                if let toast = toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.textPrimary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Theme.cardRaised))
                            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
                            .padding(.bottom, 96)
                            .transition(.opacity)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarTitle("")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !library.files.isEmpty {
                        Button(selecting ? "完成" : "选择") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                selecting.toggle()
                                if !selecting { selection.removeAll() }
                            }
                        }
                        .foregroundColor(Theme.accent)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    selectionBar
                }
            }
            .sheet(isPresented: $showFilePicker) {
                DocumentPicker(types: [.movie, .audio, .audiovisualContent, .image, .data],
                               allowsMultiple: true) { urls in
                    guard !urls.isEmpty else { return }
                    library.importFiles(at: urls) { imported in
                        if imported.isEmpty {
                            showToast("导入失败，请换一个文件试试")
                        } else {
                            showToast("已导入 \(imported.count) 个文件")
                        }
                    }
                }
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPicker(filter: .any(of: [.videos, .images]), selectionLimit: 0) { results in
                    importPhotoResults(results)
                }
            }
            .sheet(isPresented: $showLivePhotoPicker) {
                LivePhotoPicker(selectionLimit: 0) { assets in
                    importLivePhotoAssets(assets)
                }
            }
            .sheet(item: $sheetTarget) { target in
                FormatSheet(files: target.files, initial: settings.defaultRequest) { request in
                    startConversion(files: target.files, request: request)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear { library.refresh() }
    }

    // MARK: 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
                Text("格式转换")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(Theme.textPrimary)
                Spacer()
            }
            Text("视频、音频、GIF 互转的本地工厂，转换全程离线完成。")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
        }
        .padding(.top, 8)
    }

    private var importingBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: Theme.accent))
                .scaleEffect(0.85)
            Text("正在导入素材…")
                .font(.system(size: 13))
                .foregroundColor(Theme.textSecondary)
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card)
        )
    }

    private var importRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    showFilePicker = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                        Text("从文件导入")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(SoftButtonStyle())

                Button {
                    showPhotoPicker = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle")
                        Text("从相册导入")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(SoftButtonStyle())
            }

            Button {
                showLivePhotoPicker = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "livephoto")
                    Text("导入实况照片（可再转成普通视频）")
                        .font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle())
        }
    }

    @ViewBuilder
    private var queueBanner: some View {
        if let running = jobs.runningJob {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0.02, running.progress)))
                        .stroke(Theme.accentGradient, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text("正在转换")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Text(running.outputName)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text("\(Int(running.progress * 100))%")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundColor(Theme.accent)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.stroke, lineWidth: 1)
            )
        } else if jobs.pendingCount > 0 {
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .foregroundColor(Theme.amber)
                Text("队列中还有 \(jobs.pendingCount) 个任务等待执行")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            )
        }
    }

    // MARK: 素材列表

    @ViewBuilder
    private var fileList: some View {
        if library.files.isEmpty {
            GlassCard {
                EmptyStateView(symbol: "tray.and.arrow.down",
                               title: "还没有素材",
                               message: "从「文件」或相册导入视频、音频，选好目标格式就能开始转换。")
            }
        } else {
            VStack(spacing: 10) {
                HStack {
                    SectionHeader(title: "素材库", subtitle: "\(library.files.count) 个文件 · 点击选择输出格式")
                    Spacer()
                }
                ForEach(library.files) { file in
                    Button {
                        if selecting {
                            toggleSelection(file)
                        } else {
                            sheetTarget = .single(file)
                        }
                    } label: {
                        FileCard(file: file,
                                 isSelecting: selecting,
                                 isSelected: selection.contains(file.id))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .contextMenu {
                        Button {
                            sheetTarget = .single(file)
                        } label: {
                            Label("转换格式", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button {
                            UIPasteboard.general.string = file.name
                        } label: {
                            Label("复制文件名", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            library.delete(file)
                            selection.remove(file.id)
                            showToast("已删除素材")
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private var selectionBar: some View {
        VStack(spacing: 0) {
            Divider().background(Theme.stroke)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selection.count) 项")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Text("批量使用默认参数转换")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
                Spacer()
                Button {
                    let picked = library.files.filter { selection.contains($0.id) }
                    guard !picked.isEmpty else { return }
                    sheetTarget = .batch(picked)
                } label: {
                    Text("转换")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(AnyShapeStyle(Theme.accentGradient))
                        )
                }
                .buttonStyle(PlainButtonStyle())
                .opacity(selection.isEmpty ? 0.4 : 1)
                .disabled(selection.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.background.opacity(0.97))
        }
    }

    // MARK: 动作

    private func toggleSelection(_ file: MediaFile) {
        if selection.contains(file.id) {
            selection.remove(file.id)
        } else {
            selection.insert(file.id)
        }
    }

    private func startConversion(files: [MediaFile], request: ConversionRequest) {
        guard !files.isEmpty else { return }
        var newJobs: [ConversionJob] = []
        for file in files {
            var target = request
            if file.kind == .audio && target.kind == .video {
                target.kind = .audio
            }
            let output = library.outputURL(for: file, request: target)
            newJobs.append(ConversionJob(inputPath: file.url.path,
                                         inputName: file.name,
                                         outputPath: output.path,
                                         outputName: output.lastPathComponent,
                                         request: target,
                                         sourceDuration: file.duration))
        }
        jobs.enqueue(newJobs)
        showToast("已加入队列：\(newJobs.count) 个任务")
        withAnimation(.easeInOut(duration: 0.18)) {
            selecting = false
        }
        selection.removeAll()
    }

    /// 导入相册里的实况照片：把配对资源导出到素材目录，视频作为素材入库。
    private func importLivePhotoAssets(_ assets: [PHAsset]) {
        guard !assets.isEmpty else { return }
        let importer = LivePhotoImporter(assets: assets, destination: library.mediaDirectory)
        livePhotoImporter = importer
        library.importing = true

        importer.run(progress: { _ in }, completion: { result in
            DispatchQueue.main.async {
                self.library.importing = false
                self.livePhotoImporter = nil
                switch result {
                case .success(let bundles):
                    guard !bundles.isEmpty else {
                        self.showToast("这些照片没有可用的实况资源")
                        return
                    }
                    self.library.importFiles(at: bundles.map { $0.videoURL }) { imported in
                        if imported.isEmpty {
                            self.showToast("实况照片导出失败")
                        } else {
                            self.showToast("已导入 \(imported.count) 张实况照片")
                        }
                    }
                case .failure(let error):
                    self.showToast(error.localizedDescription)
                }
            }
        })
    }

    private func importPhotoResults(_ results: [PHPickerResult]) {
        guard !results.isEmpty else { return }
        library.importing = true
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [URL] = []

        for result in results {
            let provider = result.itemProvider
            let typeIdentifier = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .movie) == true || UTType($0)?.conforms(to: .audiovisualContent) == true
            }) ?? provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .image) == true
            }) ?? provider.registeredTypeIdentifiers.first

            guard let typeIdentifier = typeIdentifier else { continue }
            group.enter()
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                defer { group.leave() }
                guard let url = url else { return }
                let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(ext)
                do {
                    try FileManager.default.copyItem(at: url, to: temp)
                    lock.lock()
                    collected.append(temp)
                    lock.unlock()
                } catch {
                    return
                }
            }
        }

        group.notify(queue: .main) {
            if collected.isEmpty {
                library.importing = false
                showToast("相册里没有可用的媒体文件")
                return
            }
            library.importFiles(at: collected) { imported in
                for url in collected {
                    try? FileManager.default.removeItem(at: url)
                }
                showToast(imported.isEmpty ? "导入失败" : "已导入 \(imported.count) 个文件")
            }
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            toast = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if toast == text {
                withAnimation(.easeIn(duration: 0.2)) {
                    toast = nil
                }
            }
        }
    }
}
