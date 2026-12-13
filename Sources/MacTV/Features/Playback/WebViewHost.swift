import SwiftUI
import WebKit

struct WebViewHost: NSViewRepresentable {
    let pages: [WKWebView]

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ container: Container, context: Context) {
        container.show(pages)
    }

    final class Container: NSView {
        private weak var activePage: WKWebView?

        func show(_ pages: [WKWebView]) {
            for subview in subviews where !pages.contains(where: { $0 === subview }) {
                subview.removeFromSuperview()
            }
            let active = pages.last
            for page in pages {
                page.isHidden = page !== active
                if page.superview !== self {
                    page.frame = bounds
                    page.autoresizingMask = [.width, .height]
                    addSubview(page)
                }
            }
            guard activePage !== active else { return }
            activePage = active
            focusPage()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusPage()
        }

        private func focusPage() {
            guard let activePage else { return }
            window?.makeFirstResponder(activePage)
            activePage.evaluateJavaScript("window.__couchNav?.restore?.()")
        }
    }
}
