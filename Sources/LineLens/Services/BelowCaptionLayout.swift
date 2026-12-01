import AppKit
import LineLensCore

struct BelowCaptionLayout {
    private struct Item: Equatable {
        let id: UUID
        let source: CGRect
        let text: String?
    }

    private var bounds = CGRect.zero
    private var items: [Item] = []
    private var frames: [UUID: CGRect] = [:]
    private static let gap: CGFloat = 3

    mutating func frames(for blocks: [TextBlock], in capture: CGRect, topInset: CGFloat) throws -> [UUID: CGRect] {
        let inset = min(max(topInset, 0), capture.height)
        let bounds = CGRect(x: capture.minX, y: capture.minY + inset, width: capture.width, height: capture.height - inset)
        let items = blocks.compactMap { block -> Item? in
            let source = CaptureGeometry.resolve(block.rect, in: capture).intersection(bounds)
            guard !source.isEmpty else { return nil }
            let text = block.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Item(id: block.id, source: source, text: text == block.source || text == "" ? nil : text)
        }
        if self.bounds == bounds, self.items == items { return frames }

        var next: [UUID: CGRect] = [:]
        // Later batch responses must not displace captions that are already visible.
        if self.bounds == bounds, self.items.count == items.count,
           zip(self.items, items).allSatisfy({ $0.id == $1.id && $0.source == $1.source }) {
            for (old, new) in zip(self.items, items) where old == new {
                next[new.id] = frames[new.id]
            }
        }
        let gap = Self.gap
        var occupied = (items.map(\.source) + next.values).map { $0.insetBy(dx: -gap, dy: -gap) }
            .sorted { $0.minY < $1.minY }
        for item in items {
            try Task.checkCancellation()
            guard next[item.id] == nil, let text = item.text else { continue }
            let width = min(max(item.source.width, 140), bounds.width)
            guard width > 8 else { continue }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let measured = (text as NSString).boundingRect(with: CGSize(width: width - 8, height: 120),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: paragraph])
            let size = CGSize(width: width, height: ceil(measured.height) + 8)
            guard let rect = Self.place(size, near: item.source, in: bounds, occupied: occupied) else { continue }
            next[item.id] = rect
            let padded = rect.insetBy(dx: -gap, dy: -gap)
            occupied.insert(padded, at: occupied.firstIndex { $0.minY > padded.minY } ?? occupied.endIndex)
        }
        self.items = items
        self.bounds = bounds
        frames = next
        return next
    }

    private static func place(_ size: CGSize, near source: CGRect, in bounds: CGRect, occupied: [CGRect]) -> CGRect? {
        guard size.height <= bounds.height else { return nil }
        let x = min(source.minX, bounds.maxX - size.width)
        let below = CGRect(origin: CGPoint(x: x, y: source.maxY + gap), size: size)
        let sideY = min(source.minY, bounds.maxY - size.height)
        let nearby = [
            below,
            CGRect(origin: CGPoint(x: source.maxX + gap, y: sideY), size: size),
            CGRect(origin: CGPoint(x: source.minX - gap - size.width, y: sideY), size: size),
            CGRect(origin: CGPoint(x: x, y: source.minY - gap - size.height), size: size),
        ]
        if let rect = nearby.first(where: { candidate in
            bounds.contains(candidate) && !occupied.contains { !$0.intersection(candidate).isEmpty }
        }) { return rect }

        // A dense table can have a clear strip below or above several rows.
        // Inspect vertical gaps in the same column without stepping pixel by pixel.
        var top = bounds.minY
        var closest: CGRect?
        func considerGap(endingAt bottom: CGFloat) {
            guard bottom - top >= size.height else { return }
            let y = min(max(below.minY, top), bottom - size.height)
            if let closest, abs(closest.minY - below.minY) <= abs(y - below.minY) { return }
            closest = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        for obstacle in occupied where obstacle.maxX > below.minX && obstacle.minX < below.maxX {
            considerGap(endingAt: max(bounds.minY, obstacle.minY))
            top = max(top, obstacle.maxY)
        }
        considerGap(endingAt: bounds.maxY)
        return closest
    }
}
