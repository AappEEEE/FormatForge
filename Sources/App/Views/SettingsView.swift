//
//  SettingsView.swift
//  FormatForge
//
//  默认参数、完成后行为、存储占用与关于。
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var jobs: JobStore

    @State private var editingDefault = false
    @State private var storageUsage: Int64 = 0
    @State private var outputUsage: Int64 = 0
    @State private var toast: String?
    @State private var enginePreference: EnginePreference = EnginePreference.current

    var body: some View {
        NavigationView {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        header

                        GlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "默认输出参数", subtitle: nil)
                                Button {
                                    editingDefault = true
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(settings.defaultRequest.summary)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(Theme.textPrimary)
                                            Text("批量转换与快捷任务使用这套参数")
                                                .font(.system(size: 11))
                                                .foregroundColor(Theme.textTertiary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(Theme.textTertiary)
                                    }
                                    .padding(12)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(Theme.cardRaised)
                                    )
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeader(title: "转换引擎", subtitle: nil)

                                HStack(spacing: 8) {
                                    ForEach(EnginePreference.allCases) { preference in
                                        Button {
                                            enginePreference = preference
                                            UserDefaults.standard.set(preference.rawValue,
                                                                      forKey: EnginePreference.defaultsKey)
                                        } label: {
                                            Text(preference.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(enginePreference == preference
                                                                 ? Theme.background
                                                                 : Theme.textSecondary)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 9)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                        .fill(enginePreference == preference
                                                              ? Theme.accent
                                                              : Theme.cardRaised)
                                                )
                                        }
                                        .buttonStyle(PlainButtonStyle())
                                    }
                                }

                                Text(enginePreference.detail)
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Divider().background(Theme.stroke)

                                HStack(spacing: 14) {
                                    ForEach(ConversionEngine.allCases, id: \.self) { engine in
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(engine.isAvailable ? Theme.mint : Theme.textTertiary)
                                                .frame(width: 6, height: 6)
                                            Text(engine.title)
                                                .font(.system(size: 11))
                                                .foregroundColor(engine.isAvailable
                                                                 ? Theme.textSecondary
                                                                 : Theme.textTertiary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeader(title: "完成后", subtitle: nil)

                                Toggle(isOn: $settings.autoSaveToPhotos) {
                                    SettingRow(symbol: "photo.badge.plus",
                                               title: "自动保存到相册",
                                               subtitle: "视频结果完成后写入系统相册")
                                }
                                .toggleStyle(SwitchToggleStyle(tint: Theme.accent))

                                Divider().background(Theme.stroke)

                                Toggle(isOn: $settings.keepScreenAwake) {
                                    SettingRow(symbol: "sun.max",
                                               title: "转换时保持屏幕常亮",
                                               subtitle: "长视频转换更稳定")
                                }
                                .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeader(title: "存储", subtitle: nil)

                                HStack {
                                    SettingRow(symbol: "internaldrive",
                                               title: "素材占用",
                                               subtitle: "\(library.files.count) 个文件")
                                    Spacer()
                                    Text(SizeFormatter.format(storageUsage))
                                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                                        .foregroundColor(Theme.textPrimary)
                                }

                                Divider().background(Theme.stroke)

                                HStack {
                                    SettingRow(symbol: "doc.badge.gearshape",
                                               title: "转换结果",
                                               subtitle: "位于「文件 › 我的 iPhone › 格式转换 › Output」")
                                    Spacer()
                                    Text(SizeFormatter.format(outputUsage))
                                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                                        .foregroundColor(Theme.textPrimary)
                                }

                                Button {
                                    clearOutputs()
                                } label: {
                                    Text("清空所有转换结果")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Theme.danger)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(
                                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                                .fill(Theme.danger.opacity(0.12))
                                        )
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeader(title: "关于", subtitle: nil)
                                infoRow("版本", Bundle.main.appVersion)
                                infoRow("内核", "AVFoundation · ImageIO")
                                infoRow("隐私", "全部转换在本机离线完成，不上传任何素材")
                                Text("界面与交互为独立实现，仅参考了常见格式转换工具的信息结构。")
                                    .font(.system(size: 10))
                                    .foregroundColor(Theme.textTertiary)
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
            .sheet(isPresented: $editingDefault) {
                DefaultSettingsSheet(request: $settings.defaultRequest)
            }
            .overlay(alignment: .bottom) {
                if let toast = toast {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Theme.cardRaised))
                        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
                        .padding(.bottom, 24)
                }
            }
            .onAppear(perform: refreshUsage)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("设置")
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(Theme.textPrimary)
            Text("外观固定为深色，和转换工作台保持一致。")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundColor(Theme.textPrimary)
            Spacer(minLength: 0)
        }
    }

    private func refreshUsage() {
        storageUsage = SizeFormatter.totalBytes(at: library.mediaDirectory)
        outputUsage = SizeFormatter.totalBytes(at: library.outputDirectory)
    }

    private func clearOutputs() {
        let manager = FileManager.default
        let urls = (try? manager.contentsOfDirectory(at: library.outputDirectory,
                                                     includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])) ?? []
        for url in urls {
            try? manager.removeItem(at: url)
        }
        refreshUsage()
        withAnimation(.easeOut(duration: 0.2)) { toast = "已清空转换结果" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toast == "已清空转换结果" {
                withAnimation(.easeIn(duration: 0.2)) { toast = nil }
            }
        }
    }
}

// MARK: - 默认参数面板

struct DefaultSettingsSheet: View {
    @Binding var request: ConversionRequest
    @Environment(\.presentationMode) private var presentationMode
    @State private var draft: ConversionRequest

    init(request: Binding<ConversionRequest>) {
        self._request = request
        _draft = State(initialValue: request.wrappedValue)
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("默认输出参数")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(Theme.textPrimary)
                    Text("针对素材没有单独设置时，任务会使用这里的参数。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)

                    GlassCard {
                        ConversionOptionsEditor(request: $draft, duration: 60)
                    }

                    Text("预览：\(draft.summary) · 扩展名 .\(draft.fileExtension)")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
                .padding(18)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Button("取消") { presentationMode.wrappedValue.dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button("保存") {
                    request = draft
                    presentationMode.wrappedValue.dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(16)
            .background(Theme.background.opacity(0.97))
        }
    }
}

struct SettingRow: View {
    var symbol: String
    var title: String
    var subtitle: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.textPrimary)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(2)
                }
            }
        }
    }
}
