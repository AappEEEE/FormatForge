//
//  EngineRouter.swift
//  FormatForge
//
//  决定一次转换走哪个引擎：原生 AVFoundation（快、硬件编码）、FFmpeg（全容器、
//  全解码），还是 LAME（MP3 编码）。路由结果同时用于 UI 提示与任务编排。
//

import Foundation

// MARK: - 引擎

enum ConversionEngine: String, Codable, CaseIterable {
    case native
    case ffmpeg
    case lame

    var title: String {
        switch self {
        case .native: return "原生"
        case .ffmpeg: return "FFmpeg"
        case .lame: return "LAME"
        }
    }

    var symbolName: String {
        switch self {
        case .native: return "cpu"
        case .ffmpeg: return "square.stack.3d.up"
        case .lame: return "waveform.badge.mic"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .native: return true
        case .ffmpeg: return FFmpegEngine.isAvailable
        case .lame: return MP3Encoder.isAvailable
        }
    }

    var unavailableHint: String {
        switch self {
        case .native: return ""
        case .ffmpeg: return "当前构建未包含 FFmpeg（精简构建只保留原生引擎）"
        case .lame: return "当前构建未包含 LAME 编码器"
        }
    }
}

// MARK: - 用户偏好

enum EnginePreference: String, Codable, CaseIterable, Identifiable {
    /// 能原生就原生，只有原生做不到才交给 FFmpeg。
    case auto
    /// 只允许系统编解码器，容器范围受限。
    case nativeFirst
    /// 一律交给 FFmpeg，行为可预测但慢。
    case ffmpegFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .nativeFirst: return "原生优先"
        case .ffmpegFirst: return "FFmpeg 优先"
        }
    }

    var detail: String {
        switch self {
        case .auto: return "原生能做的用硬件，做不了的自动交给 FFmpeg"
        case .nativeFirst: return "只用系统编解码器，最快，容器限 MP4/MOV/M4V 与音频四格式"
        case .ffmpegFirst: return "全部走 FFmpeg，容器与编码最可控，速度较慢"
        }
    }

    static let defaultsKey = "ff.enginePreference"

    static var current: EnginePreference {
        let raw = UserDefaults.standard.string(forKey: defaultsKey)
        return raw.flatMap(EnginePreference.init(rawValue:)) ?? .auto
    }
}

// MARK: - 路由结果

struct EnginePlan: Equatable {
    var engine: ConversionEngine
    /// 先用原生硬件转码成 MP4，再由 FFmpeg 换容器：兼顾速度与容器自由。
    var remuxAfterNative: Bool
    /// FFmpeg 阶段优先尝试流拷贝（目标容器不吃 H.264 时才有意义）。
    var preferCopy: Bool = false
    /// 展示给用户的一句话说明，也用作失败时的兜底提示。
    var note: String

    var badge: String {
        remuxAfterNative ? "原生 + FFmpeg" : engine.title
    }

    var isFeasible: Bool { engine.isAvailable }
}

// MARK: - 路由

enum EngineRouter {

    static func plan(for request: ConversionRequest,
                     sourceIsPlayable: Bool,
                     preference: EnginePreference = .current) -> EnginePlan {
        switch request.kind {
        case .video:
            return videoPlan(request: request, playable: sourceIsPlayable, preference: preference)
        case .audio:
            return audioPlan(request: request, playable: sourceIsPlayable, preference: preference)
        case .image:
            return EnginePlan(engine: .native,
                              remuxAfterNative: false,
                              note: "ImageIO 直出，保留 EXIF 与色彩配置")
        case .gif:
            return EnginePlan(engine: .native,
                              remuxAfterNative: false,
                              note: "系统帧生成器直接出图，无需外部引擎")
        case .livePhoto:
            return EnginePlan(engine: .native,
                              remuxAfterNative: false,
                              note: "AVFoundation 写两轨 + 标识符，静帧精确对齐播放首帧")
        }
    }

    // MARK: 视频

    private static func videoPlan(request: ConversionRequest,
                                  playable: Bool,
                                  preference: EnginePreference) -> EnginePlan {
        let container = request.videoContainer
        let wantsCopy = request.videoPreset == .copy
        let ffmpegReady = FFmpegEngine.isAvailable

        // 目标容器原生写不出来：只能 FFmpeg。
        if !container.isNative {
            guard ffmpegReady else {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "当前构建不含 FFmpeg，输出容器只能用 MP4 / MOV / M4V")
            }
            if wantsCopy {
                if container.supportsStreamCopy {
                    return EnginePlan(engine: .ffmpeg,
                                      remuxAfterNative: false,
                                      note: "只换容器，码流原样搬运，秒级完成")
                }
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  preferCopy: true,
                                  note: "\(container.title) 对 H.264 支持不稳定，先直通试一次，失败会自动软编")
            }
            if !playable {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "系统解码器读不了源文件，由 FFmpeg 解码后重新编码")
            }
            if preference == .ffmpegFirst {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "按偏好全程 FFmpeg")
            }
            if !container.supportsH264 {
                // AVI / WebM 装不下 H.264，先直通（源可能本来就是别的编码），失败再软编。
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  preferCopy: true,
                                  note: "\(container.title) 不吃 H.264，先尝试直通，不行再重编码")
            }
            return EnginePlan(engine: .ffmpeg,
                              remuxAfterNative: true,
                              note: "先硬件转码到 MP4，再由 FFmpeg 换容器，速度最快")
        }

        // 目标是原生容器。
        if wantsCopy {
            return EnginePlan(engine: .native,
                              remuxAfterNative: false,
                              note: "原样封装，不重新编码，画质零损失")
        }
        if !playable {
            if ffmpegReady {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "系统解码器读不了源文件，交给 FFmpeg 重封装或转码")
            }
            return EnginePlan(engine: .ffmpeg,
                              remuxAfterNative: false,
                              note: "系统解码器读不了源文件，且当前构建不含 FFmpeg")
        }
        if preference == .ffmpegFirst && ffmpegReady {
            return EnginePlan(engine: .ffmpeg,
                              remuxAfterNative: false,
                              note: "按偏好全程 FFmpeg")
        }
        return EnginePlan(engine: .native,
                          remuxAfterNative: false,
                          note: "硬件编解码，速度最快")
    }

    // MARK: 音频

    private static func audioPlan(request: ConversionRequest,
                                  playable: Bool,
                                  preference: EnginePreference) -> EnginePlan {
        let container = request.audioContainer

        if container.usesLAME {
            if MP3Encoder.isAvailable {
                return EnginePlan(engine: .lame,
                                  remuxAfterNative: false,
                                  note: "解码走系统，编码交给 LAME，码率与采样率可控")
            }
            if FFmpegEngine.isAvailable {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "当前构建不含 LAME，MP3 交给 FFmpeg 编码")
            }
            return EnginePlan(engine: .lame,
                              remuxAfterNative: false,
                              note: "当前构建没有 MP3 编码器")
        }

        if container.isNative {
            if !playable {
                if FFmpegEngine.isAvailable {
                    return EnginePlan(engine: .ffmpeg,
                                      remuxAfterNative: false,
                                      note: "系统解码器读不了源文件，交给 FFmpeg 解码")
                }
                return EnginePlan(engine: .native,
                                  remuxAfterNative: false,
                                  note: "系统解码器读不了源文件")
            }
            if preference == .ffmpegFirst && FFmpegEngine.isAvailable {
                return EnginePlan(engine: .ffmpeg,
                                  remuxAfterNative: false,
                                  note: "按偏好全程 FFmpeg")
            }
            return EnginePlan(engine: .native,
                              remuxAfterNative: false,
                              note: container.isPCM ? "直写 PCM，无二次压缩" : "系统硬件编码")
        }

        if FFmpegEngine.isAvailable {
            return EnginePlan(engine: .ffmpeg,
                              remuxAfterNative: false,
                              note: "\(container.title) 由 FFmpeg 编码")
        }
        return EnginePlan(engine: .ffmpeg,
                          remuxAfterNative: false,
                          note: "当前构建不含 FFmpeg，\(container.title) 不可用")
    }

    // MARK: 能力提示

    /// 需要在 UI 上提前警告的组合（否则用户等到任务失败才知道）。
    static func warning(for request: ConversionRequest) -> String? {
        switch request.kind {
        case .video where request.videoContainer == .webm && request.videoPreset != .copy:
            return "WebM 需要 VP8/VP9 编码器；当前引擎只做直通，源不是 VP8/VP9 时建议改用 MKV。"
        case .video where request.videoContainer == .avi && request.videoPreset == .copy:
            return "AVI 对 H.264 支持不稳定，建议选一档清晰度让 FFmpeg 软编。"
        case .video where !request.videoContainer.isNative && !FFmpegEngine.isAvailable:
            return "当前构建不含 FFmpeg，非原生容器不可用。"
        case .audio where !request.audioContainer.isNative
            && !request.audioContainer.usesLAME
            && !FFmpegEngine.isAvailable:
            return "当前构建不含 FFmpeg，该音频格式不可用。"
        default:
            return nil
        }
    }
}
