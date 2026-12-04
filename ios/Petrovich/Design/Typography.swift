import SwiftUI
import UIKit

/// Onest / Manrope — как Android `Theme.kt` (`UiFamily` / `DisplayFamily`).
enum PetrovichFont {
    private static let uiCandidates = ["Onest", "Onest-Regular"]
    private static let displayCandidates = ["Manrope", "Manrope-ExtraLight", "Manrope ExtraLight"]

    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let name = resolved(uiCandidates, size: size) {
            return Font.custom(name, size: size).weight(weight)
        }
        return Font.system(size: size, weight: weight, design: .default)
    }

    /// Крупные цифры и заголовки (Manrope).
    static func display(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        if let name = resolved(displayCandidates, size: size) {
            return Font.custom(name, size: size).weight(weight)
        }
        return Font.system(size: size, weight: weight, design: .rounded)
    }

    private static func resolved(_ names: [String], size: CGFloat) -> String? {
        names.first { UIFont(name: $0, size: size) != nil }
    }
}

extension View {
    /// Пунктирная обводка как Android `dashedBorder`.
    func dashedBorder(color: Color, cornerRadius: CGFloat = 18, lineWidth: CGFloat = 1.5) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, dash: [6, 4]))
        )
    }
}
