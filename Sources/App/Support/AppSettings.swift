//
//  AppSettings.swift
//  FormatForge
//
//  用户偏好：默认转换参数、完成后动作。持久化在 UserDefaults。
//

import Foundation
import UIKit

final class AppSettings: ObservableObject {
    private enum Keys {
        static let defaultRequest = "ff.defaultRequest"
        static let autoSaveToPhotos = "ff.autoSaveToPhotos"
        static let keepScreenAwake = "ff.keepScreenAwake"
    }

    @Published var defaultRequest: ConversionRequest {
        didSet { saveRequest() }
    }

    @Published var autoSaveToPhotos: Bool {
        didSet { defaults.set(autoSaveToPhotos, forKey: Keys.autoSaveToPhotos) }
    }

    @Published var keepScreenAwake: Bool {
        didSet {
            defaults.set(keepScreenAwake, forKey: Keys.keepScreenAwake)
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        }
    }

    private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: Keys.defaultRequest),
           let decoded = try? JSONDecoder().decode(ConversionRequest.self, from: data) {
            defaultRequest = decoded
        } else {
            defaultRequest = ConversionRequest()
        }
        autoSaveToPhotos = defaults.bool(forKey: Keys.autoSaveToPhotos)
        keepScreenAwake = defaults.bool(forKey: Keys.keepScreenAwake)
    }

    private func saveRequest() {
        if let data = try? JSONEncoder().encode(defaultRequest) {
            defaults.set(data, forKey: Keys.defaultRequest)
        }
    }
}
