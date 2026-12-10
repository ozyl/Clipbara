import SwiftUI

struct LinkCardContent: View {
    let item: ClipboardItem
    var searchText: String = ""
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme

    private var urlString: String {
        item.textContent ?? ""
    }

    private var domain: String {
        guard let url = URL(string: urlString) else { return urlString }
        return url.host ?? urlString
    }

    var body: some View {
        Group {
            if let url = LinkPreviewLoader.eligibleURL(urlString),
               let preview = appState.linkPreviews.cached(url) {
                previewContent(preview)
            } else {
                addressContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var addressContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.blue.opacity(0.8))

                Text(TextHighlighter.highlight(domain, query: searchText))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(DesignTokens.Body.textColor(for: colorScheme).opacity(0.95))
            }

            Text(TextHighlighter.highlight(urlString, query: searchText))
                .font(.system(size: 10))
                .lineLimit(3)
                .foregroundStyle(DesignTokens.Body.textColor(for: colorScheme).opacity(0.58))
        }
    }

    @ViewBuilder
    private func previewContent(_ preview: LinkPreview) -> some View {
        switch preview.content {
        case .image(let picture):
            richContent(image: picture, title: nil)
        case .webpage(let pageTitle, _, let cover):
            if cover == nil && pageTitle == domain {
                addressContent
            } else {
                richContent(image: cover, title: pageTitle == domain ? nil : pageTitle)
            }
        }
    }

    private func richContent(image: CGImage?, title: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                Color.clear
                    .overlay {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFit()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if let title {
                Text(TextHighlighter.highlight(title, query: searchText))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                    .foregroundStyle(DesignTokens.Body.textColor(for: colorScheme).opacity(0.95))
            }

            Text(TextHighlighter.highlight(domain, query: searchText))
                .font(.system(size: 10))
                .lineLimit(1)
                .foregroundStyle(DesignTokens.Body.textColor(for: colorScheme).opacity(0.66))
        }
    }
}
