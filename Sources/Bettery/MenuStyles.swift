import SwiftUI
import AppKit

// The look of a menu-bar menu that holds controls: SwiftUI styles with the sizes of
// Apple's own menus, so the views only say what a row is. This file uses nothing else
// from the app and can be shared as it is.

enum MenuMetrics {
    static let width: CGFloat = 280
    static let margin: CGFloat = 14
    static let verticalPadding: CGFloat = 5
    static let rowHeight: CGFloat = 24
    static let highlightInset: CGFloat = 5
    // Between the menu bar and the menu.
    static let gap: CGFloat = 2
    static var cornerRadius: CGFloat {
        if #available(macOS 26, *) { return 16 } else { return 10 }
    }
}

// MARK: - Rows

struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .menuRow()
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Rectangle())
                .background { highlight.padding(.horizontal, MenuMetrics.highlightInset) }
                .onHover { isHovered = $0 }
                // Closing the menu may never end the hover, and the row would still look
                // hovered when it opens again.
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                    isHovered = false
                }
        }

        @ViewBuilder private var highlight: some View {
            // The corners have the same center as those of the menu.
            let shape = RoundedRectangle(cornerRadius: MenuMetrics.cornerRadius - MenuMetrics.highlightInset,
                                         style: .continuous)
            if isEnabled && configuration.isPressed {
                shape.fill(.tertiary)
            } else if isEnabled && isHovered {
                shape.fill(.quaternary)
            }
        }
    }
}

extension View {
    // The size and margins of a row, for rows that are not buttons.
    func menuRow() -> some View {
        frame(maxWidth: .infinity, minHeight: MenuMetrics.rowHeight, alignment: .leading)
            .padding(.horizontal, MenuMetrics.margin)
    }
}

// A click anywhere in the row turns the switch.
struct MenuSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer(minLength: 8)
                Toggle(isOn: configuration.$isOn) { EmptyView() }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(MenuRowStyle())
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

// All symbols and app icons in a menu take the same width, so the text after them lines up.
struct MenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 16, height: 16)
            configuration.title
        }
    }
}

// The style does not reach groups inside the content; set it there again.
struct MenuDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack {
                    configuration.label
                        .fontWeight(configuration.isExpanded ? .semibold : nil)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(MenuRowStyle())
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content }
        }
    }
}

// MARK: - Sections

struct MenuDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, MenuMetrics.margin)
            .padding(.vertical, MenuMetrics.verticalPadding)
    }
}

struct MenuSectionHeader: View {
    let title: String
    let font: Font

    var body: some View {
        Text(title)
            .font(font)
            .foregroundStyle(.secondary)
            .menuRow()
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Menu

extension View {
    // A segmented control as wide as the menu. It is that wide by itself before macOS 26.
    @ViewBuilder func fillsMenuWidth() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
    }

    // The background, corners and margins of the whole menu. `maxHeight` is the space on
    // the screen: a ScrollView in the menu gets smaller, everything else stays visible.
    func menuPanel(maxHeight: CGFloat) -> some View {
        menuStyles()
            .padding(.vertical, MenuMetrics.verticalPadding)
            .frame(width: MenuMetrics.width)
            .frame(maxHeight: maxHeight, alignment: .top)
            .modifier(MenuBackground())
    }

    func menuStyles() -> some View {
        buttonStyle(MenuRowStyle())
            .toggleStyle(MenuSwitchStyle())
            .labelStyle(MenuLabelStyle())
            .disclosureGroupStyle(MenuDisclosureStyle())
    }
}

private struct MenuBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: MenuMetrics.cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            // The glass of an active window also draws faintly in the corners. Without the clip,
            // macOS draws the shadow and edge of the window as a rectangle.
            content.glassEffect(.regular, in: shape).clipShape(shape)
        } else {
            content.background(MenuMaterial()).clipShape(shape)
        }
    }
}

// SwiftUI's materials blend with the content of the window, and this window has none.
private struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
