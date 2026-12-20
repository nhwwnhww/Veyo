import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Right-hand inspector shown in Video Develop `Edit` mode whenever a timeline transition badge is selected.
/// Dynamically builds sliders from the transition's `[CloudEffectParameterSpec]`.
struct VideoTransitionInspectorView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var cloudEffects: CloudEffectsCacheManager
    let clipID: UUID

    private var transition: TimelineTransition? {
        workspace.transition(forClipID: clipID)
    }

    private var catalogEntry: CloudEffectCatalogEntry? {
        guard let transition else { return nil }
        return workspace.resolveTransitionEntry(
            effectID: transition.effectID,
            preferredSource: transition.source
        )?.entry
    }

    private var maxDuration: Double {
        max(
            TimelineTransition.minDurationSeconds,
            min(TimelineTransition.maxDurationSeconds, workspace.maxTransitionOverlap(forClipID: clipID))
        )
    }

    private var installedCloudTransitions: [CloudEffectCatalogEntry] {
        cloudEffects.catalog.items.filter { entry in
            guard entry.kind == .transition else { return false }
            if BuiltInTransitionsLibrary.isBuiltIn(entry.id) { return false }
            switch cloudEffects.installState(for: entry) {
            case .installed, .updateAvailable:
                return true
            default:
                return false
            }
        }
    }

    var body: some View {
        if let transition {
            VStack(spacing: 0) {
                headerBar(transition: transition)
                Divider().background(DevelopTheme.divider)

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        actionRow(transition: transition)
                        basicPropertiesSection(transition: transition)

                        if let specs = catalogEntry?.parameters, !specs.isEmpty {
                            Divider().background(DevelopTheme.divider)
                            dynamicParametersSection(transition: transition, specs: specs)
                        }

                        if let summary = catalogEntry?.summary, !summary.isEmpty {
                            Divider().background(DevelopTheme.divider)
                            Text(summary)
                                .font(.system(size: 10.5))
                                .foregroundStyle(DevelopTheme.labelMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                }
            }
            .background(DevelopTheme.panelBackground)
        } else {
            VStack {
                Spacer()
                Text("未选中转场")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }

    private func headerBar(transition: TimelineTransition) -> some View {
        HStack(spacing: 8) {
            Image(systemName: BuiltInTransitionsLibrary.symbolName(for: transition.effectID))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DevelopTheme.accent)
                .frame(width: 24, height: 24)
                .background(DevelopTheme.accent.opacity(0.16))
                .cornerRadius(5)

            VStack(alignment: .leading, spacing: 1) {
                Text(transition.name)
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(transition.source == .cloud
                         ? "云端 v\(transition.cloudVersion ?? "1.0.0")"
                         : "内置转场")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(transition.source == .cloud ? DevelopTheme.accent : DevelopTheme.labelMuted)
                }
            }

            Spacer()

            Button {
                workspace.removeTransition(fromClipID: clipID)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.9))
                    .frame(width: 24, height: 24)
                    .background(Color(white: 0.17))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("删除转场 (Delete)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private func actionRow(transition: TimelineTransition) -> some View {
        VStack(spacing: 8) {
            Button {
                workspace.previewTransition(forClipID: clipID)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10))
                    Text("从转场前 1 秒播放")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(DevelopTheme.accent)
                .cornerRadius(5)
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Menu {
                    Section("内置转场") {
                        ForEach(BuiltInTransitionsLibrary.entries) { entry in
                            Button {
                                workspace.applyTransition(effectID: entry.id, toClipID: clipID, preferredSource: .builtIn)
                            } label: {
                                if transition.effectID == entry.id && transition.source == .builtIn {
                                    Label(entry.name, systemImage: "checkmark")
                                } else {
                                    Label(entry.name, systemImage: BuiltInTransitionsLibrary.symbolName(for: entry.id))
                                }
                            }
                        }
                    }

                    if !installedCloudTransitions.isEmpty {
                        Section("已下载云端转场") {
                            ForEach(installedCloudTransitions) { entry in
                                Button {
                                    workspace.applyTransition(effectID: entry.id, toClipID: clipID, preferredSource: .cloud)
                                } label: {
                                    if transition.effectID == entry.id && transition.source == .cloud {
                                        Label(entry.name, systemImage: "checkmark")
                                    } else {
                                        Label(entry.name, systemImage: BuiltInTransitionsLibrary.symbolName(for: entry.id))
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10))
                        Text("更换转场")
                            .font(.system(size: 10.5, weight: .medium))
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border, lineWidth: 1)
                    )
                    .cornerRadius(4)
                }
                .menuStyle(.borderlessButton)

                Button {
                    workspace.resetTransitionParameters(forClipID: clipID)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
                        Text("重置参数")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(white: 0.17))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func basicPropertiesSection(transition: TimelineTransition) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("基础属性")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("转场时长 (Duration)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Spacer()
                    Text(String(format: "%.2fs", min(transition.durationSeconds, maxDuration)))
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                }

                Slider(
                    value: Binding(
                        get: { min(max(TimelineTransition.minDurationSeconds, transition.durationSeconds), maxDuration) },
                        set: { newValue in
                            workspace.updateTransitionDuration(
                                forClipID: clipID,
                                durationSeconds: newValue,
                                commitComposition: false
                            )
                        }
                    ),
                    in: TimelineTransition.minDurationSeconds...max(TimelineTransition.minDurationSeconds + 0.01, maxDuration),
                    onEditingChanged: { editing in
                        if !editing {
                            workspace.updateTransitionDuration(
                                forClipID: clipID,
                                durationSeconds: min(transition.durationSeconds, maxDuration),
                                commitComposition: true
                            )
                        }
                    }
                )
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("缓动曲线 (Easing)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelSecondary)

                HStack(spacing: 3) {
                    ForEach(TimelineTransitionEasing.allCases) { easing in
                        let isSelected = transition.easing == easing
                        Button {
                            workspace.updateTransitionEasing(forClipID: clipID, easing: easing)
                        } label: {
                            Text(easing.displayName)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(isSelected ? DevelopTheme.accent : Color(white: 0.17))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func dynamicParametersSection(
        transition: TimelineTransition,
        specs: [CloudEffectParameterSpec]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("效果参数")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)

            ForEach(specs) { spec in
                let currentVal = transition.parameters[spec.key] ?? spec.defaultValue
                let clampedVal = min(max(spec.minValue, currentVal), spec.maxValue)
                let isAngle = spec.key == "angle" || spec.key == "rotationDegrees"

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(spec.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Spacer()
                        Text(isAngle
                             ? String(format: "%.0f°", clampedVal)
                             : String(format: "%.2f", clampedVal))
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }

                    Slider(
                        value: Binding(
                            get: { clampedVal },
                            set: { newValue in
                                workspace.updateTransitionParameter(
                                    forClipID: clipID,
                                    key: spec.key,
                                    value: newValue,
                                    commitUndo: false
                                )
                            }
                        ),
                        in: spec.minValue...max(spec.minValue + 0.01, spec.maxValue),
                        onEditingChanged: { editing in
                            if !editing {
                                workspace.updateTransitionParameter(
                                    forClipID: clipID,
                                    key: spec.key,
                                    value: clampedVal,
                                    commitUndo: true
                                )
                            }
                        }
                    )
                    .controlSize(.small)
                }
            }
        }
    }
}
