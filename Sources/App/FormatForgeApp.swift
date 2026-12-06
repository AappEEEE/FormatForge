//
//  FormatForgeApp.swift
//  FormatForge
//
//  App 入口：注入全局 Store，并统一深色导航外观。
//

import SwiftUI
import UIKit

@main
struct FormatForgeApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var jobs = JobStore()
    @StateObject private var settings = AppSettings()

    init() {
        Self.configureAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(jobs)
                .environmentObject(settings)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake
                }
        }
    }

    private static func configureAppearance() {
        let background = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1)

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = background
        tabAppearance.shadowColor = UIColor.white.withAlphaComponent(0.08)
        UITabBar.appearance().standardAppearance = tabAppearance
        if #available(iOS 15.0, *) {
            UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        }

        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithOpaqueBackground()
        navigationAppearance.backgroundColor = background
        navigationAppearance.shadowColor = UIColor.white.withAlphaComponent(0.06)
        navigationAppearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navigationAppearance
        UINavigationBar.appearance().compactAppearance = navigationAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navigationAppearance
        UINavigationBar.appearance().tintColor = UIColor(red: 0.33, green: 0.76, blue: 0.98, alpha: 1)
    }
}
