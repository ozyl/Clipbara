import SwiftUI
import AppKit

struct ColorCardContent: View {
    let item: ClipboardItem

    private var hexString: String {
        item.textContent ?? "#000000"
    }

    private var color: Color {
        Color(nsColor: NSColor.fromHex(hexString) ?? .black)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        shape.fill(color)
            .overlay {
                shape.strokeBorder(.quaternary, lineWidth: 1)
            }
            .overlay(alignment: .bottomLeading) {
                CardPreviewLabel(text: hexString)
            }
    }
}
