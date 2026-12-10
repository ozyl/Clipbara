import SwiftUI
import AppKit

struct ImageCardContent: View {
    let item: ClipboardItem
    @State private var cachedImage: NSImage?
    @State private var resolution: String?

    var body: some View {
        Group {
            if let image = cachedImage {
                ZStack {
                    CheckerboardPattern()
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
            } else {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay {
            if let resolution {
                GeometryReader { geometry in
                    let size = geometry.size
                    let imageHeight = heightAtPreviewWidth(size)
                    CardPreviewLabel(text: resolution)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: imageHeight > size.height ? .bottom : .bottomLeading)
                        .padding(.bottom, max(0, (size.height - imageHeight) / 2))
                }
                .allowsHitTesting(false)
            }
        }
        .task(id: item.id) {
            cachedImage = ThumbnailImageCache.image(for: item)
            guard let dimensions = ImageFingerprint.pixelDimensions(of: item.rawData) else {
                resolution = nil
                return
            }
            resolution = "\(dimensions.width) × \(dimensions.height) px"
        }
    }

    private func heightAtPreviewWidth(_ size: CGSize) -> CGFloat {
        guard let imageSize = cachedImage?.size, imageSize.width > 0, imageSize.height > 0 else {
            return size.height
        }
        return imageSize.height * size.width / imageSize.width
    }
}

struct CardPreviewLabel: View {
    let text: String

    var body: some View {
        let label = Text(verbatim: text)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)

        label
            .foregroundStyle(.white)
            .background {
                ZStack {
                    ForEach(0..<8) { direction in
                        let angle = Double(direction) * .pi / 4
                        label
                            .foregroundStyle(.black)
                            .offset(x: cos(angle), y: sin(angle))
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .allowsHitTesting(false)
    }
}

// MARK: - Checkerboard Pattern

private struct CheckerboardPattern: View {
    private let cellSize = DesignTokens.Checkerboard.cellSize

    var body: some View {
        Canvas { context, size in
            let cols = Int(ceil(size.width / cellSize))
            let rows = Int(ceil(size.height / cellSize))

            // Fill with light color first
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(DesignTokens.Checkerboard.lightColor)
            )

            // Draw dark cells
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(col) * cellSize,
                        y: CGFloat(row) * cellSize,
                        width: cellSize,
                        height: cellSize
                    )
                    context.fill(Path(rect), with: .color(DesignTokens.Checkerboard.darkColor))
                }
            }
        }
    }
}
