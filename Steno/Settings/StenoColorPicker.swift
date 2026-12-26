import StenoKit
import SwiftUI

/// The five colors as swatches with their names. One is always chosen, and the arrow keys move
/// between them as in any group of radio buttons.
struct StenoColorPicker: View {
    @Binding var selection: StenoColor
    @FocusState private var focused: StenoColor?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(StenoColor.allCases) { color in
                Button { selection = color } label: {
                    StenoColorSwatch(color: color, isSelected: color == selection, isFocused: color == focused)
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($focused, equals: color)
                .accessibilityLabel(color.name)
                .accessibilityAddTraits(color == selection ? .isSelected : [])
                .accessibilityIdentifier("settings.appearance.color.\(color.rawValue)")
            }
        }
        .onMoveCommand { direction in
            switch direction {
            case .left, .up: move(-1)
            case .right, .down: move(1)
            @unknown default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color")
    }

    private func move(_ step: Int) {
        let colors = StenoColor.allCases
        guard let index = colors.firstIndex(of: focused ?? selection), colors.indices.contains(index + step) else { return }
        selection = colors[index + step]
        focused = selection
    }
}

private struct StenoColorSwatch: View {
    let color: StenoColor
    let isSelected: Bool
    let isFocused: Bool
    @Environment(\.groveTheme) private var theme

    var body: some View {
        // Each swatch is a small piece of the glass in its own color.
        let own = GroveTheme.resolve(color: color, scheme: theme.scheme, increaseContrast: theme.increaseContrast)
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(own.forestGradient)
                .frame(width: 52, height: 36)
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(own.creamColor)
                    }
                }
                .padding(4)
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(isSelected || isFocused ? own.accentColor : .clear, lineWidth: isFocused ? 3 : 2)
                }
            Text(color.name)
                .settingsFont(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(theme.inkColor)
        }
        .frame(minWidth: 68)
        .contentShape(Rectangle())
    }
}
