import SwiftUI

/// Glass draws a soft shadow outside its own outline. Clip that shadow before
/// the WindowServer computes the floating window's silhouette and shadow.
@MainActor
enum GlassSurface {
    static let panelRadius: CGFloat = 28

    static func make(frame: NSRect, radius: CGFloat, content: NSView, container: NSView? = nil) -> NSView {
        let clip = container ?? NSView(frame: frame)
        clip.wantsLayer = true
        clip.layer?.cornerCurve = .continuous
        clip.layer?.cornerRadius = radius
        clip.layer?.masksToBounds = true
        let glass = NSGlassEffectView(frame: clip.bounds)
        glass.cornerRadius = radius
        glass.autoresizingMask = [.width, .height]
        content.frame = glass.bounds
        content.autoresizingMask = [.width, .height]
        glass.contentView = content
        clip.addSubview(glass)
        return clip
    }
}

/// The header and menu bar use the same vector outline as the app icon.
struct BrandMark: View {
    static let template: NSImage = {
        let url =
            Bundle.main.url(forResource: "LightAgentMark", withExtension: "svg")
            ?? Bundle.module.url(
                forResource: "LightAgentMark", withExtension: "svg", subdirectory: "LightAgent.icon/Assets")!
        let image = NSImage(contentsOf: url)!
        image.size = NSSize(width: 19, height: 19)
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Image(nsImage: Self.template)
            .renderingMode(.template)
            .resizable()
            .foregroundStyle(.primary.opacity(0.86))
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

struct QuietButton: ButtonStyle {
    var selected = false
    var radius: CGFloat = 10
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Color.blue : Color.primary.opacity(0.78))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        (selected ? Color.blue : .primary)
                            .opacity(configuration.isPressed ? 0.15 : hovering && enabled ? 0.085 : selected ? 0.10 : 0)
                    )
            }
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.11), value: hovering)
    }
}

struct SymbolButton: View {
    let symbol: String
    let label: String
    var active = false
    var size: CGFloat = 15
    var action: () -> Void

    init(_ symbol: String, _ label: String, active: Bool = false, size: CGFloat = 15, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.active = active
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(QuietButton(selected: active, radius: 15))
        .accessibilityLabel(label)
        .help(label)
    }
}

struct SearchBox: View {
    let placeholder: String
    @Binding var value: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $value)
                .textFieldStyle(.plain)
                .focused($focused)
            if !value.isEmpty {
                Button {
                    value = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 11)
        .background(.primary.opacity(0.06), in: Capsule())
        .onAppear { focused = true }
    }
}

struct EmptyMessage: View {
    let title: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Text(title).multilineTextAlignment(.center).foregroundStyle(.secondary)
            if let retry { Button("重试", action: retry) }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
