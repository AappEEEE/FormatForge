//
//  IconBadge.swift
//  FormatForge
//
//  小尺寸图标徽章。主题色板、卡片、按钮样式统一在 Support/Theme.swift。
//

import SwiftUI

struct IconBadge: View {
    var symbol: String
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.cardRaised)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint)
        }
        .frame(width: 34, height: 34)
    }
}
