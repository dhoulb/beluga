import SwiftUI
import AppKit
import Combine
import VoiceAssistantLibrary

// MARK: - Timer overlay controller

/// Shows timers beside the notch. A new timer shows in full ("⏰ Pasta (4
/// min)") for a few seconds, then shrinks to a small "⏰ 4m" to the right of
/// the notch. A ringing timer grows again, pulses and plays a sound until it
/// is clicked, the hotkey is pressed or the user says "stop".
final class TimerOverlayController {
    private let timers: TimerStore
    let state = TimerOverlayState()
    private var panel: TimerPanel?
    private var cancellables = Set<AnyCancellable>()
    private var refresh: Timer?
    private var sound: Timer?
    private var ringStarted: Date?

    /// How long a new timer shows in full.
    static let showFor: TimeInterval = 4
    /// How long the sound plays before it stops by itself (the timer stays shown).
    static let soundFor: TimeInterval = 60
    /// A ringing timer nobody stops is dismissed after this.
    static let ringFor: TimeInterval = 5 * 60

    init(timers: TimerStore) {
        self.timers = timers
        timers.$items.combineLatest(timers.$ringing, timers.$lastAdded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        // The countdown and the "show in full" time change every second.
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
    }

    /// Clicking the panel: stop a ringing timer, else show the timers in full.
    func clicked() {
        if timers.isRinging {
            timers.dismissRinging()
        } else {
            state.expandedUntil = Date().addingTimeInterval(Self.showFor)
            update()
        }
    }

    private func update(now: Date = Date()) {
        if let added = timers.lastAdded, now.timeIntervalSince(added) < Self.showFor,
           (state.expandedUntil ?? .distantPast) < added.addingTimeInterval(Self.showFor) {
            state.expandedUntil = added.addingTimeInterval(Self.showFor)
        }
        state.now = now
        state.items = timers.items
        state.ringingItems = timers.ringing
        updateSound(now: now)

        guard state.isVisible else {
            panel?.orderOut(nil)
            return
        }
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let geometry = NotchGeometry(screen: screen)
        state.hasNotch = geometry.hasNotch
        panel.setFrame(Self.frame(for: state, geometry: geometry, on: screen), display: true)
        panel.orderFrontRegardless()
    }

    private func updateSound(now: Date) {
        guard timers.isRinging else {
            ringStarted = nil
            sound?.invalidate()
            sound = nil
            return
        }
        let started = ringStarted ?? now
        ringStarted = started
        if now.timeIntervalSince(started) > Self.ringFor {
            timers.dismissRinging()
            return
        }
        if sound == nil, now.timeIntervalSince(started) < Self.soundFor {
            NSSound(named: "Glass")?.play()
            sound = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self, let started = self.ringStarted, Date().timeIntervalSince(started) < Self.soundFor else {
                    timer.invalidate()
                    return
                }
                NSSound(named: "Glass")?.play()
            }
        }
    }

    private func makePanel() -> TimerPanel {
        let panel = TimerPanel()
        let view = TimerView(state: state, onClick: { [weak self] in self?.clicked() })
        let hosting = NSHostingView(rootView: view)
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        return panel
    }

    /// The panel hugs its content, so it never blocks clicks on the menu bar
    /// beside it. On a notch screen it starts under the notch's right edge.
    static func frame(for state: TimerOverlayState, geometry: NotchGeometry, on screen: NSScreen) -> NSRect {
        let font = NSFont.systemFont(ofSize: TimerView.fontSize, weight: .medium)
        let textWidth = state.lines.map { ($0.text as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let rowHeight = geometry.hasNotch ? geometry.topInset : 24
        // Expanded with several timers: one row each, below the first.
        let extra = CGFloat(max(0, state.lines.count - 1)) * TimerView.rowHeight
        let height = rowHeight + extra + (extra > 0 ? 6 : 0)
        if geometry.hasNotch {
            let notchRight = screen.frame.midX + geometry.notchWidth / 2
            let width = TimerView.overlap + textWidth + 26
            return NSRect(x: notchRight - TimerView.overlap, y: screen.frame.maxY - height, width: width, height: height)
        }
        let width = textWidth + 26
        let top = screen.frame.maxY - geometry.topInset - 6
        return NSRect(x: screen.frame.midX + 40, y: top - height, width: width, height: height)
    }
}

// MARK: - State

/// What the timer panel shows.
final class TimerOverlayState: ObservableObject {
    @Published var now = Date()
    /// Waiting timers, soonest first.
    @Published var items: [TimerItem] = []
    /// Ringing timers.
    @Published var ringingItems: [TimerItem] = []
    @Published var expandedUntil: Date?
    @Published var hasNotch = true

    var isVisible: Bool { !items.isEmpty || !ringingItems.isEmpty }
    var isRinging: Bool { !ringingItems.isEmpty }
    var isExpanded: Bool { isRinging || (expandedUntil.map { $0 > now } ?? false) }

    /// Most timers shown in the small strip; the rest are "+N".
    static let smallMax = 3

    /// One line of the panel; ringing lines are orange.
    struct Line: Equatable {
        var text: String
        var ringing: Bool
    }

    /// Small: every timer's time on one line ("⏰ 45s · 4m · 1h 20m +2").
    /// Expanded (new, clicked or ringing): one line per timer, ringing ones
    /// first ("⏰ Pasta", "⏰ Tea (4 min)"), so several are easy to see
    /// (Dave, 2026-12-14).
    var lines: [Line] {
        if isExpanded {
            return ringingItems.map { Line(text: "⏰ \($0.label)", ringing: true) }
                + items.map { Line(text: "⏰ \($0.title(now: now))", ringing: false) }
        }
        guard !items.isEmpty else { return [] }
        let times = items.prefix(Self.smallMax).map { Self.short(until: $0.fireDate, now: now) }
        let more = items.count > Self.smallMax ? " +\(items.count - Self.smallMax)" : ""
        return [Line(text: "⏰ " + times.joined(separator: " · ") + more, ringing: false)]
    }

    /// All lines, for animation.
    var text: String { lines.map(\.text).joined(separator: "\n") }

    /// "45s", "4m", "1h 20m".
    static func short(until date: Date, now: Date) -> String {
        TimerCommands.remaining(until: date, now: now)
            .replacingOccurrences(of: " min", with: "m")
            .replacingOccurrences(of: " h", with: "h")
            .replacingOccurrences(of: " s", with: "s")
    }
}

// MARK: - Panel

/// Borderless panel beside the notch. Unlike the notch panel it takes
/// clicks (to stop a ringing timer), but never focus.
final class TimerPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - View

/// Black shape joined to the notch's right edge, with the timer text.
struct TimerView: View {
    @ObservedObject var state: TimerOverlayState
    var onClick: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let fontSize: CGFloat = 12
    /// Height of each extra row when several timers show in full.
    static let rowHeight: CGFloat = 18
    /// How far the shape reaches under the notch, so the two look joined.
    static let overlap: CGFloat = 16

    var body: some View {
        TimelineView(.animation(paused: !state.isRinging || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let pulse = state.isRinging && !reduceMotion ? 1 + 0.08 * sin(2 * Double.pi * time / 0.8) : 1
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(state.lines.enumerated()), id: \.offset) { index, line in
                    Text(line.text)
                        .font(.system(size: Self.fontSize, weight: .medium))
                        .foregroundColor(line.ringing ? .orange : .white)
                        .scaleEffect(line.ringing ? pulse : 1, anchor: .leading)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(height: index == 0 ? nil : Self.rowHeight)
                }
            }
            .padding(.top, state.lines.count > 1 ? 6 : 0)
            .padding(.leading, state.hasNotch ? Self.overlap + 8 : 13)
            .padding(.trailing, 13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.lines.count > 1 ? .topLeading : .leading)
            .background(shape.fill(Color.black))
            .contentShape(Rectangle())
            .onTapGesture(perform: onClick)
        }
        .animation(.easeInOut(duration: 0.25), value: state.text)
    }

    private var shape: AnyShape {
        if state.hasNotch { return AnyShape(TimerShape(radius: 10)) }
        return AnyShape(Capsule())
    }
}

/// Flat top and left (under the notch), rounded bottom-right corner.
struct TimerShape: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(radius, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
