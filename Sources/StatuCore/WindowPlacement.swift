import CoreGraphics
import Foundation

public enum WindowPreset: String, CaseIterable, Sendable {
    case left = "Left", right = "Right", fill = "Fill", center = "Center"
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"
    case leftWide = "Left ⅔", rightWide = "Right ⅔", smaller = "Smaller", larger = "Larger"

    public func frame(in area: CGRect, current: CGRect) -> CGRect {
        let half = area.width / 2
        let height = area.height / 2
        switch self {
        case .fill: return area
        case .center, .smaller, .larger:
            let scale: CGFloat = self == .center ? 1 : self == .smaller ? 0.9 : 1.1
            let w = min(area.width, current.width * scale)
            let h = min(area.height, current.height * scale)
            let x = self == .center ? area.midX : current.midX
            let y = self == .center ? area.midY : current.midY
            return CGRect(x: max(area.minX, min(x - w/2, area.maxX - w)),
                          y: max(area.minY, min(y - h/2, area.maxY - h)), width: w, height: h)
        default:
            let right = [.right, .rightWide, .topRight, .bottomRight].contains(self)
            let bottom = self == .bottomLeft || self == .bottomRight
            let w = self == .leftWide || self == .rightWide ? area.width * 2/3 : half
            let h = bottom || self == .topLeft || self == .topRight ? height : area.height
            return CGRect(x: right ? area.maxX - w : area.minX, y: bottom ? area.midY : area.minY,
                          width: w, height: h)
        }
    }
}

public struct SavedWindowFrame: Codable, Sendable {
    public let display: UInt32
    /// Mission Control desktop number, starting at 1. Nil in layouts saved before desktops were recorded.
    public let desktop: Int?
    private let relative: CGRect

    public init(frame: CGRect, area: CGRect, display: UInt32, desktop: Int? = nil) {
        self.display = display
        self.desktop = desktop
        relative = CGRect(x: (frame.minX - area.minX)/area.width, y: (frame.minY - area.minY)/area.height,
                          width: frame.width/area.width, height: frame.height/area.height)
    }

    public func frame(in area: CGRect) -> CGRect {
        let w = min(area.width, relative.width * area.width)
        let h = min(area.height, relative.height * area.height)
        return CGRect(x: area.minX + max(0, min(relative.minX * area.width, area.width - w)),
                      y: area.minY + max(0, min(relative.minY * area.height, area.height - h)),
                      width: w, height: h)
    }
}
