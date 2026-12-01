import AppKit
import SwiftUI

enum MenuBarStatus: String {
    case idle = "대기"
    case recognizing = "인식 중"
    case paused = "일시정지"

    @MainActor var image: NSImage {
        switch self {
        case .idle: Self.idleImage
        case .recognizing: Self.recognizingImage
        case .paused: Self.pausedImage
        }
    }

    @MainActor private static let idleImage = MenuBarStatus.idle.makeImage()
    @MainActor private static let recognizingImage = MenuBarStatus.recognizing.makeImage()
    @MainActor private static let pausedImage = MenuBarStatus.paused.makeImage()

    @MainActor private func makeImage() -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let symbol = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        let image = NSImage(size: size, flipped: false) { bounds in
            symbol?.draw(in: bounds)
            guard self != .idle, let context = NSGraphicsContext.current?.cgContext else { return true }

            let paused = self == .paused
            let badgeSize = paused ? CGSize(width: 5.5, height: 6) : CGSize(width: 5, height: 5)
            let badge = CGRect(x: bounds.maxX - badgeSize.width - 0.5, y: bounds.minY + 0.5,
                               width: badgeSize.width, height: badgeSize.height)
            // Clear the whole lower-right bracket so its tip cannot show up as a stray dot beside the badge.
            context.clear(CGRect(x: bounds.maxX - 8.25, y: bounds.minY, width: 8.25, height: 7.75))

            context.setFillColor(CGColor(gray: 0, alpha: 1))
            if paused {
                for x in [badge.minX, badge.maxX - 2] {
                    let bar = CGRect(x: x, y: badge.minY, width: 2, height: badge.height)
                    context.addPath(CGPath(roundedRect: bar, cornerWidth: 0.75, cornerHeight: 0.75, transform: nil))
                }
                context.fillPath()
            } else {
                context.fillEllipse(in: badge)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "LineLens · \(rawValue)"
        return image
    }
}

extension AppModel {
    var menuBarStatus: MenuBarStatus {
        guard hasTarget, !isSelecting else { return .idle }
        return isPaused ? .paused : .recognizing
    }
}

struct MenuBarStatusIcon: View {
    let model: AppModel

    var body: some View {
        let status = model.menuBarStatus
        Image(nsImage: status.image)
            .accessibilityLabel("LineLens · \(status.rawValue)")
            .help("LineLens · \(status.rawValue)")
    }
}
