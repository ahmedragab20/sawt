import AppKit
import SawtKit
import SwiftUI

private func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
}

/// Text and controls on the glass. See `GlassVeil`.
let ink = Color(nsColor: NSColor(name: nil) { isDark($0) ? .white : .black })
let softText = ink.opacity(GlassVeil.softText)
let faintText = ink.opacity(GlassVeil.faintText)

let rowShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
let glassSpace = "glass"

/// The glass behind the whole window. Reduce Transparency leaves the window's
/// solid background, and a system without the layers gets the plain blur.
struct GlassBackground: NSViewRepresentable {
    var pool: CGRect

    func makeNSView(context: Context) -> NSView {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return NSView() }
        if let glass = GlassPane() { return glass }
        let frost = NSVisualEffectView()
        frost.material = .underWindowBackground
        frost.blendingMode = .behindWindow
        frost.state = .active
        return frost
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? GlassPane)?.pool = pool
    }
}

/// A soft reflection over the window material. Lifting a control shifts
/// the light and casts a longer shadow on the glass underneath.
struct ClearFace<S: Shape>: View {
    let shape: S
    var raised = false
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        let dark = appearance == .dark
        shape.fill(LinearGradient(stops: [
            .init(color: .white.opacity(dark ? 0.25 : 0.75), location: 0),
            .init(color: .white.opacity(dark ? 0.08 : 0.35), location: raised ? 0.64 : 0.41),
            .init(color: ink.opacity(dark ? 0.12 : 0.065), location: 1),
        ], startPoint: .top, endPoint: .bottom))
        .shadow(color: .black.opacity(raised ? 0.23 : 0.14), radius: raised ? 5 : 3, y: raised ? 2.5 : 1)
    }
}

struct GlassButtonStyle: ButtonStyle {
    enum Weight {
        /// For the action a row is there for.
        case prominent
        case regular
        /// For what shouldn't draw the eye, like Delete.
        case quiet
    }

    var weight = Weight.regular

    func makeBody(configuration: Configuration) -> some View {
        GlassButton(configuration: configuration, weight: weight)
    }
}

private struct GlassButton: View {
    let configuration: ButtonStyleConfiguration
    let weight: GlassButtonStyle.Weight
    @State private var isHovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reflection: Double {
        if isHovered { return 1 }
        switch weight {
        case .quiet: return 0
        case .regular: return 0.72
        case .prominent: return 0.94
        }
    }

    var body: some View {
        configuration.label
            .font(.system(size: 12.5, weight: weight == .quiet ? .medium : .semibold))
            .foregroundStyle(weight == .quiet && !isHovered ? softText : ink)
            .padding(.horizontal, weight == .quiet ? 11 : 15)
            .lineLimit(1)
            .fixedSize()
            .frame(height: weight == .prominent ? 32 : 29)
            .background {
                ClearFace(shape: Capsule(), raised: weight == .prominent || isHovered)
                    .opacity(reflection)
            }
            .contentShape(Capsule())
            .opacity(!enabled ? 0.45 : (configuration.isPressed ? 0.76 : 1))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

extension NSWindow {
    func styleForSawt(title: String, size: NSSize) {
        self.title = title
        styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        // The glass is part of the view, so the desktop shows through the window.
        let isSolid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        isOpaque = isSolid
        backgroundColor = isSolid ? .windowBackgroundColor : .clear
        setContentSize(size)
        isReleasedWhenClosed = false
        center()
    }
}
