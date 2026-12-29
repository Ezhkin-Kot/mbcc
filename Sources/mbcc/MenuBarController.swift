import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuPanelVisibility: ObservableObject {
    @Published var isVisible = false
}

private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}

@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = MenuPanel(contentRect: CGRect(x: 0, y: 0, width: 310, height: 300),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let visibility = MenuPanelVisibility()
    private var observation: AnyCancellable?
    private var panelAnchor: (point: CGPoint, visibleFrame: CGRect)?

    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass surface draws its own edge; don't add a rectangular window shadow.
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let host = NSHostingController(rootView: BatteryMenuSurface(visibility: visibility) { [weak self] size in
            self?.positionPanel(size: size)
        })
        host.sizingOptions = []
        panel.contentViewController = host
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.imagePosition = .imageRight
            button.setAccessibilityIdentifier("mbcc-status")
        }
        let battery = BatteryMonitor.shared
        observation = battery.$status.removeDuplicates()
            .combineLatest(battery.$expectedCharging.removeDuplicates())
            .sink { [weak self] status, expected in self?.update(status, expectedCharging: expected) }
    }

    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        if panel.isVisible {
            hidePanel()
            return
        }
        guard let view = panel.contentViewController?.view, let anchor = currentAnchor(for: sender) else { return }
        let fitting = view.fittingSize
        panelAnchor = anchor
        visibility.isVisible = true
        positionPanel(size: fitting.width > 0 && fitting.height > 0 ? fitting : panel.frame.size)
        panel.makeKeyAndOrderFront(sender)
    }

    func windowDidResignKey(_ notification: Notification) { hidePanel() }

    @objc private func screenParametersChanged() { hidePanel() }

    private func hidePanel() {
        panelAnchor = nil
        visibility.isVisible = false
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func currentAnchor(for button: NSStatusBarButton) -> (point: CGPoint, visibleFrame: CGRect)? {
        let screens = NSScreen.screens
        let pointer = NSEvent.mouseLocation
        // If AppKit hasn't updated the status item after a display change, a menu
        // bar click still identifies the right display and a usable horizontal anchor.
        let clickScreen: NSScreen? = switch NSApp.currentEvent?.type {
        case .leftMouseUp, .leftMouseDown:
            screens.first { $0.frame.contains(pointer) && pointer.y >= $0.visibleFrame.maxY }
        default: nil
        }
        if let window = button.window {
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let screen = screens.first(where: { $0.frame.contains(center) }),
               rect.width > 0, rect.height > 0, rect.maxY >= screen.visibleFrame.maxY,
               clickScreen == nil || rect.insetBy(dx: -2, dy: -2).contains(pointer) {
                return (CGPoint(x: rect.midX, y: rect.minY), screen.visibleFrame)
            }
        }
        guard let screen = clickScreen else { return nil }
        return (CGPoint(x: pointer.x, y: screen.visibleFrame.maxY), screen.visibleFrame)
    }

    private func positionPanel(size: CGSize) {
        guard visibility.isVisible, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0, let anchor = panelAnchor else { return }
        let frame = anchor.visibleFrame
        let x = max(frame.minX + 6, min(anchor.point.x - size.width / 2, frame.maxX - size.width - 6))
        let y = min(anchor.point.y, frame.maxY) - size.height - 5
        let target = CGRect(origin: CGPoint(x: x, y: y), size: size)
        if panel.frame != target {
            panel.setFrame(target, display: panel.isVisible)
        }
    }

    private func update(_ status: BatteryStatus?, expectedCharging: Bool?) {
        guard let button = item.button else { return }
        let presentation = BatteryAppearance(status, expectedCharging: expectedCharging)
        let percent = status?.percentage.map { "\($0)%" } ?? "—"
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 1.5
        button.attributedTitle = NSAttributedString(string: percent, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white,
            .shadow: shadow
        ])
        button.image = presentation.icon(percentage: status?.percentage)
        button.setAccessibilityLabel("mbcc battery: \(percent), \(presentation.description)")
        button.toolTip = "\(percent) · \(presentation.description)"
    }
}

enum BatteryAppearance {
    case battery, charging, pluggedIn, unknown

    init(_ status: BatteryStatus?, expectedCharging: Bool? = nil) {
        let charging = status?.onExternalPower == true
            ? (expectedCharging ?? status?.isCharging) : status?.isCharging
        if charging == true { self = .charging }
        else if status?.onExternalPower == true { self = .pluggedIn }
        else if status?.onExternalPower == false { self = .battery }
        else { self = .unknown }
    }

    var description: String {
        switch self {
        case .battery: "On battery"
        case .charging: "Charging"
        case .pluggedIn: "Plugged in, not charging"
        case .unknown: "Power source unavailable"
        }
    }

    var tint: NSColor? {
        switch self {
        case .battery, .unknown: nil
        case .charging: NSColor(srgbRed: 0.22, green: 0.78, blue: 0.43, alpha: 1)
        case .pluggedIn: NSColor(srgbRed: 0.23, green: 0.60, blue: 0.99, alpha: 1)
        }
    }

    var symbol: String {
        switch self {
        case .battery: "battery.100percent"
        case .charging: "bolt.fill"
        case .pluggedIn: "powerplug.fill"
        case .unknown: "questionmark"
        }
    }

    @MainActor func icon(percentage: Int?) -> NSImage {
        let tint: NSColor?
        switch self {
        case .charging: tint = NSColor(srgbRed: 44.0 / 255, green: 170.0 / 255, blue: 75.0 / 255, alpha: 1)
        case .pluggedIn: tint = NSColor(srgbRed: 3.0 / 255, green: 118.0 / 255, blue: 227.0 / 255, alpha: 1)
        case .battery, .unknown: tint = nil
        }
        let appearance = self
        let fraction = CGFloat(percentage ?? 0) / 100
        let image = NSImage(size: NSSize(width: 28, height: 18), flipped: false) { _ in
            let outline = tint == nil ? NSColor.black.withAlphaComponent(0.62) : NSColor(white: 0.62, alpha: 1)
            outline.setStroke()
            let shell = NSBezierPath(roundedRect: NSRect(x: 2, y: 3.5, width: 22.5, height: 11),
                                     xRadius: 3.25, yRadius: 3.25)
            shell.lineWidth = 0.75
            shell.stroke()
            outline.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: NSRect(x: 25.75, y: 7, width: 1.5, height: 4),
                         xRadius: 0.75, yRadius: 0.75).fill()
            if fraction > 0 {
                (tint ?? .black).setFill()
                let width = max(1, 19.5 * fraction)
                let radius = min(2, width / 2)
                NSBezierPath(roundedRect: NSRect(x: 3.5, y: 5, width: width, height: 8),
                             xRadius: radius, yRadius: radius).fill()
            }
            func drawBadge(_ path: NSBezierPath) {
                path.lineJoinStyle = .round
                path.lineWidth = 2.0
                NSColor(white: 0.08, alpha: 0.9).setStroke()
                path.stroke()
                NSColor.white.setFill()
                path.fill()
            }
            switch appearance {
            case .charging:
                let bolt = NSBezierPath()
                bolt.move(to: NSPoint(x: 15.2, y: 16.3))
                for (x, y) in [(8.95, 8.3), (12.4, 8.3), (10.95, 1.9),
                               (17.55, 10.7), (13.95, 10.7)] {
                    bolt.line(to: NSPoint(x: x, y: y))
                }
                bolt.close()
                drawBadge(bolt)
            case .pluggedIn:
                let plug = NSBezierPath()
                func line(_ x: CGFloat, _ y: CGFloat) { plug.line(to: NSPoint(x: x, y: y)) }
                func curve(_ x: CGFloat, _ y: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
                    plug.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: x1, y: y1),
                               controlPoint2: NSPoint(x: x2, y: y2))
                }
                plug.move(to: NSPoint(x: 12.125, y: 2.95))
                line(12.125, 7.1)
                curve(9.5, 10.25, 10.55, 7.55, 9.5, 8.65)
                line(9.5, 13.45)
                line(10.8, 13.45)
                line(10.8, 15.3)
                curve(12.45, 15.3, 10.8, 16.4, 12.45, 16.4)
                line(12.45, 13.45)
                line(14.05, 13.45)
                line(14.05, 15.3)
                curve(15.7, 15.3, 14.05, 16.4, 15.7, 16.4)
                line(15.7, 13.45)
                line(17, 13.45)
                line(17, 10.25)
                curve(14.375, 7.1, 17, 8.65, 15.95, 7.55)
                line(14.375, 2.95)
                curve(12.125, 2.95, 14.375, 1.7, 12.125, 1.7)
                plug.close()
                drawBadge(plug)
            case .battery, .unknown: break
            }
            return true
        }
        // Let macOS pick the monochrome contrast against the wallpaper; retain color for AC states.
        image.isTemplate = tint == nil
        return image
    }
}
