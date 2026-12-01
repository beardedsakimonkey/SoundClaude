import AppKit
import SwiftUI

private final class Evaluations {
    var navigation = 0
    var page = 0
    var pageWidths: [CGFloat] = []
    var footer = 0
    weak var panelView: NSView?
    var queueMounts = 0
    var queueUnmounts = 0
    var isQueueVisible = false
    var toggle: (() -> Void)?
}

private struct FooterProbe: View {
    @Binding var isVisible: Bool
    let evaluations: Evaluations

    var body: some View {
        evaluations.footer += 1
        evaluations.isQueueVisible = isVisible
        evaluations.toggle = { isVisible.toggle() }
        return Text(isVisible ? "Close queue" : "Open queue")
    }
}

private struct PageProbe: View {
    let evaluations: Evaluations

    var body: some View {
        evaluations.page += 1
        return ScrollView {
            LazyVStack {
                ForEach(0..<200, id: \.self) { index in
                    Text("Track \(index)").frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// Core Animation moves the rendered panel between SwiftUI's two layout positions.
private struct PanelProbe: NSViewRepresentable {
    let evaluations: Evaluations

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        evaluations.panelView = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct NavigationProbe: View {
    let presentation: QueuePresentation
    let evaluations: Evaluations

    var body: some View {
        evaluations.navigation += 1
        return QueueSplitView(
            presentation: presentation,
            content: PageProbe(evaluations: evaluations)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) {
                    evaluations.pageWidths.append($0)
                },
            queue: Color.clear
                .background(PanelProbe(evaluations: evaluations))
                .onAppear { evaluations.queueMounts += 1 }
                .onDisappear { evaluations.queueUnmounts += 1 }
        )
        .overlay(alignment: .bottom) {
            QueuePresentationReader(presentation: presentation) { binding in
                FooterProbe(isVisible: binding, evaluations: evaluations)
            }
        }
    }
}

@main
struct QueuePresentationTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let presentation = QueuePresentation(defaults: defaults)
        let evaluations = Evaluations()
        let host = NSHostingView(rootView: NavigationProbe(
            presentation: presentation, evaluations: evaluations))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        let initialNavigationCount = evaluations.navigation
        let initialPageCount = evaluations.page
        precondition(initialPageCount > 0 && evaluations.footer > 0)
        for width: CGFloat in [500, 800] {
            window.setContentSize(NSSize(width: width, height: 300))
            settle()
            for expected in [true, false] {
                let footerCount = evaluations.footer
                evaluations.pageWidths.removeAll()
                evaluations.toggle!()
                var moved = false
                let deadline = Date().addingTimeInterval(0.4)
                while Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    if let view = evaluations.panelView, view.window === window,
                       let panel = view.layer?.presentation(), let root = host.layer?.presentation() {
                        let x = panel.convert(panel.bounds, to: root).minX
                        if x > width - presentation.preferredWidth + 1 && x < width - 1 { moved = true }
                    }
                }
                precondition(moved != NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                             "Queue must slide in both directions unless Reduce Motion is enabled")
                let resizedDuringSlide = evaluations.pageWidths.contains {
                    $0 > width - presentation.preferredWidth + 1 && $0 < width - 1
                }
                precondition(resizedDuringSlide == (width == 800 && moved),
                             "The docked page must lay out its backdrop at intermediate widths during the slide")
                precondition(presentation.isVisible == expected && evaluations.isQueueVisible == expected)
                precondition(evaluations.footer > footerCount, "Footer must update on queue toggles")
                precondition(evaluations.navigation == initialNavigationCount,
                             "Queue toggles must not reevaluate navigation")
                precondition(evaluations.page == initialPageCount,
                             "Queue toggles must not reevaluate the page")
            }
        }
        precondition(evaluations.queueMounts == 2 && evaluations.queueUnmounts == 2)
        func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            return view.subviews.lazy.compactMap { descendant(type, in: $0) }.first
        }
        func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil,
                               eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let scroll = descendant(NSScrollView.self, in: host)!
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        settle()
        let scroller = scroll.verticalScroller!
        let slot = scroller.rect(for: .knobSlot)
        let point = scroller.convert(CGPoint(x: slot.midX, y: slot.midY), to: nil)
        let hit = host.hitTest(host.convert(point, from: nil))!
        precondition(hit.isDescendant(of: scroller), "The closed queue must leave the page scrollbar exposed")
        let initialOffset = scroll.contentView.bounds.origin.y
        app.postEvent(mouseEvent(.leftMouseUp, at: point), atStart: true)
        hit.mouseDown(with: mouseEvent(.leftMouseDown, at: point))
        settle()
        precondition(scroll.contentView.bounds.origin.y != initialOffset && !presentation.isVisible)

        presentation.isVisible = true
        settle()
        let start = CGPoint(x: host.bounds.width - presentation.preferredWidth + 3, y: 120)
        let end = CGPoint(x: start.x - 60, y: start.y)
        // Deliver the drag one event at a time, as SwiftUI tracks it across run-loop turns.
        for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end),
                              (.leftMouseUp, end)] {
            window.sendEvent(mouseEvent(type, at: point))
            settle()
        }
        let restored = QueuePresentation(defaults: defaults)
        precondition(restored.isVisible && restored.preferredWidth == 380)
        precondition(evaluations.navigation == initialNavigationCount && evaluations.page == initialPageCount)
        print("Queue presentation tests passed")
    }
}
