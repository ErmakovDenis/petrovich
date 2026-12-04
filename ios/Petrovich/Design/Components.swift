import SwiftUI

struct SurfaceCard<Content: View>: View {
    @Environment(\.petrovichColors) private var c
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 18
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        // Обязательный VStack: иначе модификаторы (фон/clip) на TupleView
        // применяются к каждому child отдельно — карточка рвётся на узкие столбики.
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(c.surface)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    /// Нижний отступ под системный TabView — контент ScrollView/List не прячется под «Главная/Парк/…».
    func petrovichTabScrollInset(_ extra: CGFloat = 12) -> some View {
        safeAreaPadding(.bottom, extra)
    }
}

struct SectionLabel: View {
    @Environment(\.petrovichColors) private var c
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(PetrovichFont.ui(12, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(c.muted)
            .padding(.top, 6)
    }
}

struct PrimaryButton: View {
    @Environment(\.petrovichColors) private var c
    let title: String
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PetrovichFont.ui(16, weight: .bold))
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .foregroundStyle(c.onAccent)
                .background(enabled ? c.accent : c.faint)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .disabled(!enabled)
    }
}

struct SoftButton: View {
    @Environment(\.petrovichColors) private var c
    let title: String
    var enabled: Bool = true
    var fill: Color? = nil
    var ink: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PetrovichFont.ui(16, weight: .bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .foregroundStyle(ink ?? c.ink)
                .background(fill ?? c.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(c.line, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .disabled(!enabled)
    }
}

struct PChip: View {
    @Environment(\.petrovichColors) private var c
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PetrovichFont.ui(14, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(selected ? c.bg : c.ink)
                .background(selected ? c.ink : c.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(selected ? c.ink : c.line, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct SettingsSwitchRow: View {
    @Environment(\.petrovichColors) private var c
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PetrovichFont.ui(15, weight: .semibold))
                    .foregroundStyle(c.ink)
                Text(subtitle)
                    .font(PetrovichFont.ui(13))
                    .foregroundStyle(c.muted)
            }
        }
        .tint(c.accent)
        .padding(.vertical, 8)
    }
}

extension Anomaly {
    /// SF Symbol по kind — как Android `Anomaly.kindIcon()`.
    var kindSystemImage: String {
        switch kind {
        case "drain", "drop", "fuel_drain": return "fuelpump"
        case "power": return "bolt.fill"
        case "volt": return "battery.25"
        case "overheat": return "thermometer.medium"
        case "oil": return "drop.fill"
        case "brake": return "car.side"
        case "towing", "speed_without_movement": return "exclamationmark.triangle"
        case "nodata", "data_gap", "data_gap_channel_unavailable", "data_gap_all_channels_unavailable",
             "data_gap_signal_unavailable", "data_gap_gps_unavailable", "telemetry_gap":
            return "wifi.slash"
        default: return "exclamationmark.triangle"
        }
    }
}

extension AnomalySeverity {
    func color(in c: PetrovichColors) -> Color {
        switch self {
        case .critical: return c.high
        case .warning: return c.med
        case .info: return c.low
        }
    }

    func softColor(in c: PetrovichColors) -> Color {
        switch self {
        case .critical: return c.highSoft
        case .warning: return c.medSoft
        case .info: return c.lowSoft
        }
    }
}
