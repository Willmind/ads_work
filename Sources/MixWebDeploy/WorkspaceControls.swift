import SwiftUI

/// Native sheets and the task bar use the same bundled Lucide paths as the web views.
struct WorkspaceIcon: View {
    let name: String
    let fallback: String

    init(_ name: String, fallback: String) {
        self.name = name
        self.fallback = fallback
    }

    private static let symbols: [String: NSImage] = {
        guard let url = Bundle.main.url(forResource: "icons", withExtension: "svg", subdirectory: "WebUI"),
              let document = try? XMLDocument(contentsOf: url, options: [.nodeLoadExternalEntitiesNever]),
              let elements = try? document.nodes(forXPath: "//*[local-name()='symbol']") else { return [:] }
        var images: [String: NSImage] = [:]
        for case let element as XMLElement in elements {
            guard let id = element.attribute(forName: "id")?.stringValue else { continue }
            let paths = (element.children ?? []).map(\.xmlString).joined()
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24"
              fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">\(paths)</svg>
            """
            images[id] = NSImage(data: Data(svg.utf8))
        }
        return images
    }()

    var body: some View {
        Group {
            if let image = Self.symbols[name] {
                Image(nsImage: image).renderingMode(.template).resizable()
            } else {
                Image(systemName: fallback).resizable().scaledToFit()
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    enum Kind { case normal, primary, danger }
    var kind: Kind = .normal
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    init(_ kind: Kind = .normal, compact: Bool = false) {
        self.kind = kind
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        let surface = Color(nsColor: .controlBackgroundColor)
        let dark = scheme == .dark
        let red = dark ? Color(nsColor: .systemRed) : Color(red: 0.788, green: 0.212, blue: 0.169)
        let hover = hovered && enabled
        let pressed = configuration.isPressed
        let foreground: Color
        let fill: Color
        let stroke: Color
        switch kind {
        case .normal:
            foreground = .primary
            fill = pressed ? .primary.opacity(0.09) : hover ? .primary.opacity(0.05) : surface
            stroke = .primary.opacity(hover ? 0.27 : 0.13)
        case .primary:
            foreground = dark ? .black : .white
            fill = Color.primary.opacity(pressed ? 1 : hover ? 0.78 : 0.88)
            stroke = .clear
        case .danger:
            foreground = pressed ? .white : red
            fill = pressed ? Color(red: 0.722, green: 0.18, blue: 0.141) :
                hover ? (dark ? red.opacity(0.14) : Color(red: 1, green: 0.945, blue: 0.937)) : surface
            stroke = pressed ? fill : red
        }
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .lineLimit(1).padding(.horizontal, compact ? 8 : 12).frame(height: compact ? 26 : 32)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(stroke) }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover)
    }
}
