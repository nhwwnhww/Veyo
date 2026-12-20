import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

// MARK: - Shared Styling Helpers for Video/Text Views

extension Color {
    init(textOverlayHex hex: String, fallback: Color = .white) {
        guard let rgba = TextOverlayStyle.parseHexColor(hex) else {
            self = fallback
            return
        }
        self = Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    var textOverlayHexString: String {
        let nsColor = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.white
        return TextOverlayStyle.hexString(
            r: Double(nsColor.redComponent),
            g: Double(nsColor.greenComponent),
            b: Double(nsColor.blueComponent)
        )
    }
}

/// Shared SwiftUI preview/canvas text renderer matching `TextOverlayRenderer` metrics
/// (`fontSizeRatio`, `scaleFactor`, stroke outline, shadow, rounded background box).
struct TextOverlayStyledContentView: View {
    let text: String
    let secondaryText: String?
    let style: TextOverlayStyle
    let canvasHeight: CGFloat
    var maxWidth: CGFloat? = nil

    private var scaleFactor: CGFloat {
        CGFloat(TextOverlayStyle.scaleFactor(forCanvasHeight: Double(max(1, canvasHeight))))
    }

    private var primaryFontSize: CGFloat {
        CGFloat(style.resolvedFontSize(forCanvasHeight: Double(max(1, canvasHeight))))
    }

    private var secondaryFontSize: CGFloat {
        max(8.0, primaryFontSize * 0.72)
    }

    private var horizontalAlignment: HorizontalAlignment {
        switch style.alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var textAlignment: TextAlignment {
        switch style.alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var hasBackground: Bool {
        style.backgroundColorHex != nil && style.backgroundOpacity > 0.001
    }

    private var hasStroke: Bool {
        style.strokeColorHex != nil && style.strokeWidth > 0.01
    }

    private var normalizedSecondary: String? {
        guard let raw = secondaryText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var letterSpacing: CGFloat {
        CGFloat(style.letterSpacing) * scaleFactor
    }

    private var lineSpacing: CGFloat {
        CGFloat(style.lineSpacing) * scaleFactor
    }

    private var strokeRadius: CGFloat {
        max(0, CGFloat(style.strokeWidth) * scaleFactor)
    }

    private var shadowColor: Color {
        style.shadowEnabled
            ? Color.black.opacity(style.shadowOpacity)
            : Color.clear
    }

    private var shadowRadius: CGFloat {
        style.shadowEnabled ? max(0, CGFloat(style.shadowRadius) * scaleFactor) : 0
    }

    private var shadowOffsetY: CGFloat {
        style.shadowEnabled ? 2.0 * scaleFactor : 0
    }

    private var bgPaddingX: CGFloat {
        hasBackground ? max(0, CGFloat(style.backgroundPadding) * scaleFactor * 1.4) : 0
    }

    private var bgPaddingY: CGFloat {
        hasBackground ? max(0, CGFloat(style.backgroundPadding) * scaleFactor * 0.85) : 0
    }

    private var bgCornerRadius: CGFloat {
        max(0, CGFloat(style.backgroundCornerRadius) * scaleFactor)
    }

    var body: some View {
        let fgColor = Color(textOverlayHex: style.textColorHex, fallback: .white)
        let strokeColor = Color(textOverlayHex: style.strokeColorHex ?? "#000000", fallback: .black)

        VStack(alignment: horizontalAlignment, spacing: max(2, lineSpacing * 0.8)) {
            if !text.isEmpty || normalizedSecondary == nil {
                outlinedText(
                    content: text.isEmpty ? "双击输入文字" : text,
                    fontSize: primaryFontSize,
                    kerning: letterSpacing,
                    fillColor: text.isEmpty ? fgColor.opacity(0.45) : fgColor,
                    strokeColor: strokeColor,
                    strokeOffset: strokeRadius
                )
            }

            if let normalizedSecondary {
                outlinedText(
                    content: normalizedSecondary,
                    fontSize: secondaryFontSize,
                    kerning: letterSpacing * 0.6,
                    fillColor: fgColor.opacity(0.85),
                    strokeColor: strokeColor,
                    strokeOffset: strokeRadius * 0.85
                )
            }
        }
        .multilineTextAlignment(textAlignment)
        .lineSpacing(lineSpacing)
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, bgPaddingX)
        .padding(.vertical, bgPaddingY)
        .background {
            if hasBackground, let bgHex = style.backgroundColorHex {
                RoundedRectangle(cornerRadius: bgCornerRadius, style: .continuous)
                    .fill(Color(textOverlayHex: bgHex, fallback: .black).opacity(style.backgroundOpacity))
            }
        }
        .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowOffsetY)
    }

    @ViewBuilder
    private func outlinedText(
        content: String,
        fontSize: CGFloat,
        kerning: CGFloat,
        fillColor: Color,
        strokeColor: Color,
        strokeOffset: CGFloat
    ) -> some View {
        let font = resolvedFont(size: fontSize)
        if hasStroke && strokeOffset > 0.1 {
            let d = max(0.6, strokeOffset * 0.72)
            let diag = d * 0.7071
            ZStack {
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: -d, y: 0)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: d, y: 0)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: 0, y: -d)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: 0, y: d)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: -diag, y: -diag)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: diag, y: -diag)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: -diag, y: diag)
                Text(content).font(font).kerning(kerning).foregroundStyle(strokeColor).offset(x: diag, y: diag)
                Text(content).font(font).kerning(kerning).foregroundStyle(fillColor)
            }
        } else {
            Text(content)
                .font(font)
                .kerning(kerning)
                .foregroundStyle(fillColor)
        }
    }

    private func resolvedFont(size: CGFloat) -> Font {
        if let nsFont = NSFont(name: style.fontName, size: size) {
            return Font(nsFont)
        }
        return .system(size: size, weight: .semibold)
    }
}

// MARK: - VideoTextLibraryView

/// Left-sidebar Text Preset library intended to be embedded under the "文字" tab
/// alongside "素材 | 转场" in `VideoMediaBinView`.
public struct VideoTextLibraryView: View {
    public let presets: [TextStylePreset]
    public let onAddPreset: (TextStylePreset) -> Void

    public init(
        presets: [TextStylePreset] = TextStylePreset.builtInPresets,
        onAddPreset: @escaping (TextStylePreset) -> Void
    ) {
        self.presets = presets
        self.onAddPreset = onAddPreset
    }

    private func adaptiveColumnCount(for width: CGFloat) -> Int {
        if width >= 500 {
            return 4
        } else if width >= 360 {
            return 3
        } else {
            return 2
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)
            autoCaptionBanner
            Divider().background(DevelopTheme.divider)

            GeometryReader { proxy in
                let columnCount = adaptiveColumnCount(for: proxy.size.width)
                let columns = Array(
                    repeating: GridItem(.flexible(), spacing: 8),
                    count: columnCount
                )
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(presets) { preset in
                            TextStylePresetCard(
                                preset: preset,
                                onAdd: { onAddPreset(preset) }
                            )
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(DevelopTheme.panelBackground)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("文字预设")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            Text("\(presets.count)")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)

            Spacer()

            Text("T1")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(Color(red: 0.78, green: 0.56, blue: 1.0))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color(red: 0.45, green: 0.25, blue: 0.78).opacity(0.28))
                .cornerRadius(3)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private var autoCaptionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DevelopTheme.labelMuted)

            VStack(alignment: .leading, spacing: 1) {
                Text("自动字幕 · 即将推出")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.75))
                Text("预留语音识别与双语翻译直写 T1")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            Spacer()

            Text("ASR")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(DevelopTheme.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(DevelopTheme.border, lineWidth: 0.8)
                )
                .cornerRadius(3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(white: 0.13))
        .opacity(0.78)
        .disabled(true)
    }
}

private struct TextStylePresetCard: View {
    let preset: TextStylePreset
    let onAdd: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.12, blue: 0.14),
                        Color(red: 0.17, green: 0.19, blue: 0.22),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                TextOverlayStyledContentView(
                    text: preset.sampleText,
                    secondaryText: preset.sampleSecondaryText,
                    style: previewStyle,
                    canvasHeight: 210
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

                VStack {
                    HStack {
                        Spacer()
                        Button {
                            onAdd()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(
                                    isHovering
                                        ? Color(red: 0.56, green: 0.34, blue: 0.92)
                                        : Color.black.opacity(0.55)
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("添加到 T1 播放头位置")
                    }
                    Spacer()
                }
                .padding(5)
            }
            .frame(height: 66)
            .clipped()

            VStack(alignment: .leading, spacing: 1) {
                Text(preset.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)

                Text(preset.subtitle)
                    .font(.system(size: 9))
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.135))
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isHovering ? Color(red: 0.58, green: 0.36, blue: 0.94) : DevelopTheme.border,
                    lineWidth: isHovering ? 1.2 : 1
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .onTapGesture(count: 2) {
            onAdd()
        }
        .onDrag {
            NSItemProvider(object: "veyo-text-preset:\(preset.id)" as NSString)
        }
    }

    private var previewStyle: TextOverlayStyle {
        var adjusted = preset.style
        // Keep thumbnails readable regardless of full-frame fontSizeRatio extremes.
        adjusted.fontSizeRatio = min(max(preset.style.fontSizeRatio * 1.15, 0.052), 0.090)
        return adjusted
    }
}
