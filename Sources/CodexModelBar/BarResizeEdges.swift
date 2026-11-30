import AppKit

struct BarResizeEdges: OptionSet {
    let rawValue: UInt8

    static let left = Self(rawValue: 1 << 0)
    static let right = Self(rawValue: 1 << 1)
    static let bottom = Self(rawValue: 1 << 2)
    static let top = Self(rawValue: 1 << 3)

    // Partition the perimeter into disjoint regions so a corner always wins over an edge.
    static func regions(in bounds: CGRect) -> [(Self, CGRect)] {
        let inset = min(5, bounds.width / 2, bounds.height / 2)
        guard inset > 0 else { return [] }
        let cornerWidth = min(14, bounds.width / 2)
        let cornerHeight = min(14, bounds.height / 2)
        let left = bounds.minX
        let bottom = bounds.minY
        let right = bounds.maxX
        let top = bounds.maxY
        let regions: [(Self, CGRect)] = [
            ([.left, .bottom], CGRect(x: left, y: bottom, width: cornerWidth, height: inset)),
            ([.left, .bottom], CGRect(x: left, y: bottom + inset, width: inset, height: cornerHeight - inset)),
            ([.right, .bottom], CGRect(x: right - cornerWidth, y: bottom, width: cornerWidth, height: inset)),
            ([.right, .bottom], CGRect(x: right - inset, y: bottom + inset, width: inset, height: cornerHeight - inset)),
            ([.left, .top], CGRect(x: left, y: top - inset, width: cornerWidth, height: inset)),
            ([.left, .top], CGRect(x: left, y: top - cornerHeight, width: inset, height: cornerHeight - inset)),
            ([.right, .top], CGRect(x: right - cornerWidth, y: top - inset, width: cornerWidth, height: inset)),
            ([.right, .top], CGRect(x: right - inset, y: top - cornerHeight, width: inset, height: cornerHeight - inset)),
            (.left, CGRect(x: left, y: bottom + cornerHeight, width: inset, height: bounds.height - cornerHeight * 2)),
            (.right, CGRect(x: right - inset, y: bottom + cornerHeight, width: inset, height: bounds.height - cornerHeight * 2)),
            (.bottom, CGRect(x: left + cornerWidth, y: bottom, width: bounds.width - cornerWidth * 2, height: inset)),
            (.top, CGRect(x: left + cornerWidth, y: top - inset, width: bounds.width - cornerWidth * 2, height: inset)),
        ]
        return regions.filter { !$0.1.isEmpty }
    }

    var cursor: NSCursor {
        if #available(macOS 15, *) {
            switch self {
            case [.left, .top]: return .frameResize(position: .topLeft, directions: .all)
            case [.right, .top]: return .frameResize(position: .topRight, directions: .all)
            case [.left, .bottom]: return .frameResize(position: .bottomLeft, directions: .all)
            case [.right, .bottom]: return .frameResize(position: .bottomRight, directions: .all)
            case .left: return .frameResize(position: .left, directions: .all)
            case .right: return .frameResize(position: .right, directions: .all)
            case .top: return .frameResize(position: .top, directions: .all)
            default: return .frameResize(position: .bottom, directions: .all)
            }
        }
        switch self {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }

    /// Resize from the grabbed edge while keeping the opposite edge fixed where the screen permits.
    func frame(from start: CGRect, delta: CGPoint, in visible: CGRect,
               minimumWidth: CGFloat, minimumHeight: (CGFloat) -> CGFloat) -> CGRect {
        let widthDelta = contains(.left) ? -delta.x : (contains(.right) ? delta.x : 0)
        let heightDelta = contains(.bottom) ? -delta.y : (contains(.top) ? delta.y : 0)
        let widthLimit = contains(.left) ? start.maxX - visible.minX : visible.maxX - start.minX
        let heightLimit = contains(.bottom) ? start.maxY - visible.minY : visible.maxY - start.minY
        let width = min(max(minimumWidth, start.width + widthDelta), max(minimumWidth, widthLimit))
        let requiredHeight = minimumHeight(width)
        let height = min(max(requiredHeight, start.height + heightDelta), max(requiredHeight, heightLimit))
        let origin = CGPoint(x: contains(.left) ? start.maxX - width : start.minX,
                             y: contains(.bottom) ? start.maxY - height : start.minY)
        return Self.clamp(CGRect(origin: origin, size: CGSize(width: width, height: height)), to: visible)
    }

    static func clamp(_ frame: CGRect, to visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return CGRect(x: min(max(frame.minX, visible.minX), visible.maxX - width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - height),
                      width: width, height: height)
    }
}
