import DevelopPanels
import EditEngine
import SwiftUI

/// Right-side inspector shown when a `T1` text clip is selected.
public struct VideoTextInspectorView: View {
    public let clip: TextOverlayClip
    public let isTrackLocked: Bool
    public let onChange: (TextOverlayClip, Bool) -> Void
    public let onResetStyle: () -> Void
    public let onDelete: () -> Void

    @State private var isContentExpanded = true
    @State private var isSecondaryExpanded = false
    @State private var isTypographyExpanded = true
    @State private var isAppearanceExpanded = true
    @State private var isTransformExpanded = true

    public init(
        clip: TextOverlayClip,
        isTrackLocked: Bool = false,
        onChange: @escaping (TextOverlayClip, Bool) -> Void,
        onResetStyle: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.clip = clip
        self.isTrackLocked = isTrackLocked
        self.onChange = onChange
        self.onResetStyle = onResetStyle
        self.onDelete = onDelete
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    contentSection
                    presetStripSection
                    typographySection
                    appearanceSection
                    transformAndTimingSection
                }
            }
            .disabled(isTrackLocked)
            .opacity(isTrackLocked ? 0.65 : 1.0)

            Divider().background(DevelopTheme.divider)
            footerActions
        }
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("T1")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color(red: 0.56, green: 0.34, blue: 0.92))
                .cornerRadius(3)

            Text("文字属性")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            Spacer()

            if isTrackLocked {
                Label("已锁定", systemImage: "lock.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.96, green: 0.72, blue: 0.22))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.96, green: 0.72, blue: 0.22).opacity(0.16))
                    .cornerRadius(3)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private var footerActions: some View {
        HStack(spacing: 8) {
            Button(action: onResetStyle) {
                Label("重置样式", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isTrackLocked)

            Button(role: .destructive, action: onDelete) {
                Label("删除文字", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.red)
            .disabled(isTrackLocked)
        }
        .padding(10)
        .background(Color(white: 0.12))
    }

    // MARK: - Sections

    private var contentSection: some View {
        PanelSection(title: "文字内容", isExpanded: $isContentExpanded) {
            TextEditor(text: binding(\.text, commit: true))
                .font(.system(size: 12))
                .foregroundStyle(DevelopTheme.labelPrimary)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 62, maxHeight: 110)
                .background(DevelopTheme.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border, lineWidth: 1)
                )
                .cornerRadius(4)

            DisclosureGroup("副文字（双语预留）", isExpanded: $isSecondaryExpanded) {
                TextEditor(text: secondaryTextBinding)
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 42, maxHeight: 74)
                    .background(DevelopTheme.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border, lineWidth: 1)
                    )
                    .cornerRadius(4)
                    .padding(.top, 4)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(DevelopTheme.labelSecondary)
        }
    }

    private var presetStripSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快速样式")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TextStylePreset.builtInPresets) { preset in
                        let isActive = clip.style.presetID == preset.id
                        Button {
                            var updated = clip
                            updated.style = preset.style
                            if updated.secondaryText == nil, preset.sampleSecondaryText != nil {
                                updated.secondaryText = preset.sampleSecondaryText
                            }
                            onChange(updated, true)
                        } label: {
                            Text(preset.name)
                                .font(.system(size: 10, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? .white : DevelopTheme.labelSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    isActive
                                        ? Color(red: 0.56, green: 0.34, blue: 0.92)
                                        : DevelopTheme.fieldBackground
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(isActive ? Color(red: 0.74, green: 0.56, blue: 1.0) : DevelopTheme.border, lineWidth: 1)
                                )
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.vertical, 8)
        .background(DevelopTheme.panelBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DevelopTheme.divider).frame(height: 1)
        }
    }

    private var typographySection: some View {
        PanelSection(title: "排版", isExpanded: $isTypographyExpanded) {
            HStack {
                Text("字体")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Picker("", selection: binding(\.style.fontName, commit: true)) {
                    ForEach(TextStylePreset.availableFontChoices, id: \.fontName) { choice in
                        Text(choice.displayName).tag(choice.fontName)
                    }
                    if !TextStylePreset.availableFontChoices.contains(where: { $0.fontName == clip.style.fontName }) {
                        Text(clip.style.fontName).tag(clip.style.fontName)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 158)
            }

            inspectorSlider(
                title: "字号比例",
                value: binding(\.style.fontSizeRatio),
                range: TextOverlayStyle.fontSizeRatioRange,
                format: { String(format: "%.1f%%", $0 * 100.0) }
            )

            HStack {
                Text("对齐方式")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(TextOverlayAlignment.allCases) { alignment in
                        let selected = clip.style.alignment == alignment
                        Button {
                            var updated = clip
                            updated.style.alignment = alignment
                            onChange(updated, true)
                        } label: {
                            Image(systemName: alignment.systemImage)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(selected ? .white : DevelopTheme.labelSecondary)
                                .frame(width: 28, height: 22)
                                .background(selected ? DevelopTheme.accent : DevelopTheme.fieldBackground)
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .help(alignment.displayName)
                    }
                }
            }

            inspectorSlider(
                title: "字距",
                value: binding(\.style.letterSpacing),
                range: TextOverlayStyle.letterSpacingRange,
                format: { String(format: "%.1f", $0) }
            )

            inspectorSlider(
                title: "行距",
                value: binding(\.style.lineSpacing),
                range: TextOverlayStyle.lineSpacingRange,
                format: { String(format: "%.1f", $0) }
            )
        }
    }

    private var appearanceSection: some View {
        PanelSection(title: "外观", isExpanded: $isAppearanceExpanded) {
            HStack {
                Text("文字颜色")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                ColorPicker("", selection: textColorBinding, supportsOpacity: false)
                    .labelsHidden()
            }

            Divider().background(DevelopTheme.border)

            Toggle("描边", isOn: strokeEnabledBinding)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            if clip.style.strokeColorHex != nil && clip.style.strokeWidth > 0 {
                HStack {
                    Text("描边颜色")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Spacer()
                    ColorPicker("", selection: strokeColorBinding, supportsOpacity: false)
                        .labelsHidden()
                }
                inspectorSlider(
                    title: "描边粗细",
                    value: binding(\.style.strokeWidth),
                    range: 0.5...TextOverlayStyle.strokeWidthRange.upperBound,
                    format: { String(format: "%.1f", $0) }
                )
            }

            Divider().background(DevelopTheme.border)

            Toggle("阴影", isOn: binding(\.style.shadowEnabled, commit: true))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            if clip.style.shadowEnabled {
                inspectorSlider(
                    title: "阴影强度",
                    value: binding(\.style.shadowOpacity),
                    range: 0.0...1.0,
                    format: { String(format: "%.0f%%", $0 * 100.0) }
                )
                inspectorSlider(
                    title: "阴影模糊",
                    value: binding(\.style.shadowRadius),
                    range: TextOverlayStyle.shadowRadiusRange,
                    format: { String(format: "%.1f", $0) }
                )
            }

            Divider().background(DevelopTheme.border)

            Toggle("底框", isOn: backgroundEnabledBinding)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            if clip.style.backgroundColorHex != nil && clip.style.backgroundOpacity > 0.001 {
                HStack {
                    Text("底框颜色")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Spacer()
                    ColorPicker("", selection: backgroundColorBinding, supportsOpacity: false)
                        .labelsHidden()
                }
                inspectorSlider(
                    title: "底框不透明度",
                    value: binding(\.style.backgroundOpacity),
                    range: 0.05...1.0,
                    format: { String(format: "%.0f%%", $0 * 100.0) }
                )
                inspectorSlider(
                    title: "圆角",
                    value: binding(\.style.backgroundCornerRadius),
                    range: TextOverlayStyle.backgroundCornerRadiusRange,
                    format: { String(format: "%.0f", $0) }
                )
                inspectorSlider(
                    title: "内边距",
                    value: binding(\.style.backgroundPadding),
                    range: TextOverlayStyle.backgroundPaddingRange,
                    format: { String(format: "%.0f", $0) }
                )
            }
        }
    }

    private var transformAndTimingSection: some View {
        PanelSection(title: "变换与淡入淡出", isExpanded: $isTransformExpanded) {
            HStack {
                Text("位置")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Button("居中") {
                    var updated = clip
                    updated.normalizedX = 0.5
                    updated.normalizedY = 0.5
                    onChange(updated, true)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            inspectorSlider(
                title: "位置 X",
                value: binding(\.normalizedX),
                range: 0.0...1.0,
                format: { String(format: "%.0f%%", $0 * 100.0) }
            )

            inspectorSlider(
                title: "位置 Y",
                value: binding(\.normalizedY),
                range: 0.0...1.0,
                format: { String(format: "%.0f%%", $0 * 100.0) }
            )

            inspectorSlider(
                title: "缩放",
                value: binding(\.scale),
                range: TextOverlayClip.scaleRange,
                format: { String(format: "%.0f%%", $0 * 100.0) }
            )

            HStack(spacing: 6) {
                inspectorSlider(
                    title: "旋转",
                    value: binding(\.rotationDegrees),
                    range: TextOverlayClip.rotationRange,
                    format: { String(format: "%.0f°", $0) }
                )
                Button("0°") {
                    var updated = clip
                    updated.rotationDegrees = 0
                    onChange(updated, true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(abs(clip.rotationDegrees) > 0.01 ? DevelopTheme.accent : DevelopTheme.labelMuted)
                .padding(.top, 14)
            }

            inspectorSlider(
                title: "不透明度",
                value: binding(\.opacity),
                range: 0.0...1.0,
                format: { String(format: "%.0f%%", $0 * 100.0) }
            )

            Divider().background(DevelopTheme.border)

            inspectorSlider(
                title: "淡入时长",
                value: binding(\.style.fadeInSeconds),
                range: 0.0...2.0,
                format: { String(format: "%.2fs", $0) }
            )

            inspectorSlider(
                title: "淡出时长",
                value: binding(\.style.fadeOutSeconds),
                range: 0.0...2.0,
                format: { String(format: "%.2fs", $0) }
            )
        }
    }

    // MARK: - Controls & Bindings

    private func inspectorSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: @escaping (Double) -> String
    ) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title)
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Text(format(value.wrappedValue))
                    .font(DevelopTheme.valueFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }
            Slider(value: value, in: range) { editing in
                if !editing {
                    onChange(clip, true)
                }
            }
            .controlSize(.mini)
            .tint(DevelopTheme.accent)
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<TextOverlayClip, T>, commit: Bool = false) -> Binding<T> {
        Binding(
            get: { clip[keyPath: keyPath] },
            set: { newValue in
                var updated = clip
                updated[keyPath: keyPath] = newValue
                onChange(updated, commit)
            }
        )
    }

    private var secondaryTextBinding: Binding<String> {
        Binding(
            get: { clip.secondaryText ?? "" },
            set: { newValue in
                var updated = clip
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.secondaryText = trimmed.isEmpty ? nil : newValue
                onChange(updated, true)
            }
        )
    }

    private var textColorBinding: Binding<Color> {
        Binding(
            get: { Color(textOverlayHex: clip.style.textColorHex, fallback: .white) },
            set: { newColor in
                var updated = clip
                updated.style.textColorHex = newColor.textOverlayHexString
                onChange(updated, true)
            }
        )
    }

    private var strokeEnabledBinding: Binding<Bool> {
        Binding(
            get: { clip.style.strokeColorHex != nil && clip.style.strokeWidth > 0 },
            set: { enabled in
                var updated = clip
                if enabled {
                    updated.style.strokeColorHex = updated.style.strokeColorHex ?? "#000000"
                    updated.style.strokeWidth = max(2.0, updated.style.strokeWidth)
                } else {
                    updated.style.strokeWidth = 0
                }
                onChange(updated, true)
            }
        )
    }

    private var strokeColorBinding: Binding<Color> {
        Binding(
            get: { Color(textOverlayHex: clip.style.strokeColorHex ?? "#000000", fallback: .black) },
            set: { newColor in
                var updated = clip
                updated.style.strokeColorHex = newColor.textOverlayHexString
                onChange(updated, true)
            }
        )
    }

    private var backgroundEnabledBinding: Binding<Bool> {
        Binding(
            get: { clip.style.backgroundColorHex != nil && clip.style.backgroundOpacity > 0.001 },
            set: { enabled in
                var updated = clip
                if enabled {
                    updated.style.backgroundColorHex = updated.style.backgroundColorHex ?? "#121518"
                    updated.style.backgroundOpacity = max(0.65, updated.style.backgroundOpacity)
                } else {
                    updated.style.backgroundOpacity = 0.0
                }
                onChange(updated, true)
            }
        )
    }

    private var backgroundColorBinding: Binding<Color> {
        Binding(
            get: { Color(textOverlayHex: clip.style.backgroundColorHex ?? "#121518", fallback: .black) },
            set: { newColor in
                var updated = clip
                updated.style.backgroundColorHex = newColor.textOverlayHexString
                onChange(updated, true)
            }
        )
    }
}
