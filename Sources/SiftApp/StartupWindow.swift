import SwiftUI
import AppKit

enum StartupWindow {
    static let preferredSize = CGSize(width: 1000, height: 680)
    private static let migrationKey = "sift.workspaceWindow.compactSize.v1"

    static func defaultSize(for screen: CGSize) -> CGSize {
        CGSize(width: min(preferredSize.width, max(1, screen.width - 32)),
               height: min(preferredSize.height, max(1, screen.height - 32)))
    }

    static func migratedFrame(_ frame: CGRect, visibleFrame: CGRect, defaults: UserDefaults,
                              fullScreen: Bool = false) -> CGRect? {
        guard !fullScreen, !defaults.bool(forKey: migrationKey), !visibleFrame.isEmpty, !frame.isEmpty else { return nil }
        defaults.set(true, forKey: migrationKey)
        let limit = defaultSize(for: visibleFrame.size)
        let width = min(frame.width, limit.width)
        let height = min(frame.height, limit.height)
        guard width < frame.width || height < frame.height else { return nil }
        // Keep the workspace's top-left corner where possible, including on secondary displays.
        let x = max(visibleFrame.minX, min(frame.minX, visibleFrame.maxX - width))
        let y = max(visibleFrame.minY, min(frame.maxY, visibleFrame.maxY) - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

struct StartupWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowProbe { WindowProbe() }
    func updateNSView(_ nsView: WindowProbe, context: Context) {}

    final class WindowProbe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(applyRestoredFrame),
                               name: NSWindow.didBecomeKeyNotification, object: window)
            if window.isKeyWindow { applyRestoredFrame() }
        }

        @objc private func applyRestoredFrame() {
            // Defer to the next turn so SwiftUI has finished restoring and positioning this window.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, let screen = window.screen else { return }
                NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
                if let frame = StartupWindow.migratedFrame(window.frame, visibleFrame: screen.visibleFrame,
                                                          defaults: .standard,
                                                          fullScreen: window.styleMask.contains(.fullScreen)) {
                    window.setFrame(frame, display: true)
                }
            }
        }
    }
}
