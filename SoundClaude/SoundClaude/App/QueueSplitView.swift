import SwiftUI

extension EnvironmentValues {
    @Entry var queueTitlebarHeight: CGFloat = 0
    @Entry var pageToolbarWidth: CGFloat = .infinity
}

/// The detail column supplies the width. Neither child participates in sizing the sidebar.
struct QueueSplitView<Content: View, Queue: View>: View {
    let presentation: QueuePresentation
    let content: Content
    let queue: Queue
    var reservesTitlebarSpace = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragTranslation: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            // Leave room for page navigation, search and track actions when docked.
            let minimumPageWidth: CGFloat = 360
            let available = geometry.size.width
            let range = QueuePresentation.widthRange
            let overlaysPage = available < minimumPageWidth + range.lowerBound
            let maximum = min(range.upperBound, overlaysPage ? available : available - minimumPageWidth)
            let startingWidth = min(presentation.preferredWidth, maximum)
            let adjustedWidth = { (delta: CGFloat) in
                min(max(startingWidth + delta, range.lowerBound), maximum)
            }
            let width = adjustedWidth(-dragTranslation)
            let isVisible = presentation.isVisible
            let pageWidth = isVisible && !overlaysPage ? available - width : available

            ZStack(alignment: .trailing) {
                content
                    .environment(\.pageToolbarWidth, available - (isVisible ? width : 0))
                    .modifier(AnimatedPageWidth(width: pageWidth))
                    .frame(height: geometry.size.height)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isVisible {
                    queue
                        .environment(\.queueTitlebarHeight, geometry.safeAreaInsets.top)
                        .frame(maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .overlay(alignment: .leading) {
                            // The whole hit area is inside the queue, clear of the page scrollbar.
                            Rectangle().fill(.clear)
                                .frame(width: 7)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                                }
                                .contentShape(Rectangle())
                                .modifier(ResizeCursor(width: width, range: range.lowerBound...max(maximum, range.lowerBound)))
                                .gesture(
                                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                        .updating($dragTranslation) { drag, translation, _ in
                                            translation = drag.translation.width
                                            // Keep the cursor while the pointer runs past the edge at a limit.
                                            NSCursor.resizeLeftRight.set()
                                        }
                                        .onEnded { drag in
                                            let end = adjustedWidth(-drag.translation.width)
                                            if end != startingWidth { presentation.saveWidth(end) }
                                        }
                                )
                                .accessibilityElement()
                                .accessibilityLabel("Queue width")
                                .accessibilityValue("\(Int(width)) points")
                                .accessibilityAdjustableAction { direction in
                                    let end = adjustedWidth(direction == .increment ? 10 : -10)
                                    if end != startingWidth { presentation.saveWidth(end) }
                                }
                        }
                        .ignoresSafeArea(.container, edges: .top)
                        .frame(width: width, height: geometry.size.height)
                        .background {
                            if reservesTitlebarSpace {
                                QueueToolbarSpace(width: width)
                            }
                        }
                        .transition(.move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isVisible)
        }
    }
}

/// Lay out the page at each width so its background extension stays under the sidebar during the slide.
private struct AnimatedPageWidth: ViewModifier, Animatable {
    var width: CGFloat

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(width: width)
    }
}

/// SwiftUI's hosting view resets the cursor on every move, overriding AppKit cursor rects,
/// so the cursor is set from SwiftUI.
private struct ResizeCursor: ViewModifier {
    let width: CGFloat
    let range: ClosedRange<CGFloat>

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            // The queue widens as its leading edge moves outward.
            let directions: FrameResizeDirection.Set =
                width >= range.upperBound ? .inward : width <= range.lowerBound ? .outward : .all
            content.pointerStyle(.frameResize(position: .leading, directions: directions))
        } else {
            content.onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.resizeLeftRight.set()
                case .ended: NSCursor.arrow.set()
                }
            }
        }
    }
}

/// Reserve the queue's part of the title bar using the window's public accessory API.
private struct QueueToolbarSpace: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        let spacer = view.accessory.view
        if spacer.frame.width != width {
            spacer.setFrameSize(NSSize(width: width, height: spacer.frame.height))
        }
    }

    final class AnchorView: NSView {
        let accessory = NSTitlebarAccessoryViewController()

        override init(frame: NSRect) {
            super.init(frame: frame)
            accessory.layoutAttribute = .trailing
            accessory.view = NSView()
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow next: NSWindow?) {
            if next !== window, let window, let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                window.removeTitlebarAccessoryViewController(at: index)
            }
            super.viewWillMove(toWindow: next)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, !window.titlebarAccessoryViewControllers.contains(accessory) {
                window.addTitlebarAccessoryViewController(accessory)
            }
        }
    }
}
