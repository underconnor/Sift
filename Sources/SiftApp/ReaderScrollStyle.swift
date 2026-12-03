import AppKit
import SwiftUI

/// Scope transparent overlay scrollers to the document reader, leaving library/settings alone.
struct ReaderScrollStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.configure() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configure() }
        func configure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.enclosingScrollView else { return }
                scroll.scrollerStyle = .overlay
                scroll.drawsBackground = false
                scroll.verticalScroller?.controlSize = .small
            }
        }
    }
}
