import SwiftUI
import SwiftData

struct ClipboardCardView: View {
    let item: ClipboardItem
    var isSelected: Bool = false
    var searchText: String = ""
    var cardWidth: CGFloat = 190
    var cardHeight: CGFloat = 240
    var pinboards: [Pinboard] = []
    var enableDrag: Bool = true
    var showsManagementMenu: Bool = true
    let onSelect: (ClipboardItem) -> Void
    let onPaste: (ClipboardItem) -> Void
    var onDelete: (() -> Void)? = nil
    var onRemoveFromPinboard: (() -> Void)? = nil
    /// The pinboard this card is shown in, if any. Its cards get Rename, Move
    /// and Add to other pinboards.
    var currentPinboardID: UUID? = nil
    var onMoveToPinboard: ((Pinboard) -> Void)? = nil

    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var imageResolution: String?

    var body: some View {
        if item.isDeleted || item.modelContext == nil {
            EmptyView()
        } else {
            cardBody
        }
    }

    private var cardBody: some View {
        cardSurface
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                appState.hoveredClipID = item.id
            } else if appState.hoveredClipID == item.id {
                appState.hoveredClipID = nil
            }
        }
        .onTapGesture(perform: handleTap)
        .optionalDrag(enabled: enableDrag) {
            appState.draggedClipboardItemID = item.id
            appState.draggedPinboardEntry = nil
            return item.dragProvider()
        } preview: {
            dragPreview
        }
        .optionalContextMenu(enabled: hasMenu) {
            menuItems
        }
        .task(id: item.id) {
            guard item.contentType == .image,
                  let dimensions = ImageFingerprint.pixelDimensions(of: item.rawData) else {
                imageResolution = nil
                return
            }
            imageResolution = "\(dimensions.width) × \(dimensions.height) px"
        }
        .alert("Rename", isPresented: $isRenaming) {
            TextField("Card name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = renameText.trimmingCharacters(in: .whitespaces)
                item.userTitle = trimmed.isEmpty ? nil : trimmed
                try? modelContext.save()
            }
        }
    }

    private var hasMenu: Bool {
        showsManagementMenu || onRemoveFromPinboard != nil
    }

    @ViewBuilder
    private var menuItems: some View {
        if PasteService.supportsPlainText(item) {
            Button("Paste with Formatting") { appState.paste(item, asPlainText: false) }
            Button("Paste as Plain Text") { appState.paste(item, asPlainText: true) }
        } else {
            Button("Paste") { onPaste(item) }
        }
        let otherPinboards = pinboards.filter { $0.id != currentPinboardID }
        if showsManagementMenu || currentPinboardID != nil {
            Divider()
            Button("Rename") {
                renameText = item.userTitle ?? ""
                isRenaming = true
            }
            if AppState.canEdit(item) {
                Button("Edit Text\u{2026}") { appState.editClip(item) }
            }
            if let onMoveToPinboard, !otherPinboards.isEmpty {
                Menu("Move to Pinboard") {
                    ForEach(otherPinboards) { pinboard in
                        Button(pinboard.name) { onMoveToPinboard(pinboard) }
                    }
                }
            }
            if !otherPinboards.isEmpty {
                Menu("Add to Pinboard") {
                    ForEach(otherPinboards) { pinboard in
                        let alreadyAdded = pinboard.entries.contains { $0.clipboardItem?.id == item.id }
                        Button {
                            addToPinboard(pinboard)
                        } label: {
                            if alreadyAdded {
                                Label(pinboard.name, systemImage: "checkmark")
                            } else {
                                Text(pinboard.name)
                            }
                        }
                        .disabled(alreadyAdded)
                    }
                }
            }
        }
        if showsManagementMenu {
            Divider()
            Button("Delete Clip", role: .destructive) {
                deleteItem()
                onDelete?()
            }
        }
        if let onRemoveFromPinboard {
            Divider()
            Button("Remove from Pinboard", role: .destructive) {
                onRemoveFromPinboard()
            }
        }
    }

    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Card.cornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: DesignTokens.Card.contentSpacing) {
            cardHeader
            cardContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .padding(DesignTokens.Card.padding)
        .frame(width: cardWidth, height: cardHeight)
        .background(cardFillColor)
        .clipShape(shape)
        .contentShape(shape)
        .overlay {
            shape.strokeBorder(
                isSelected
                    ? DesignTokens.Selection.borderColor
                    : (isHovered
                        ? DesignTokens.Selection.borderColor.opacity(0.45)
                        : DesignTokens.Card.borderColor(for: colorScheme)),
                lineWidth: isSelected
                    ? DesignTokens.Selection.borderWidth
                    : (isHovered ? DesignTokens.Selection.hoverBorderWidth : DesignTokens.Selection.defaultBorderWidth)
            )
        }
        .shadow(
            color: cardShadowColor,
            radius: isSelected ? DesignTokens.Selection.selectedShadowRadius
                : (isHovered ? DesignTokens.Selection.hoverShadowRadius : DesignTokens.Selection.defaultShadowRadius),
            y: isSelected ? 6 : (isHovered ? 5 : 2)
        )
        .scaleEffect(isSelected ? 1.01 : (isHovered ? DesignTokens.Selection.hoverScale : 1.0))
        .offset(y: isHovered && !isSelected ? DesignTokens.Selection.hoverLift : 0)
        .brightness(isHovered && !isSelected ? 0.04 : 0)
        .zIndex(isHovered ? 1 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: isHovered)
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }

    private var dragPreview: some View {
        cardSurface
            .opacity(0.36)
            .scaleEffect(0.94)
    }

    private func handleTap() {
        onSelect(item)
        onPaste(item)
    }

    // MARK: - Header View

    private var cardHeader: some View {
        let tint = DesignTokens.typeTint(for: item.contentType)

        return HStack(spacing: 8) {
            Image(systemName: item.contentType.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.primary : tint)
                .frame(width: 27, height: 27)
                .background(tint.opacity(colorScheme == .dark ? 0.26 : 0.12), in: .rect(cornerRadius: 7))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.userTitle ?? item.contentType.displayName)
                        .font(DesignTokens.Header.titleFont)
                        .foregroundStyle(item.userTitle == nil ? .secondary : .primary)
                        .lineLimit(1)

                    if let imageResolution {
                        Text(imageResolution)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(spacing: 4) {
                    if let bundleId = item.sourceAppBundleId {
                        Image(nsImage: AppIconProvider.icon(for: bundleId, size: 24))
                            .resizable()
                            .frame(width: 12, height: 12)
                            .accessibilityLabel(Text(item.sourceAppName ?? bundleId))
                    }

                    Text(RelativeTimeFormatter.string(for: item.copiedAt))
                        .lineLimit(1)
                        .layoutPriority(1)

                    if let contentDetail {
                        Text("·")
                            .accessibilityHidden(true)
                        Text(contentDetail)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
        }
    }

    private var contentDetail: String? {
        switch item.contentType {
        case .plainText, .richText, .html, .unknown:
            let count = item.textContent?.count ?? 0
            if count >= 1000 {
                let thousands = String(format: "%.1f", Double(count) / 1000)
                return String(localized: "\(thousands)K chars")
            }
            return String(localized: "\(count) chars")
        case .image:
            let kb = item.rawData.count / 1024
            return "\(kb) KB"
        case .url, .fileURL, .color:
            return nil
        }
    }

    // MARK: - Card Background

    private var cardFillColor: Color {
        if isSelected {
            return colorScheme == .dark
                ? Color(red: 0.105, green: 0.125, blue: 0.165)
                : Color(red: 0.965, green: 0.975, blue: 1.0)
        }
        return DesignTokens.Card.backgroundColor(for: colorScheme)
    }

    private var cardShadowColor: Color {
        if isSelected {
            return DesignTokens.Selection.borderColor.opacity(DesignTokens.Selection.selectedShadowOpacity)
        }
        return .black.opacity(isHovered ? DesignTokens.Selection.hoverShadowOpacity : DesignTokens.Selection.defaultShadowOpacity)
    }

    // MARK: - Content

    @ViewBuilder
    private var cardContent: some View {
        switch item.contentType {
        case .plainText, .richText, .html, .unknown:
            TextCardContent(item: item, searchText: searchText)
        case .image:
            ImageCardContent(item: item)
                .clipShape(.rect(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(DesignTokens.Card.borderColor(for: colorScheme), lineWidth: 0.5)
                }
        case .url:
            LinkCardContent(item: item, searchText: searchText)
        case .fileURL:
            FileCardContent(item: item, searchText: searchText)
        case .color:
            ColorCardContent(item: item)
        }
    }

    private func addToPinboard(_ pinboard: Pinboard) {
        let nextOrder = (pinboard.entries.map(\.displayOrder).max() ?? -1) + 1
        let entry = PinboardEntry(clipboardItem: item, pinboard: pinboard, displayOrder: nextOrder)
        modelContext.insert(entry)
        item.isPinned = true
        try? modelContext.save()
    }

    private func deleteItem() {
        appState.deleteClip(item)
    }
}

// MARK: - Conditional Drag Modifier

private extension View {
    @ViewBuilder
    func optionalDrag<Preview: View>(
        enabled: Bool,
        provider: @escaping () -> NSItemProvider,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        if enabled {
            self.onDrag(provider, preview: preview)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalContextMenu<Content: View>(
        enabled: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if enabled {
            self.contextMenu(menuItems: content)
        } else {
            self
        }
    }
}
