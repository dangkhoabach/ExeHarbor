import AppKit
import SwiftUI

/// The wave of the icon, under the programs that run. It moves only while its window has the
/// keyboard and can be seen, and never with Reduce Motion: a game in front pays nothing for it.
/// Core Animation moves one layer, so the app itself does no work per frame.
struct Water: NSViewRepresentable {
    static let height: CGFloat = 28

    func makeNSView(context: Context) -> WaterView { WaterView() }
    func updateNSView(_ view: WaterView, context: Context) {}
}

final class WaterView: NSView {
    private static let period: CGFloat = 48
    private let wave = CAShapeLayer(), sea = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        wave.fillColor = nil
        wave.lineWidth = 3
        layer?.addSublayer(sea)
        layer?.addSublayer(wave)
        setAccessibilityElement(false)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.addObserver(self, selector: #selector(stateChanged), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(stateChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    static func moves(isKey: Bool, isVisible: Bool, reduceMotion: Bool) -> Bool { isKey && isVisible && !reduceMotion }

    override var wantsUpdateLayer: Bool { true }

    /// Also after a change between light and dark.
    override func updateLayer() {
        wave.strokeColor = NSColor(Palette.accent).cgColor
        sea.backgroundColor = NSColor(Palette.accentSoft).cgColor
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sea.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 12)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -Self.period, y: 0))
        for n in 0..<Int((bounds.width / Self.period).rounded(.up) + 3) * 2 {
            let x = -Self.period + CGFloat(n) * Self.period / 2
            path.addQuadCurve(to: CGPoint(x: x + Self.period / 2, y: 0),
                              control: CGPoint(x: x + Self.period / 4, y: n.isMultiple(of: 2) ? 12 : -12))
        }
        wave.path = path
        wave.position = CGPoint(x: 0, y: 19)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stateChanged()
    }

    @objc private func stateChanged() {
        let moves = window.map {
            Self.moves(isKey: $0.isKeyWindow, isVisible: $0.occlusionState.contains(.visible),
                       reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        } ?? false
        let key = "drift"
        if moves, wave.animation(forKey: key) == nil {
            // One wave to the side and again: the line is the same there, so it never jumps.
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.byValue = Self.period
            drift.duration = 4
            drift.repeatCount = .infinity
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
            wave.add(drift, forKey: key)
        } else if !moves {
            wave.removeAnimation(forKey: key)
        }
    }
}

/// Says whether the window a view is in can be seen: not when it is covered, minimised or hidden.
struct WindowVisibility: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ObserverView { ObserverView() }
    func updateNSView(_ view: ObserverView, context: Context) { view.changed = { isVisible = $0 } }

    final class ObserverView: NSView {
        var changed: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(report), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            report()
        }

        @objc private func report() {
            // After the update SwiftUI may be in the middle of.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                changed?(window?.occlusionState.contains(.visible) == true)
            }
        }
    }
}
