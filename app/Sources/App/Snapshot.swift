import SwiftUI
import AppKit
import VoiceAssistantLibrary

/// Renders the Settings and Models windows and each notch overlay state to PNG files,
/// then quits. Lets the UI be checked without clicking or screen-recording
/// permission:
///
///     build/Beluga.app/Contents/MacOS/Beluga --snapshot /tmp/beluga-shots
///
/// Windows are drawn with `cacheDisplay`, which renders real AppKit controls
/// (SwiftUI's ImageRenderer draws Form controls as placeholders).
enum Snapshot {
    static func directory() -> URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--snapshot") else { return nil }
        let path = index + 1 < args.count ? args[index + 1] : NSTemporaryDirectory() + "beluga-snapshots"
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// A model on a copy of the user's settings, with no history or timer
    /// files, so switching runner for a shot never changes what the user's
    /// own Beluga uses.
    static func makeModel() -> VoiceAssistantModel {
        let suite = "ai.beluga.app.snapshot"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let domain = Bundle.main.bundleIdentifier ?? "ai.beluga.app"
        for (key, value) in UserDefaults.standard.persistentDomain(forName: domain) ?? [:] {
            defaults.set(value, forKey: key)
        }
        return VoiceAssistantModel(defaults: defaults, modelSetup: ModelSetup(defaults: defaults),
                                   history: HistoryStore(file: nil), timers: TimerStore(file: nil))
    }

    /// Far off every screen: the shots are drawn without showing on the
    /// user's display.
    static let offScreen = NSPoint(x: -30_000, y: -30_000)

    static func run(model: VoiceAssistantModel, into directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let main = BelugaWindows.mainTitle
        BelugaWindows.show(.settings, for: model)
        hideBelugaWindows()
        let setup = model.modelSetup
        let originalRunner = setup.runnerKind
        // Give the Models tab time to find the runner and list models.
        after(4.0) {
            capture(main, "settings.png", height: 1150, into: directory)
            BelugaWindows.show(.models, for: model)
            after(1.0) {
                capture(main, "models-\(originalRunner.rawValue).png", height: 1350, into: directory)
                // The other runners too, then put the user's choice back.
                captureRunners(RunnerKind.allCases.filter { $0 != originalRunner }, setup: setup, into: directory) {
                    setup.runnerKind = originalRunner
                    BelugaWindows.show(.history, for: model)
                    after(1.0) {
                        capture(main, "history.png", height: 700, into: directory)
                        BelugaWindows.show(.learn, for: model)
                        after(1.0) {
                            capture(main, "learn.png", height: 1400, into: directory)
                            NSApp.windows.filter { $0.title == main }.forEach { $0.close() }
                            finish(model: model, into: directory)
                        }
                    }
                }
            }
        }
    }

    /// The Models tab with each of these runners in turn.
    private static func captureRunners(_ runners: [RunnerKind], setup: ModelSetup, into directory: URL, then: @escaping () -> Void) {
        guard let runner = runners.first else { return then() }
        setup.runnerKind = runner
        after(4.0) {
            capture(BelugaWindows.mainTitle, "models-\(runner.rawValue).png", height: 1350, into: directory)
            captureRunners(Array(runners.dropFirst()), setup: setup, into: directory, then: then)
        }
    }

    /// The error window, the notch and the timer panel, then quit.
    private static func finish(model: VoiceAssistantModel, into directory: URL) {
        let setup = model.modelSetup
        BelugaWindows.showError(
            message: "The llama.cpp server isn't responding. Open Models… to check it.",
            heard: "What fruit has its seeds on the outside"
        )
        hideBelugaWindows()
        capture("Beluga Error", "error.png", height: 190, into: directory)
        NSApp.windows.filter { $0.title == "Beluga Error" }.forEach { $0.close() }
        snapshotNotch(model: model, into: directory) {
            snapshotTimers(into: directory) {
                print("Snapshots written to \(directory.path)")
                setup.shutdown()
                NSApp.terminate(nil)
            }
        }
    }

    /// Hides Beluga's windows (they still draw for `cacheDisplay`). macOS keeps
    /// a titled window partly on screen, so off-screen alone left a 40 px strip:
    /// they are also made fully transparent, with no open animation.
    private static func hideBelugaWindows() {
        NSApp.windows.filter { $0.title.hasPrefix("Beluga") }.forEach {
            $0.animationBehavior = .none
            $0.alphaValue = 0
            $0.setFrameOrigin(offScreen)
        }
    }

    /// Resizes a window so all of its form shows, then saves it.
    private static func capture(_ title: String, _ file: String, height: CGFloat, into directory: URL) {
        guard let window = NSApp.windows.first(where: { $0.title == title }) else { return }
        window.setContentSize(NSSize(width: window.frame.width, height: height))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        save(window, to: directory.appendingPathComponent(file))
    }

    private static let notchStates: [(String, OverlayState)] = [
        ("notch-listening", OverlayState(isVisible: true, emoji: OverlayEmoji.listening, motion: .listening, popCount: 0)),
        ("notch-reaction", OverlayState(isVisible: true, emoji: "💀", motion: .reaction, popCount: 1)),
        ("notch-thinking", OverlayState(isVisible: true, emoji: OverlayEmoji.thinking, motion: .thinking, popCount: 1)),
        ("notch-speaking", OverlayState(isVisible: true, emoji: OverlayEmoji.speaking, motion: .speaking, popCount: 1)),
    ]

    private static func snapshotNotch(model: VoiceAssistantModel, into directory: URL, then done: @escaping () -> Void) {
        guard let screen = NotchGeometry.preferredScreen() else { return done() }
        let presentation = NotchPresentation()
        presentation.geometry = NotchGeometry(screen: screen)
        presentation.isExpanded = true

        let panel = NotchPanel()
        let hosting = NSHostingView(rootView: NotchView(model: model, presentation: presentation))
        panel.contentView = hosting
        panel.setFrame(presentation.geometry.panelFrame(on: screen), display: true)
        panel.setFrameOrigin(offScreen)
        // Draw on grey so the black shape's edges show in the PNG.
        panel.backgroundColor = .systemGray
        panel.orderFrontRegardless()

        func step(_ index: Int) {
            guard index < notchStates.count else {
                panel.orderOut(nil)
                return done()
            }
            let (name, state) = notchStates[index]
            model.overlay = state
            after(0.8) {
                save(panel, to: directory.appendingPathComponent("\(name).png"))
                step(index + 1)
            }
        }
        step(0)
    }

    /// The timer panel beside the notch: shrunk, in full, and ringing. Uses
    /// its own state, so the user's real timers are not touched.
    private static func snapshotTimers(into directory: URL, then done: @escaping () -> Void) {
        guard let screen = NotchGeometry.preferredScreen() else { return done() }
        let geometry = NotchGeometry(screen: screen)
        let now = Date()
        let item = TimerItem(kind: .reminder, label: "Doctor's appointment", fireDate: now.addingTimeInterval(4 * 60 + 10))
        let pasta = TimerItem(kind: .timer, label: "Pasta", fireDate: now.addingTimeInterval(9 * 60))
        let tea = TimerItem(kind: .timer, label: "Tea", fireDate: now.addingTimeInterval(45))
        let many = [tea, item, pasta, TimerItem(kind: .alarm, label: "Wake up", fireDate: now.addingTimeInterval(8 * 3600))]
        let shots: [(String, (TimerOverlayState) -> Void)] = [
            ("timer-small", { $0.items = many }),
            ("timer-full", { $0.items = many; $0.expandedUntil = now.addingTimeInterval(60) }),
            ("timer-ringing", { $0.ringingItems = [tea]; $0.items = [item, pasta] }),
        ]
        let panel = TimerPanel()
        panel.backgroundColor = .systemGray

        func step(_ index: Int) {
            guard index < shots.count else {
                panel.orderOut(nil)
                return done()
            }
            let state = TimerOverlayState()
            state.now = now
            state.hasNotch = geometry.hasNotch
            shots[index].1(state)
            panel.contentView = NSHostingView(rootView: TimerView(state: state, onClick: {}))
            var frame = TimerOverlayController.frame(for: state, geometry: geometry, on: screen)
            // A little grey around it, so the shape's edges show.
            frame = frame.insetBy(dx: -8, dy: 0)
            panel.setFrame(frame, display: true)
            panel.setFrameOrigin(offScreen)
            panel.orderFrontRegardless()
            after(0.8) {
                save(panel, to: directory.appendingPathComponent("\(shots[index].0).png"))
                step(index + 1)
            }
        }
        step(0)
    }

    private static func save(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
