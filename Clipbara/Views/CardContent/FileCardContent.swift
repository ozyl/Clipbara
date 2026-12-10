import SwiftUI
import AppKit

struct FileCardContent: View {
    let item: ClipboardItem
    var searchText: String = ""
    @Environment(\.colorScheme) private var colorScheme
    @State private var cachedFileIcon: NSImage?

    private var fileName: String {
        item.textContent ?? "File"
    }

    private func loadFileIcon() -> NSImage {
        if let urlString = String(data: item.rawData, encoding: .utf8),
           let url = URL(string: urlString) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: cachedFileIcon ?? NSWorkspace.shared.icon(for: .data))
                .resizable()
                .frame(width: 32, height: 32)

            Text(TextHighlighter.highlight(fileName, query: searchText))
                .font(.system(size: DesignTokens.Body.fontSize, weight: .medium))
                .lineLimit(2)
                .foregroundStyle(DesignTokens.Body.textColor(for: colorScheme))
        }
        .task(id: item.id) {
            cachedFileIcon = loadFileIcon()
        }
    }
}
