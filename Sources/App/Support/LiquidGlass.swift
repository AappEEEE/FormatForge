//
//  LiquidGlass.swift
//  FormatForge
//
//  iOS 26 Liquid Glass 适配层。
//
//  规则：
//  1. 系统控件（TabView、NavigationStack、toolbar、sheet）在 iOS 26 上会自动获得
//     玻璃材质，所以这里绝不再覆盖 UIBarAppearance。
//  2. 自定义卡片用 `glassEffect(_:in:)` 换成真正的玻璃面，让下方内容透上来。
//  3. 相邻玻璃元素在 iOS 26 里应该共用一个 GlassEffectContainer，否则互相采样会糊。
//  4. 低于 iOS 26（以及用 Xcode 26 之前的工具链）全部回退到主题里的半透明卡片，
//     保证一份代码在 iOS 15–26 上都能编译、都能看。
//

import SwiftUI

extension View {

    /// 玻璃卡片：iOS 26 用系统 glass，低版本回退到 Theme.card。
    @ViewBuilder
    func ffGlassCard(cornerRadius: CGFloat = 22, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(glassStyle(tint: tint), in: .rect(cornerRadius: cornerRadius))
        } else {
            self.ffFallbackCard(cornerRadius: cornerRadius)
        }
        #else
        self.ffFallbackCard(cornerRadius: cornerRadius)
        #endif
    }

    func ffFallbackCard(cornerRadius: CGFloat = 22) -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private func glassStyle(tint: Color?) -> Glass {
        if let tint = tint {
            return Glass.regular.tint(tint)
        }
        return Glass.regular
    }
    #endif
}

/// 次级操作的玻璃按钮：iOS 26 用交互式玻璃胶囊，低版本用 SoftButtonStyle 的外观。
struct GlassButtonStyle: ButtonStyle {
    var compact: Bool = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            configuration.label
                .font(.system(size: compact ? 13 : 15, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, compact ? 12 : 14)
                .padding(.vertical, compact ? 8 : 11)
                .glassEffect(.regular.interactive(), in: .capsule)
                .opacity(configuration.isPressed ? 0.72 : 1)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
        } else {
            fallback(configuration)
        }
        #else
        fallback(configuration)
        #endif
    }

    private func fallback(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 13 : 15, weight: .medium))
            .foregroundColor(Theme.textPrimary)
            .padding(.horizontal, compact ? 12 : 14)
            .padding(.vertical, compact ? 8 : 11)
            .background(
                RoundedRectangle(cornerRadius: compact ? 12 : 14, style: .continuous)
                    .fill(Theme.cardRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 12 : 14, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 一排互相贴近的玻璃元素：iOS 26 用 GlassEffectContainer 让它们共享一次采样。
struct GlassCluster<Content: View>: View {
    var spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
