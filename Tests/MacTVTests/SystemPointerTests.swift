import AppKit
import Testing
@testable import MacTV

@Suite @MainActor
struct SystemPointerTests {
    @Test func systemPointerCanCrossDisplaysAndStopsAtUnconnectedEdges() {
        let left = CGRect(x: -800, y: 100, width: 800, height: 600)
        let right = CGRect(x: 0, y: 0, width: 1000, height: 700)
        #expect(SystemPointer.destination(for: CGPoint(x: -5, y: 150),
            from: CGPoint(x: 5, y: 150), displays: [left, right]) == CGPoint(x: -5, y: 150))
        #expect(SystemPointer.destination(for: CGPoint(x: -5, y: 50),
            from: CGPoint(x: 5, y: 50), displays: [left, right]) == CGPoint(x: 0, y: 50))
    }
}
