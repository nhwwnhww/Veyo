import EditEngine
import SwiftUI

enum HSLTab: String, CaseIterable, Identifiable {
    case hue = "Hue"
    case saturation = "Saturation"
    case luminance = "Luminance"
    case all = "All"

    var id: String { rawValue }
}

struct MixerHSLTabView: View {
    @Binding var hsl: HSLAdjustments
    let onEditingChanged: (Bool) -> Void

    @State private var selectedTab: HSLTab = .hue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                ForEach(HSLTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 10.5, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(selectedTab == tab ? Color.white.opacity(0.12) : DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(DevelopTheme.wellBackground)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)
            )
            .padding(.bottom, 2)

            if selectedTab == .all {
                allGroupsView
            } else {
                bandSliders(for: selectedTab)
            }
        }
    }

    private var allGroupsView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([HSLTab.hue, .saturation, .luminance]) { tab in
                VStack(alignment: .leading, spacing: 4) {
                    Text(tab.rawValue)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .padding(.top, tab == .hue ? 0 : 2)
                    bandSliders(for: tab)
                }
            }
        }
    }

    private func bandSliders(for tab: HSLTab) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(HSLBand.allCases, id: \.self) { band in
                ParameterSlider(
                    title: band.displayName,
                    value: bandBinding(for: band, tab: tab),
                    range: -100...100,
                    defaultValue: 0,
                    step: 1,
                    decimals: 0,
                    showPlusSign: true,
                    trackGradient: band.trackGradient(for: tab),
                    onEditingChanged: onEditingChanged
                )
            }
        }
    }

    private func bandBinding(for band: HSLBand, tab: HSLTab) -> Binding<Double> {
        Binding(
            get: {
                let adj = hsl[band]
                switch tab {
                case .hue: return adj.hue
                case .saturation: return adj.saturation
                case .luminance: return adj.luminance
                case .all: return adj.hue
                }
            },
            set: { newValue in
                var adj = hsl[band]
                switch tab {
                case .hue: adj.hue = newValue
                case .saturation: adj.saturation = newValue
                case .luminance: adj.luminance = newValue
                case .all: break
                }
                hsl[band] = adj
            }
        )
    }
}

private extension HSLBand {
    var displayName: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .aqua: return "Aqua"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .magenta: return "Magenta"
        }
    }

    var hueDegrees: Double {
        switch self {
        case .red: return 0
        case .orange: return 30
        case .yellow: return 60
        case .green: return 120
        case .aqua: return 180
        case .blue: return 235
        case .purple: return 275
        case .magenta: return 315
        }
    }

    func trackGradient(for tab: HSLTab) -> LinearGradient {
        let baseHue = hueDegrees
        switch tab {
        case .hue, .all:
            let prev = ((baseHue - 35).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360.0
            let mid = baseHue / 360.0
            let next = (baseHue + 35).truncatingRemainder(dividingBy: 360) / 360.0
            return LinearGradient(
                colors: [
                    Color(hue: prev, saturation: 0.78, brightness: 0.85),
                    Color(hue: mid, saturation: 0.78, brightness: 0.85),
                    Color(hue: next, saturation: 0.78, brightness: 0.85)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .saturation:
            let h = baseHue / 360.0
            return LinearGradient(
                colors: [
                    Color(white: 0.48),
                    Color(hue: h, saturation: 0.45, brightness: 0.72),
                    Color(hue: h, saturation: 0.95, brightness: 0.90)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .luminance:
            let h = baseHue / 360.0
            return LinearGradient(
                colors: [
                    Color(hue: h, saturation: 0.70, brightness: 0.20),
                    Color(hue: h, saturation: 0.75, brightness: 0.65),
                    Color(hue: h, saturation: 0.35, brightness: 0.96)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}
