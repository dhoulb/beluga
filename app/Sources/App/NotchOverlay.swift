import SwiftUI
import AppKit
import Combine
import VoiceAssistantLibrary

// MARK: - Notch Overlay Controller

/// Shows the conversation emoji in a small black panel that drops down from
/// the MacBook notch (spec §4). On screens without a notch it shows a small
/// pill at the top centre, under the menu bar.
final class NotchOverlayController {
    private let model: VoiceAssistantModel
    private let presentation = NotchPresentation()
    private var panel: NotchPanel?
    private var cancellable: AnyCancellable?
    private var hideWorkItem: DispatchWorkItem?

    init(model: VoiceAssistantModel) {
        self.model = model
        cancellable = model.$overlay
            .map(\.isVisible)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                if visible {
                    self?.show()
                } else {
                    self?.hide()
                }
            }
    }

    private func show() {
        hideWorkItem?.cancel()
        hideWorkItem = nil

        guard let screen = NotchGeometry.preferredScreen() else { return }
        let geometry = NotchGeometry(screen: screen)
        presentation.geometry = geometry

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(geometry.panelFrame(on: screen), display: true)
        panel.orderFrontRegardless()

        // Expand on the next run loop, so SwiftUI animates from collapsed.
        DispatchQueue.main.async {
            self.presentation.isExpanded = true
        }
    }

    private func hide() {
        presentation.isExpanded = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.presentation.isExpanded else { return }
            self.panel?.orderOut(nil)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func makePanel() -> NotchPanel {
        let panel = NotchPanel()
        let view = NotchView(model: model, presentation: presentation)
        let hosting = NSHostingView(rootView: view)
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        return panel
    }
}

// MARK: - Presentation State

/// Expanded or collapsed, and the geometry of the current screen.
final class NotchPresentation: ObservableObject {
    @Published var isExpanded = false
    @Published var geometry = NotchGeometry.fallback
}

// MARK: - Geometry

/// Size and position of the notch (or of the pill on screens without one).
struct NotchGeometry: Equatable {
    /// Width of the hardware notch (0 when there is none).
    var notchWidth: CGFloat
    /// Height of the notch, or of the menu bar when there is no notch.
    var topInset: CGFloat
    var hasNotch: Bool

    /// Height of the area under the notch that shows the emoji.
    static let contentHeight: CGFloat = 40
    static let fallback = NotchGeometry(notchWidth: 0, topInset: 24, hasNotch: false)

    init(notchWidth: CGFloat, topInset: CGFloat, hasNotch: Bool) {
        self.notchWidth = notchWidth
        self.topInset = topInset
        self.hasNotch = hasNotch
    }

    init(screen: NSScreen) {
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            self.init(notchWidth: screen.frame.width - left.width - right.width, topInset: top, hasNotch: true)
        } else {
            let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
            self.init(notchWidth: 0, topInset: max(menuBarHeight, 0), hasNotch: false)
        }
    }

    /// The screen with a notch, else the main screen.
    static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    /// Size of the black shape when expanded.
    var expandedSize: CGSize {
        if hasNotch {
            return CGSize(width: notchWidth + 24, height: topInset + Self.contentHeight)
        }
        return CGSize(width: 64, height: Self.contentHeight)
    }

    /// Size of the black shape when collapsed (hidden in the notch).
    var collapsedSize: CGSize {
        if hasNotch {
            return CGSize(width: notchWidth, height: topInset)
        }
        return CGSize(width: 64, height: 0)
    }

    /// Panel frame: room for the expanded shape, its spring overshoot and a
    /// reaction popping to twice its size.
    func panelFrame(on screen: NSScreen) -> NSRect {
        let size = expandedSize
        let width = size.width + 40
        let height = size.height + 36
        let topY = hasNotch ? screen.frame.maxY : screen.frame.maxY - topInset - 6
        return NSRect(x: screen.frame.midX - width / 2, y: topY - height, width: width, height: height)
    }
}

// MARK: - Panel

/// Borderless, click-through panel that sits above the menu bar on all
/// Spaces and never takes focus.
final class NotchPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Allow the panel to overlap the menu bar and the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Shape

/// Flat top (joined to the notch), rounded bottom corners.
struct NotchShape: Shape {
    var bottomRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(bottomRadius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - View

/// The black notch panel with one pulsing emoji.
struct NotchView: View {
    @ObservedObject var model: VoiceAssistantModel
    @ObservedObject var presentation: NotchPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popScale: CGFloat = 1

    var body: some View {
        let geometry = presentation.geometry
        let expanded = presentation.isExpanded
        let size = expanded ? geometry.expandedSize : geometry.collapsedSize

        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if geometry.hasNotch {
                    NotchShape(bottomRadius: 14)
                        .fill(Color.black)
                } else {
                    Capsule()
                        .fill(Color.black)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            // Outside the clip, so a reaction can pop past the notch's edge.
            .overlay(alignment: .bottom) {
                emoji
                    .frame(height: NotchGeometry.contentHeight)
                    .opacity(expanded ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, geometry.hasNotch ? 0 : 6)
        .animation(expandAnimation, value: expanded)
        .onChange(of: model.overlay.popCount) { _ in
            pop()
        }
    }

    private var expandAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.78)
    }

    private var emoji: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Text(model.overlay.emoji)
                // Status icons (👂 💭 💬) are a little smaller than reactions.
                .font(.system(size: model.overlay.motion == .reaction ? 22 : 17))
                .scaleEffect(pulseScale(at: time) * popScale)
                .animation(.easeInOut(duration: 0.2), value: model.overlay.emoji)
        }
    }

    /// Pulse speed and depth for each motion: listening is slow, thinking is
    /// faster, errors do not pulse.
    private func pulseScale(at time: TimeInterval) -> CGFloat {
        guard !reduceMotion else { return 1 }
        let period: Double
        let amplitude: Double
        switch model.overlay.motion {
        case .listening:
            period = 1.6
            amplitude = 0.06
        case .reaction:
            period = 1.6
            amplitude = 0.05
        case .thinking:
            period = 0.6
            amplitude = 0.07
        case .speaking:
            period = 1.0
            amplitude = 0.05
        case .error:
            return 1
        }
        let phase = sin(2 * Double.pi * time / period)
        return CGFloat(1 + amplitude + amplitude * phase)
    }

    /// Reaction pop: grow to twice the size fast, then spring back to normal.
    private func pop() {
        guard !reduceMotion, model.overlay.motion == .reaction else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            popScale = NotchView.popPeak
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) {
                popScale = 1
            }
        }
    }

    /// How big a reaction gets at the top of its pop.
    static let popPeak: CGFloat = 2
}
