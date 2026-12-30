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
        guard let host = panel.contentViewController as? NSHostingController<BatteryMenuSurface>,
              let anchor = currentAnchor(for: sender) else { return }
        BatteryMonitor.shared.refresh()
        host.view.layoutSubtreeIfNeeded()
        // The window's fittingSize can reflect its previous frame, not the SwiftUI
        // content, when the panel is reopened after display sleep.
        let size = host.sizeThatFits(in: CGSize(width: panel.frame.width, height: anchor.visibleFrame.height))
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        panelAnchor = anchor
        visibility.isVisible = true
        positionPanel(size: size)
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
