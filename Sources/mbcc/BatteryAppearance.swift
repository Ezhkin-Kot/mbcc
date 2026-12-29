import AppKit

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
