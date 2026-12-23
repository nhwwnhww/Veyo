import DevelopPanels
import EditEngine
import SwiftUI

enum AssetHubTab: String, CaseIterable, Identifiable {
    case music = "音乐库"
    case effects = "特效与 LUTs"
    case presets = "预设库"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .music: "music.note.list"
        case .effects: "icloud.and.arrow.down"
        case .presets: "swatchpalette"
        }
    }
}

/// Unified desktop Asset Hub (parity with Veyo Mobile's AssetHubView) consolidating
/// Music Library, Cloud Effects & LUTs Vault, and Photo/Video Presets in a single modal.
struct AssetHubSheetView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: AssetHubTab
    @State private var presetSearchText: String = ""
    @State private var presetFilter: PresetFilter = .all
    @State private var userPhotoPresets: [Preset] = []
    @State private var presetToast: String?
    @State private var deletingVideoPreset: VideoLookPreset?

    private enum PresetFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case photo = "照片预设"
        case video = "视频胶片"
        var id: String { rawValue }
    }

    init(appState: AppState, initialTab: AssetHubTab = .music) {
        self.appState = appState
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            hubHeaderBar
            Divider().background(DevelopTheme.divider)

            Group {
                switch selectedTab {
                case .music:
                    MusicLibrarySheetView(
                        appState: appState,
                        musicLibrary: appState.musicLibrary,
                        embeddedInHub: true
                    )
                case .effects:
                    CloudEffectsVaultSheet(
                        manager: appState.cloudEffects,
                        embeddedInHub: true
                    )
                case .presets:
                    presetsHubContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 960, idealWidth: 1020, minHeight: 660, idealHeight: 720)
        .background(DevelopTheme.canvasBackground)
        .onAppear {
            userPhotoPresets = UserPhotoPresetStore.loadActivePresets()
        }
        .onDisappear {
            appState.musicLibrary.stopPreview()
        }
        .alert("删除自定义视频预设", isPresented: Binding(
            get: { deletingVideoPreset != nil },
            set: { if !$0 { deletingVideoPreset = nil } }
        )) {
            Button("取消", role: .cancel) { deletingVideoPreset = nil }
            Button("删除", role: .destructive) {
                if let preset = deletingVideoPreset {
                    appState.videoWorkspace.deleteLookPreset(id: preset.id)
                    showPresetToast("已删除视频预设「\(preset.name)」")
                }
                deletingVideoPreset = nil
            }
        } message: {
            if let preset = deletingVideoPreset {
                Text("确定要删除自定义视频预设「\(preset.name)」吗？此操作无法撤销。")
            }
        }
    }

    // MARK: - Top Unified Hub Header

    private var hubHeaderBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text("资源中心")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Text("Asset Hub")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            Spacer()

            HStack(spacing: 4) {
                ForEach(AssetHubTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        if selectedTab == .music && tab != .music {
                            appState.musicLibrary.stopPreview()
                        }
                        selectedTab = tab
                        if tab == .presets {
                            userPhotoPresets = UserPhotoPresetStore.loadActivePresets()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isSelected ? DevelopTheme.accent : Color.white.opacity(0.06))
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.black.opacity(0.25))
            .cornerRadius(8)

            Spacer()

            Button("完成") {
                appState.musicLibrary.stopPreview()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Presets Hub Tab

    private var filteredPhotoBuiltIn: [Preset] {
        guard presetFilter == .all || presetFilter == .photo else { return [] }
        return filterPhotoPresets(PresetLibrary.builtIn)
    }

    private var filteredPhotoCustom: [Preset] {
        guard presetFilter == .all || presetFilter == .photo else { return [] }
        return filterPhotoPresets(userPhotoPresets)
    }

    private var filteredVideoPresets: [VideoLookPreset] {
        guard presetFilter == .all || presetFilter == .video else { return [] }
        let q = presetSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.videoWorkspace.lookPresets.filter { preset in
            if q.isEmpty { return true }
            return preset.name.lowercased().contains(q)
                || (preset.category?.lowercased().contains(q) ?? false)
                || (preset.summary?.lowercased().contains(q) ?? false)
        }
    }

    private func filterPhotoPresets(_ list: [Preset]) -> [Preset] {
        let q = presetSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q)
        }
    }

    private var presetsHubContent: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack(spacing: 12) {
                Picker("", selection: $presetFilter) {
                    ForEach(PresetFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Spacer()

                if let toast = presetToast {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(toast)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.20))
                    .cornerRadius(5)
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    TextField("搜索照片 / 视频预设…", text: $presetSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    if !presetSearchText.isEmpty {
                        Button {
                            presetSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(width: 220)
                .background(Color(white: 0.16))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(DevelopTheme.border, lineWidth: 1))
                .cornerRadius(6)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(white: 0.115))

            Divider().background(DevelopTheme.divider)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !filteredPhotoBuiltIn.isEmpty {
                        presetSectionHeader(title: "照片现代胶片预设", count: filteredPhotoBuiltIn.count, icon: "camera.filters")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 12)], spacing: 12) {
                            ForEach(filteredPhotoBuiltIn) { preset in
                                photoPresetCard(preset, isCustom: false)
                            }
                        }
                    }

                    if !filteredPhotoCustom.isEmpty {
                        presetSectionHeader(title: "我的自定义照片预设（支持局域网同步）", count: filteredPhotoCustom.count, icon: "person.crop.circle.badge.checkmark")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 12)], spacing: 12) {
                            ForEach(filteredPhotoCustom) { preset in
                                photoPresetCard(preset, isCustom: true)
                            }
                        }
                    }

                    if !filteredVideoPresets.isEmpty {
                        presetSectionHeader(title: "视频现代胶片 Look Presets", count: filteredVideoPresets.count, icon: "film.stack")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 12)], spacing: 12) {
                            ForEach(filteredVideoPresets) { preset in
                                videoPresetCard(preset)
                            }
                        }
                    }

                    if filteredPhotoBuiltIn.isEmpty && filteredPhotoCustom.isEmpty && filteredVideoPresets.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "swatchpalette")
                                .font(.system(size: 30))
                                .foregroundStyle(DevelopTheme.labelMuted)
                            Text("没有匹配的预设")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    }
                }
                .padding(18)
            }

            Divider().background(DevelopTheme.divider)

            HStack {
                Text("共 \(PresetLibrary.builtIn.count + userPhotoPresets.count) 套照片预设 · \(appState.videoWorkspace.lookPresets.count) 套视频胶片预设")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Text("自定义照片预设支持通过局域网同步自动共享至 iOS 移动端")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(DevelopTheme.panelBackground)
        }
    }

    private func presetSectionHeader(title: String, count: Int, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DevelopTheme.accent)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text("\(count)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
        }
    }

    private func photoPresetCard(_ preset: Preset, isCustom: Bool) -> some View {
        let canApply = appState.activePhoto != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(preset.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)
                Spacer()
                Text(isCustom ? "自定义" : "照片胶片")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isCustom ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isCustom ? DevelopTheme.accent.opacity(0.16) : Color.white.opacity(0.08))
                    .clipShape(Capsule())
            }

            HStack(spacing: 6) {
                if preset.settings.bloomAmount > 0 {
                    presetTag("柔光 \(Int(preset.settings.bloomAmount))")
                }
                if preset.settings.grainAmount > 0 {
                    presetTag("颗粒 \(Int(preset.settings.grainAmount))")
                }
                if preset.settings.saturation <= -99 {
                    presetTag("黑白")
                }
                if preset.settings.bloomAmount == 0 && preset.settings.grainAmount == 0 && preset.settings.saturation > -99 {
                    presetTag("非破坏性参数")
                }
                Spacer()
            }

            HStack {
                Spacer()
                Button {
                    appState.applyPreset(preset)
                    showPresetToast("已应用照片预设「\(preset.name)」")
                } label: {
                    Text(canApply ? "套用到当前照片" : "请先打开照片")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(canApply ? .white : DevelopTheme.labelMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(canApply ? DevelopTheme.accent : Color.white.opacity(0.08))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
            }
        }
        .padding(12)
        .background(DevelopTheme.panelBackground)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(DevelopTheme.surfaceSlate, lineWidth: 1))
        .cornerRadius(9)
    }

    private func videoPresetCard(_ preset: VideoLookPreset) -> some View {
        let canApply = appState.videoWorkspace.activeTimelineClip != nil || appState.videoWorkspace.activeVideo != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(preset.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)
                Spacer()
                Text(preset.isBuiltIn ? (preset.category ?? "Film") : "自定义")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(preset.isBuiltIn ? DevelopTheme.labelSecondary : DevelopTheme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(preset.isBuiltIn ? Color.white.opacity(0.08) : DevelopTheme.accent.opacity(0.16))
                    .clipShape(Capsule())
            }

            Text((preset.summary?.isEmpty == false ? preset.summary! : "视频 10-bit 参数化现代胶片风格"))
                .font(.system(size: 11))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .lineLimit(2)
                .frame(minHeight: 28, alignment: .topLeading)

            if !preset.effects.isDefault {
                HStack(spacing: 5) {
                    if preset.effects.bloom > 0.5 {
                        presetTag("黑柔 \(Int(preset.effects.bloom.rounded()))")
                    }
                    if preset.effects.grain > 0.5 {
                        presetTag("颗粒 \(Int(preset.effects.grain.rounded()))")
                    }
                    if abs(preset.effects.vignette) > 0.5 {
                        presetTag("暗角 \(Int(preset.effects.vignette.rounded()))")
                    }
                    Spacer()
                }
            }

            HStack(spacing: 6) {
                if !preset.isBuiltIn {
                    Button {
                        deletingVideoPreset = preset
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.red.opacity(0.85))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background(Color.red.opacity(0.12))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help("删除自定义视频预设")
                }
                Spacer()
                Button {
                    appState.videoWorkspace.applyLookPreset(preset)
                    showPresetToast("已应用视频预设「\(preset.name)」")
                } label: {
                    Text(canApply ? "套用到当前片段" : "请先选择视频")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(canApply ? .white : DevelopTheme.labelMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(canApply ? DevelopTheme.accent : Color.white.opacity(0.08))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
            }
        }
        .padding(12)
        .background(DevelopTheme.panelBackground)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(DevelopTheme.surfaceSlate, lineWidth: 1))
        .cornerRadius(9)
    }

    private func presetTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(DevelopTheme.labelSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.06))
            .cornerRadius(4)
    }

    private func showPresetToast(_ message: String) {
        presetToast = message
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if presetToast == message {
                presetToast = nil
            }
        }
    }
}
