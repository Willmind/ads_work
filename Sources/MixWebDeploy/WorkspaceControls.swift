import SwiftUI

enum WorkspaceLayout {
    static let pageWidth: CGFloat = 1120
    static let sheetInset: CGFloat = 24
    static let sectionGap: CGFloat = 16
    static let pageInset = sheetInset + sectionGap
    static let fieldGap: CGFloat = 12
    static let groupGap: CGFloat = 8
    static let tightGap: CGFloat = 4
    static let labelWidth: CGFloat = 72
    static let controlHeight: CGFloat = 32
    static let controlInset: CGFloat = 10
    static let cornerRadius: CGFloat = 8
}

enum WorkspacePalette {
    static let graphite = Color(white: 0.16)
    static let canvas = Color(white: 0.96)

    static func focus(in scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 0.72 : 0.4)
    }
}

struct WorkspaceFieldSurface: ViewModifier {
    var focused = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: WorkspaceLayout.cornerRadius)
        content
            .font(.system(size: 13))
            .padding(.horizontal, WorkspaceLayout.controlInset)
            .frame(height: WorkspaceLayout.controlHeight)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(focused ? WorkspacePalette.focus(in: scheme) : .primary.opacity(0.14)) }
    }
}

struct WorkspaceTextField: View {
    let title: String
    @Binding var text: String
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .modifier(WorkspaceFieldSurface(focused: focused))
    }
}

struct WorkspaceSheetHeader<Actions: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let actions: () -> Actions
    @Environment(\.colorScheme) private var scheme

    init(_ title: String, detail: String? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.detail = detail
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: WorkspaceLayout.fieldGap) {
            VStack(alignment: .leading, spacing: WorkspaceLayout.tightGap) {
                Text(title).font(.system(size: 19, weight: .semibold))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: WorkspaceLayout.groupGap, content: actions)
        }
        .padding(.horizontal, WorkspaceLayout.sheetInset)
        .padding(.vertical, WorkspaceLayout.sectionGap)
        .background(scheme == .dark ? Color(nsColor: .controlBackgroundColor) : WorkspacePalette.canvas)
    }
}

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
            fill = pressed ? WorkspacePalette.focus(in: scheme).opacity(0.16) :
                hover ? WorkspacePalette.focus(in: scheme).opacity(0.08) : surface
            stroke = .primary.opacity(hover ? 0.27 : 0.13)
        case .primary:
            foreground = dark ? .black : .white
            if dark {
                fill = Color(white: pressed ? 0.74 : hover ? 0.82 : 0.9)
            } else {
                fill = pressed ? Color(white: 0.12) : hover ? Color(white: 0.25) : WorkspacePalette.graphite
            }
            stroke = .clear
        case .danger:
            foreground = pressed ? .white : red
            fill = pressed ? Color(red: 0.722, green: 0.18, blue: 0.141) :
                hover ? (dark ? red.opacity(0.14) : Color(red: 1, green: 0.945, blue: 0.937)) : surface
            stroke = pressed ? fill : red
        }
        let shape = RoundedRectangle(cornerRadius: WorkspaceLayout.cornerRadius)
        return configuration.label
            .fontWeight(kind == .primary ? .semibold : .regular)
            .lineLimit(1).padding(.horizontal, compact ? WorkspaceLayout.groupGap : WorkspaceLayout.fieldGap)
            .frame(height: compact ? 26 : WorkspaceLayout.controlHeight)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(stroke) }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover)
    }
}
