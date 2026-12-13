import UIKit
import SwiftUI

/// The keys a phone's keyboard lacks, above it: Esc, Tab, Shift-Tab, a sticky Ctrl,
/// arrows, Home and End, `/` and `-`, and the replies an agent most often wants. With a
/// hardware keyboard attached only Esc and Ctrl stay.
struct KeyboardAccessoryBar: View {
    @ObservedObject var state: KeyboardAccessoryState
    var key: (TerminalKey, TerminalModifiers) -> Void
    var text: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                button("esc") { key(.escape, []) }
                Toggle(isOn: $state.controlLatched) {
                    Text("ctrl").font(Self.font)
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .accessibilityLabel("Control")
                if !state.hardwareKeyboard {
                    button("tab") { key(.tab, []) }
                    button("⇧tab", label: "Shift Tab") { key(.tab, .shift) }
                    symbol("arrow.left", "Left") { key(.left, []) }
                    symbol("arrow.down", "Down") { key(.down, []) }
                    symbol("arrow.up", "Up") { key(.up, []) }
                    symbol("arrow.right", "Right") { key(.right, []) }
                    button("home") { key(.home, []) }
                    button("end") { key(.end, []) }
                    button("/") { text("/") }
                    button("-") { text("-") }
                    Divider().frame(height: 18)
                    ForEach(["yes", "continue", "y"], id: \.self) { reply in
                        button(reply, label: "Reply \(reply)") { text(reply + "\r") }
                    }
                    symbol("return", "Return") { key(.enter, []) }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
        .frame(height: KeyboardAccessoryState.barHeight)
        .background(.bar)
    }

    /// Small, so the bar takes as little of the screen as it can.
    private static let font = Font.system(.footnote, design: .monospaced)

    private func button(_ title: String, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Self.font)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel(label ?? title)
    }

    private func symbol(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.footnote.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel(label)
    }
}

/// The bar's state: the latched Ctrl, and whether a hardware keyboard is attached.
@MainActor
final class KeyboardAccessoryState: ObservableObject {
    /// Ctrl applies to the next key, then lets go.
    @Published var controlLatched = false

    /// A hardware keyboard is in use: the on-screen keyboard stays hidden. A connected
    /// keyboard alone doesn't say so; one in a bag still leaves the on-screen keyboard up.
    @Published private(set) var hardwareKeyboard = false

    /// The bar's own height; a keyboard frame not much taller is the bar alone.
    static let barHeight: CGFloat = 34

    private var observers: [NSObjectProtocol] = []

    init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            MainActor.assumeIsolated {
                self?.keyboardFrameChanged(frame, screenHeight: UIScreen.main.bounds.height)
            }
        })
    }

    /// Reads the keyboard frame: with only the bar (and the system's shortcut row) on
    /// screen, typing comes from a hardware keyboard.
    func keyboardFrameChanged(_ frame: CGRect, screenHeight: CGFloat) {
        let visible = max(0, min(frame.maxY, screenHeight) - frame.minY)
        guard visible > 0 else { return }
        let hardware = visible < Self.barHeight + 120
        if hardware != hardwareKeyboard { hardwareKeyboard = hardware }
    }

    /// Takes the latched Ctrl for a key about to be sent. Unlatched, it changes nothing:
    /// every assignment publishes, redrawing the bar, and an input view that changes
    /// under the on-screen keyboard stops its held delete key from repeating.
    func consumeControl() -> Bool {
        guard controlLatched else { return false }
        controlLatched = false
        return true
    }
}
