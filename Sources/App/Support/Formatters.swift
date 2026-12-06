//
//  Formatters.swift
//  FormatForge
//
//  时间、体积、码率格式化与文件名安全处理。
//

import Foundation

enum TimeFormatter {
    /// 00:12、01:23:45
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// 12 秒、3 分 20 秒
    static func human(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "不到 1 秒" }
        if seconds < 60 {
            return "\(Int(seconds.rounded())) 秒"
        }
        let minutes = Int(seconds) / 60
        let rest = Int(seconds) % 60
        if minutes < 60 {
            return rest == 0 ? "\(minutes) 分钟" : "\(minutes) 分 \(rest) 秒"
        }
        let hours = minutes / 60
        return "\(hours) 小时 \(minutes % 60) 分"
    }

    /// 20:31
    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

enum SizeFormatter {
    static func format(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 {
            return "\(Int(value)) B"
        }
        return String(format: "%.1f %@", value, units[index])
    }

    /// 递归统计目录占用。
    static func totalBytes(at directory: URL) -> Int64 {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: directory,
                                                  includingPropertiesForKeys: [.fileSizeKey],
                                                  options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}

enum QualityEstimate {
    /// 粗略估算输出体积（字节）。
    static func bytes(duration: Double, bitrate: Int, audioBitrate: Int) -> Int64 {
        guard duration > 0 else { return 0 }
        let totalBitsPerSecond = Double(bitrate + audioBitrate)
        return Int64(duration * totalBitsPerSecond / 8)
    }
}

enum FileNameTools {
    /// 去掉路径分隔符与非法字符。
    static func sanitize(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(90))
    }

    /// 生成不冲突的文件名：name.mp4、name-2.mp4 ……
    static func uniqueURL(in directory: URL, base: String, ext: String) -> URL {
        let cleanBase = sanitize(base).isEmpty ? "FormatForge" : sanitize(base)
        let cleanExt = ext.isEmpty ? "dat" : ext
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent("\(cleanBase).\(cleanExt)")
        var index = 2
        while manager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(cleanBase)-\(index).\(cleanExt)")
            index += 1
            if index > 9999 { break }
        }
        return candidate
    }
}

extension Bundle {
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
