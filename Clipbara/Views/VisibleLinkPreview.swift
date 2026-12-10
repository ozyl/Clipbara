import SwiftUI

extension View {
    func previewsVisibleLink(_ item: ClipboardItem, tab: PanelTab, viewport: CGSize) -> some View {
        modifier(VisibleLinkPreview(item: item, tab: tab, viewport: viewport))
    }
}

struct VisibleLinkPreview: ViewModifier {
    static let viewportSpace = "linkPreviewViewport"

    let item: ClipboardItem
    let tab: PanelTab
    let viewport: CGSize

    @Environment(AppState.self) private var appState
    @AppStorage(LinkPreviewStore.automaticDefaultsKey) private var automaticallyPreviewsLinks = false

    private var canLoad: Bool {
        automaticallyPreviewsLinks && appState.selectedTab == tab && appState.previewItem == nil
            && appState.panelController.isVisible && !appState.panelController.isHiding
    }

    func body(content: Content) -> some View {
        content.background {
            if canLoad, item.contentType == .url, let url = LinkPreviewLoader.eligibleURL(item.textContent) {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .named(Self.viewportSpace))
                    let viewportBounds = CGRect(origin: .zero, size: viewport)
                    let visibleURL = frame.intersection(viewportBounds).isEmpty ? nil : url
                    Color.clear.task(id: visibleURL) {
                        guard let visibleURL else { return }
                        // A fast scroll can pass many cards without the user stopping to read them.
                        do {
                            try await Task.sleep(for: .milliseconds(150))
                            guard canLoad else { return }
                            _ = try await appState.linkPreviews.load(visibleURL, shouldStart: { canLoad })
                        } catch {
                            // The card can always display its original link.
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}
