import DevelopPanels
import EditEngine
import SwiftUI

/// Left-bin Smart Templates gallery in Video Develop `Edit` mode.
/// Mirrors Veyo Mobile's 6 curated storyboard templates and assembles V1 clips + transitions in one click.
struct VideoSmartTemplatesBinView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    @State private var selectedCategory: String = "全部"
    @State private var replaceExistingTimeline: Bool = true
    @State private var expandedTemplateID: String? = nil

    private var filteredTemplates: [VeyoSmartTemplate] {
        if selectedCategory == "全部" {
            return VeyoSmartTemplate.builtInTemplates
        }
        return VeyoSmartTemplate.builtInTemplates.filter { $0.category == selectedCategory }
    }

    /// Candidate videos used when applying a template:
    /// prefers user's multi-selected Media Bin order (>= 2 items), otherwise falls back to displayed online clips.
    private var candidateVideos: [VideoItem] {
        let onlineByID = Dictionary(
            uniqueKeysWithValues: workspace.videos.filter { !$0.isMissing }.map { ($0.id, $0) }
        )
        if workspace.mediaBinSelectedVideoIDs.count >= 2 {
            let ordered = workspace.mediaBinSelectedVideoIDs.compactMap { onlineByID[$0] }
            if !ordered.isEmpty { return ordered }
        }
        let displayed = workspace.displayedVideos.filter { !$0.isMissing }
        if !displayed.isEmpty { return displayed }
        return workspace.videos.filter { !$0.isMissing }
    }

    private var usingMultiSelection: Bool {
        workspace.mediaBinSelectedVideoIDs.count >= 2
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)
            categoryFilterBar
            Divider().background(DevelopTheme.divider)
            assemblyOptionsBar
            Divider().background(DevelopTheme.divider)

            if candidateVideos.isEmpty {
                emptyMediaBanner
                Divider().background(DevelopTheme.divider)
            }

            ScrollView(.vertical) {
                LazyVStack(spacing: 10) {
                    ForEach(filteredTemplates) { template in
                        templateCard(template)
                    }
                }
                .padding(10)
            }
        }
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Header & Filters

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("智能模板")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            Text("\(filteredTemplates.count)")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)

            Spacer(minLength: 4)

            Text(usingMultiSelection ? "已选 \(candidateVideos.count) 段素材" : "可用 \(candidateVideos.count) 段")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(usingMultiSelection ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(VeyoSmartTemplate.filterCategories, id: \.self) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        selectedCategory = category
                    } label: {
                        Text(category)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(isSelected ? DevelopTheme.accent : Color(white: 0.17))
                            .cornerRadius(11)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(Color(white: 0.12))
    }

    private var assemblyOptionsBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $replaceExistingTimeline) {
                Text("替换当前时间轴")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Spacer()

            Text("支持 ⌘Z 撤销")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(white: 0.11))
    }

    private var emptyMediaBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "film.stack")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text("请先导入视频素材，再套用模板一键组装时间轴")
                .font(.system(size: 10.5))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("导入") {
                workspace.requestImport()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    // MARK: - Template Card

    private func templateCard(_ template: VeyoSmartTemplate) -> some View {
        let accent = color(fromHex: template.accentHex)
        let secondary = color(fromHex: template.secondaryHex)
        let isExpanded = expandedTemplateID == template.id

        return VStack(alignment: .leading, spacing: 8) {
            // Top gradient header banner
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.90), secondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: template.symbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(template.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(String(format: "%.1fs", template.totalDurationSeconds))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(accent.opacity(0.16))
                            .cornerRadius(4)
                    }

                    Text(template.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .lineLimit(2)
                }
            }

            // Tags & audio hint
            HStack(spacing: 5) {
                ForEach(template.tags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.07))
                        .cornerRadius(4)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Image(systemName: template.muteOriginalAudio ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 8.5))
                    Text(template.muteOriginalAudio ? "静音原声" : "保留原声")
                        .font(.system(size: 9.5))
                }
                .foregroundStyle(DevelopTheme.labelMuted)
            }

            // Expandable storyboard slots preview
            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(template.slots.enumerated()), id: \.element.id) { idx, slot in
                        HStack(spacing: 6) {
                            Text("\(idx + 1)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .frame(width: 15, height: 15)
                                .background(accent.opacity(0.75))
                                .clipShape(Circle())

                            Text(slot.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(DevelopTheme.labelPrimary)

                            Spacer()

                            Text(String(format: "%.1fs", slot.durationSeconds))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelSecondary)

                            if slot.transitionToNext != .none {
                                Text("→ \(slot.transitionToNext.displayName)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    if let recMusic = template.recommendedMusicCategory {
                        HStack(spacing: 4) {
                            Image(systemName: "music.note")
                                .font(.system(size: 9))
                            Text("推荐配乐分类：\(recMusic)")
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .padding(.top, 2)
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.24))
                .cornerRadius(6)
            }

            // Action row
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        expandedTemplateID = isExpanded ? nil : template.id
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isExpanded ? "chevron.up" : "list.number")
                            .font(.system(size: 9.5))
                        Text(isExpanded ? "收起分镜" : "\(template.slotCount) 镜详情")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    workspace.applySmartTemplate(
                        template,
                        videos: candidateVideos,
                        replaceExistingTimeline: replaceExistingTimeline
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(replaceExistingTimeline ? "一键套用模板" : "追加到时间轴")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(candidateVideos.isEmpty ? Color(white: 0.25) : DevelopTheme.accent)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(candidateVideos.isEmpty)
            }
        }
        .padding(10)
        .background(Color(white: 0.145))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isExpanded ? accent.opacity(0.55) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(8)
    }

    private func color(fromHex hex: UInt32) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
