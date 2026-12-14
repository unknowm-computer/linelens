import AppKit
import SwiftUI

/// A session override menu that fills its grid column, including the clickable area.
struct ResultOptionPicker<Option: CaseIterable & Equatable>: NSViewRepresentable {
    let label: String
    @Binding var selection: Option?
    let title: KeyPath<Option, String>
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.setAccessibilityLabel(label)
        button.addItem(withTitle: "설정 기본값 사용")
        button.addItems(withTitles: Option.allCases.map { $0[keyPath: title] })
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectOption(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        button.isEnabled = isEnabled
        button.selectItem(at: context.coordinator.options.firstIndex(of: selection) ?? 0)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: 24)
    }

    @MainActor final class Coordinator: NSObject {
        let options: [Option?] = [nil] + Option.allCases.map(Optional.some)
        var selection: Binding<Option?>

        init(selection: Binding<Option?>) { self.selection = selection }

        @objc func selectOption(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard options.indices.contains(index) else { return }
            selection.wrappedValue = options[index]
        }
    }
}
