//
//  FileCard.swift
//  FormatForge
//
//  素材缩略图与列表行。
//

import SwiftUI
import UIKit
import AVFoundation

struct MediaThumbnail: View {
    var file: MediaFile
    var width: CGFloat = 82
    var height: CGFloat = 62
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.cardRaised)
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Image(systemName: file.kind.symbolName)
                    .font(.system(size: 20, weight: .light))
                    .foregroundColor(Theme.accent.opacity(0.75))
            }
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.stroke, lineWidth: 1)
        )
        .onAppear(perform: load)
    }

    private func load() {
        guard image == nil else { return }
        if file.kind == .audio {
            return
        }
        ThumbnailCache.shared.thumbnail(for: file.url) { loaded in
            if let loaded = loaded {
                self.image = loaded
            }
        }
    }
}

struct FileCard: View {
    var file: MediaFile
    var isSelecting: Bool = false
    var isSelected: Bool = false

    var body: some View {
        HStack(spacing: 13) {
            MediaThumbnail(file: file)

            VStack(alignment: .leading, spacing: 5) {
                Text(file.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(file.kind.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    Text(file.durationText)
                    if !file.resolutionText.isEmpty {
                        Text(file.resolutionText)
                    }
                    Text(file.sizeText)
                }
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
            }

            Spacer(minLength: 4)

            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .foregroundColor(isSelected ? Theme.accent : Theme.textTertiary)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? Theme.accent.opacity(0.6) : Theme.stroke, lineWidth: 1)
        )
    }
}
