import SwiftUI

public enum DevelopTheme {
    // VEYO 微影 — 专业深色暗房色板
    public static let canvasBackground = Color(red: 0.094, green: 0.106, blue: 0.114) // #181B1D 深空石墨
    public static let panelBackground = Color(red: 0.141, green: 0.161, blue: 0.176) // #24292D 雾面炭灰
    public static let surfaceSlate = Color(red: 0.196, green: 0.224, blue: 0.247) // #32393F 深邃板岩
    public static let sectionHeaderBackground = Color(red: 0.173, green: 0.196, blue: 0.216) // #2C3237
    public static let wellBackground = Color(red: 0.094, green: 0.106, blue: 0.114) // #181B1D 深空石墨
    public static let fieldBackground = Color(red: 0.114, green: 0.129, blue: 0.141) // #1D2124
    public static let border = Color(red: 0.196, green: 0.224, blue: 0.247) // #32393F
    public static let divider = Color(red: 0.094, green: 0.106, blue: 0.114).opacity(0.92)

    public static let labelPrimary = Color(red: 0.973, green: 0.980, blue: 0.980) // #F8FAFA 柔和云白
    public static let labelSecondary = Color(red: 0.847, green: 0.875, blue: 0.886) // #D8DFE2 雾面铝灰
    public static let labelMuted = Color(red: 0.306, green: 0.365, blue: 0.400) // #4E5D66 理性岩灰

    public static let accent = Color(red: 0.039, green: 0.729, blue: 0.710) // #0ABAB5 Tiffany Blue
    public static let accentSoft = Color(red: 0.851, green: 0.949, blue: 0.941) // #D9F2F0 轻雾薄荷
    public static let accentForeground = Color(red: 0.094, green: 0.106, blue: 0.114) // #181B1D

    public static let sliderTrackDefault = Color(red: 0.196, green: 0.224, blue: 0.247) // #32393F
    public static let sliderTrackFill = Color(red: 0.039, green: 0.729, blue: 0.710) // #0ABAB5
    public static let sliderThumb = Color(red: 0.973, green: 0.980, blue: 0.980) // #F8FAFA

    public static let sectionHeaderFont = Font.system(size: 11.5, weight: .semibold)
    public static let subheaderFont = Font.system(size: 10.5, weight: .semibold)
    public static let labelFont = Font.system(size: 11, weight: .regular)
    public static let valueFont = Font.system(size: 11, weight: .regular).monospacedDigit()
    public static let smallActionFont = Font.system(size: 10.5, weight: .medium)
}

public struct PanelSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    var isModified: Bool = false
    let onReset: (() -> Void)?
    @ViewBuilder let content: () -> Content

    public init(
        title: String,
        isExpanded: Binding<Bool>,
        isModified: Bool = false,
        onReset: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.isModified = isModified
        self.onReset = onReset
        self.content = content
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10, height: 10)
                        Text(title)
                            .font(DevelopTheme.sectionHeaderFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        if isModified {
                            Circle()
                                .fill(DevelopTheme.accent)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if let onReset {
                    Button("Reset") {
                        onReset()
                    }
                    .buttonStyle(.plain)
                    .font(DevelopTheme.smallActionFont)
                    .foregroundStyle(isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
                    .help("Reset \(title)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)

            if isExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    content()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }
}
