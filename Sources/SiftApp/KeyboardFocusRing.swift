import AppKit
import Carbon.HIToolbox
import SwiftUI

private struct ShowsKeyboardFocus: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var showsKeyboardFocus: Bool {
        get { self[ShowsKeyboardFocus.self] }
        set { self[ShowsKeyboardFocus.self] = newValue }
    }
}

struct KeyboardFocusScope: ViewModifier {
    @State private var showsKeyboardFocus = false

    func body(content: Content) -> some View {
        content
            .environment(\.showsKeyboardFocus, showsKeyboardFocus)
            .background {
                FocusInputMonitor(showsKeyboardFocus: $showsKeyboardFocus)
                    .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

struct KeyboardFocusRing: ViewModifier {
    let focused: Bool
    var suppressNativeEffect = true
    @Environment(\.showsKeyboardFocus) private var showsKeyboardFocus

    nonisolated static func isNavigationKey(_ code: Int, modifiers: NSEvent.ModifierFlags,
                                            editingText: Bool = false) -> Bool {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        if editingText { return code == kVK_Tab }
        switch code {
        case kVK_Tab, kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
             kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
            return true
        default: return false
        }
    }

    func body(content: Content) -> some View {
        content.focusEffectDisabled(suppressNativeEffect).overlay {
            if focused && showsKeyboardFocus {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.5), lineWidth: 1.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

// Listen once per window, before SwiftUI moves focus or dispatches a button action.
private struct FocusInputMonitor: NSViewRepresentable {
    @Binding var showsKeyboardFocus: Bool

    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak view] event in
            guard let window = view?.window, event.window === window else { return event }
            let keyboard = event.type == .keyDown
            if keyboard {
                let editing = (window.firstResponder as? NSText)?.isEditable == true
                guard KeyboardFocusRing.isNavigationKey(Int(event.keyCode), modifiers: event.modifierFlags,
                                                       editingText: editing) else { return event }
            }
            if showsKeyboardFocus != keyboard { showsKeyboardFocus = keyboard }
            return event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
