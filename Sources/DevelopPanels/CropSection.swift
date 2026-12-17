import EditEngine
import SwiftUI

/// Lightroom-style inline "裁剪并修齐" (Crop & Straighten) drawer displayed
/// directly below the right-panel tool strip when the Crop tool is active.
struct CropDrawerSection: View {
    @Binding var crop: CropSettings
    @Binding var isCropToolActive: Bool
    let onEditingChanged: (Bool) -> Void

    @State private var lastLockedRatio: AspectRatio = .original

    private var isModified: Bool {
        crop != .none
    }

    private var isAspectLocked: Bool {
        crop.aspectRatio != .free
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Drawer Header
            HStack(spacing: 6) {
                Text("工具:")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
                if isModified {
                    Circle()
                        .fill(DevelopTheme.accent)
                        .frame(width: 5, height: 5)
                }
                Text("裁剪并修齐")
                    .font(DevelopTheme.sectionHeaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)

            // Controls Body
            VStack(alignment: .leading, spacing: 9) {
                // Aspect Ratio + Lock Toggle
                HStack(spacing: 6) {
                    Image(systemName: "aspectratio")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .frame(width: 16)

                    Text("长宽比:")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)

                    Spacer()

                    Picker("", selection: Binding(
                        get: { crop.aspectRatio },
                        set: { newValue in
                            if newValue != .free {
                                lastLockedRatio = newValue
                            }
                            onEditingChanged(true)
                            crop.aspectRatio = newValue
                            onEditingChanged(false)
                        }
                    )) {
                        ForEach(AspectRatio.allCases, id: \.self) { ratio in
                            Text(ratio.displayName).tag(ratio)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 98)

                    Button {
                        onEditingChanged(true)
                        if isAspectLocked {
                            lastLockedRatio = crop.aspectRatio
                            crop.aspectRatio = .free
                        } else {
                            crop.aspectRatio = (lastLockedRatio == .free) ? .original : lastLockedRatio
                        }
                        onEditingChanged(false)
                    } label: {
                        Image(systemName: isAspectLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isAspectLocked ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                            .frame(width: 24, height: 22)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(isAspectLocked ? DevelopTheme.accent.opacity(0.75) : DevelopTheme.border, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isAspectLocked ? "解锁长宽比（自由裁剪）" : "锁定长宽比")
                }

                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 1)

                // Straighten Angle + Quick Zero
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "level")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .frame(width: 16)
                        Text("角度")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Spacer()
                        Button("归零") {
                            onEditingChanged(true)
                            crop.angle = 0
                            onEditingChanged(false)
                        }
                        .buttonStyle(.plain)
                        .font(DevelopTheme.smallActionFont)
                        .foregroundStyle(abs(crop.angle) > 0.01 ? DevelopTheme.accent : DevelopTheme.labelMuted)
                        .disabled(abs(crop.angle) <= 0.01)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(DevelopTheme.border, lineWidth: 0.75)
                        )
                    }

                    ParameterSlider(
                        title: "拉直",
                        value: $crop.angle,
                        range: -45...45,
                        defaultValue: 0,
                        step: 0.1,
                        decimals: 1,
                        unitSuffix: "°",
                        showPlusSign: true,
                        onEditingChanged: onEditingChanged
                    )
                }

                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 1)

                // Rotate & Flip Row
                HStack(spacing: 6) {
                    Text("旋转与翻转")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)

                    Spacer()

                    TransformIconButton(systemName: "rotate.left", help: "逆时针旋转 90° (Cmd+[)") {
                        onEditingChanged(true)
                        crop.quarterTurns = (crop.quarterTurns + 3) % 4
                        onEditingChanged(false)
                    }

                    TransformIconButton(systemName: "rotate.right", help: "顺时针旋转 90° (Cmd+])") {
                        onEditingChanged(true)
                        crop.quarterTurns = (crop.quarterTurns + 1) % 4
                        onEditingChanged(false)
                    }

                    TransformIconButton(
                        systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                        isActive: crop.flipHorizontal,
                        help: "水平翻转"
                    ) {
                        onEditingChanged(true)
                        crop.flipHorizontal.toggle()
                        onEditingChanged(false)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(DevelopTheme.fieldBackground)

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)

            // Footer: 复位 | 关闭
            HStack(spacing: 10) {
                Spacer()

                Button("复位") {
                    onEditingChanged(true)
                    crop = .none
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(isModified ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                .disabled(!isModified)

                Rectangle()
                    .fill(DevelopTheme.border)
                    .frame(width: 1, height: 11)

                Button("关闭") {
                    isCropToolActive = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DevelopTheme.accent)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground.opacity(0.85))

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
        .onAppear {
            if crop.aspectRatio != .free {
                lastLockedRatio = crop.aspectRatio
            }
        }
    }
}

private struct TransformIconButton: View {
    let systemName: String
    var isActive: Bool = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                .frame(width: 28, height: 22)
                .background(isActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private extension AspectRatio {
    var displayName: String {
        switch self {
        case .original: return "原始图像"
        case .free: return "自由"
        case .square: return "1:1 方形"
        case .r4x5: return "4:5"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        }
    }
}
