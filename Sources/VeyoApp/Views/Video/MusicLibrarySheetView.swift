import DevelopPanels
import EditEngine
import SwiftUI

/// Desktop macOS Music Library modal supporting:
/// - Persistent local music library (local files, video audio extraction, direct URL/Google Drive import)
/// - Google Drive public `catalog.json` cloud catalog with per-track download & cache management
/// - Live audition playback, favorites, categories, one-click "Add to Timeline", and one-click Original Audio mute.
struct MusicLibrarySheetView: View {
    private enum LibraryTab: String, CaseIterable, Identifiable {
        case local = "本地曲库"
        case cloud = "Google Drive 公共曲库"
        var id: String { rawValue }
    }

    @ObservedObject var appState: AppState
    @ObservedObject var musicLibrary: MusicLibraryManager
    @ObservedObject var workspace: VideoWorkspaceState
    let embeddedInHub: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: LibraryTab = .local
    @State private var searchText: String = ""
    @State private var selectedCategory: String = "全部"
    @State private var showFavoritesOnly: Bool = false

    @State private var isLinkImportExpanded: Bool = false
    @State private var linkInputText: String = ""
    @State private var linkTitleText: String = ""
    @State private var linkCategory: String = "未分类"

    @State private var selectedCloudCategory: String = "全部"
    @State private var timelineToast: String?
    @State private var isCleanupUnusedConfirmPresented: Bool = false

    init(appState: AppState, musicLibrary: MusicLibraryManager, embeddedInHub: Bool = false) {
        self.appState = appState
        self.musicLibrary = musicLibrary
        self.workspace = appState.videoWorkspace
        self.embeddedInHub = embeddedInHub
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)
            originalAudioQuickBar
            Divider().background(DevelopTheme.divider)

            if selectedTab == .local {
                localLibraryContent
            } else {
                cloudCatalogContent
            }

            Divider().background(DevelopTheme.divider)
            footerBar
        }
        .frame(
            minWidth: embeddedInHub ? nil : 900,
            idealWidth: embeddedInHub ? nil : 960,
            maxWidth: .infinity,
            minHeight: embeddedInHub ? nil : 620,
            idealHeight: embeddedInHub ? nil : 680,
            maxHeight: .infinity
        )
        .background(DevelopTheme.panelBackground)
        .onDisappear {
            musicLibrary.stopPreview()
        }
        .alert("清理未引用曲目？", isPresented: $isCleanupUnusedConfirmPresented) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                let inUse = Set(workspace.timeline.allExtraAudioClips.map { $0.sourceURL.standardizedFileURL })
                musicLibrary.cleanupUnusedItems(inUseFileURLs: inUse)
            }
        } message: {
            Text("将移除本地音乐库中未被当前时间轴（A2+）引用的曲目及孤立音频文件，已加入当前时间轴的音轨会保留。")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            if !embeddedInHub {
                HStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DevelopTheme.accent)
                    Text("音乐库")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                }
            }

            Picker("", selection: $selectedTab) {
                ForEach(LibraryTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 280)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
                TextField("搜索曲名、艺术家、分类…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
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

            if !embeddedInHub {
                Button("完成") {
                    musicLibrary.stopPreview()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, embeddedInHub ? 9 : 12)
        .background(Color(white: 0.12))
    }

    // MARK: - Original Audio Quick Bar

    private var originalAudioQuickBar: some View {
        let isA1Muted = workspace.timeline.isAudioTrackMuted
        let extraClipCount = workspace.timeline.allExtraAudioClips.count

        return HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: isA1Muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isA1Muted ? .orange : Color(red: 0.35, green: 0.88, blue: 0.80))
                Text(isA1Muted ? "视频原声 (A1) 已关闭" : "视频原声 (A1) 已开启")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }

            Button {
                workspace.toggleTimelineAudioMute()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isA1Muted ? "speaker.wave.2" : "speaker.slash")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(isA1Muted ? "恢复原声" : "一键关闭原声")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(isA1Muted ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isA1Muted ? Color.orange : Color(white: 0.24))
                .cornerRadius(5)
            }
            .buttonStyle(.plain)

            Divider().frame(height: 14).background(DevelopTheme.border)

            Text("当前音乐轨 (A2+)：\(extraClipCount) 段音频")
                .font(.system(size: 11.5))
                .foregroundStyle(DevelopTheme.labelSecondary)

            Spacer()

            if let toast = timelineToast {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.22))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.green.opacity(0.5), lineWidth: 1))
                .cornerRadius(5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(white: 0.105))
    }

    // MARK: - Local Library Tab

    private var filteredLocalItems: [LocalMusicLibraryItem] {
        musicLibrary.items.filter { item in
            if showFavoritesOnly && !item.isFavorite { return false }
            if selectedCategory != "全部" && item.category != selectedCategory { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return item.title.lowercased().contains(q)
                || item.artist.lowercased().contains(q)
                || item.category.lowercased().contains(q)
                || item.sourceKind.displayName.lowercased().contains(q)
        }
    }

    private var localLibraryContent: some View {
        VStack(spacing: 0) {
            // Action bar
            HStack(spacing: 8) {
                Button {
                    musicLibrary.importLocalAudioViaPanel(
                        defaultCategory: selectedCategory == "全部" ? "未分类" : selectedCategory
                    )
                } label: {
                    Label("导入本地音频", systemImage: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    musicLibrary.extractAudioFromVideoViaPanel(
                        defaultCategory: selectedCategory == "全部" ? "未分类" : selectedCategory
                    )
                } label: {
                    Label("从视频提取音频", systemImage: "film.stack")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isLinkImportExpanded.toggle()
                    }
                } label: {
                    Label("链接 / Google Drive 导入", systemImage: "link.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Toggle(isOn: $showFavoritesOnly) {
                    HStack(spacing: 4) {
                        Image(systemName: showFavoritesOnly ? "star.fill" : "star")
                            .foregroundStyle(showFavoritesOnly ? .yellow : DevelopTheme.labelSecondary)
                        Text("仅看收藏")
                            .font(.system(size: 11.5))
                    }
                }
                .toggleStyle(.button)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(white: 0.115))

            if isLinkImportExpanded {
                linkImportBar
                Divider().background(DevelopTheme.divider)
            }

            // Category chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    categoryChip(title: "全部", isSelected: selectedCategory == "全部") {
                        selectedCategory = "全部"
                    }
                    ForEach(musicLibrary.allCategories, id: \.self) { cat in
                        categoryChip(title: cat, isSelected: selectedCategory == cat) {
                            selectedCategory = cat
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(white: 0.10))

            Divider().background(DevelopTheme.divider)

            if filteredLocalItems.isEmpty {
                localEmptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredLocalItems) { item in
                            localTrackRow(item)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var linkImportBar: some View {
        HStack(spacing: 8) {
            TextField("粘贴 Google Drive 分享链接 / File ID / 音频直链…", text: $linkInputText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))

            TextField("自定义标题（可选）", text: $linkTitleText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .frame(width: 160)

            Picker("分类", selection: $linkCategory) {
                ForEach(musicLibrary.allCategories, id: \.self) { cat in
                    Text(cat).tag(cat)
                }
            }
            .labelsHidden()
            .frame(width: 100)

            Button {
                let raw = linkInputText
                let title = linkTitleText
                let cat = linkCategory
                Task {
                    await musicLibrary.importAudioFromLink(rawInput: raw, customTitle: title, category: cat)
                    if musicLibrary.errorMessage == nil {
                        linkInputText = ""
                        linkTitleText = ""
                    }
                }
            } label: {
                if musicLibrary.isImporting {
                    ProgressView().controlSize(.small)
                } else {
                    Text("下载并导入")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(musicLibrary.isImporting || linkInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(white: 0.13))
    }

    private func localTrackRow(_ item: LocalMusicLibraryItem) -> some View {
        let previewID = item.id.uuidString
        let isThisPlaying = musicLibrary.playingPreviewID == previewID && musicLibrary.isPreviewPlaying
        let isThisLoaded = musicLibrary.playingPreviewID == previewID
        let fileURL = musicLibrary.localFileURL(for: item)

        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    musicLibrary.togglePreview(id: previewID, url: fileURL)
                } label: {
                    Image(systemName: isThisPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(isThisPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                }
                .buttonStyle(.plain)
                .help(isThisPlaying ? "暂停试听" : "试听")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .lineLimit(1)

                        sourceBadge(item.sourceKind)
                    }

                    HStack(spacing: 8) {
                        Text(item.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Text("·")
                            .foregroundStyle(DevelopTheme.labelMuted)

                        Text(WorkspaceMusicFormatters.durationText(item.durationSeconds))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Text("·")
                            .foregroundStyle(DevelopTheme.labelMuted)

                        Text(WorkspaceMusicFormatters.fileSizeText(item.fileSizeBytes))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                }

                Spacer()

                Menu {
                    ForEach(musicLibrary.allCategories, id: \.self) { cat in
                        Button {
                            musicLibrary.updateCategory(id: item.id, category: cat)
                        } label: {
                            HStack {
                                Text(cat)
                                if item.category == cat {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(item.category)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(white: 0.20))
                        .cornerRadius(4)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    musicLibrary.toggleFavorite(id: item.id)
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundStyle(item.isFavorite ? .yellow : DevelopTheme.labelMuted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(item.isFavorite ? "取消收藏" : "收藏")

                Button {
                    addTrackToTimeline(url: fileURL, title: item.title)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 11))
                        Text("添加到时间轴")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.accent)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Button {
                    musicLibrary.deleteItem(id: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("从本地曲库移除")
            }

            if isThisLoaded && musicLibrary.previewDuration > 0 {
                ProgressView(value: min(musicLibrary.previewCurrentTime, musicLibrary.previewDuration), total: musicLibrary.previewDuration)
                    .tint(DevelopTheme.accent)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(white: 0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isThisLoaded ? DevelopTheme.accent.opacity(0.6) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(7)
    }

    private var localEmptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "music.note")
                .font(.system(size: 34))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text(musicLibrary.items.isEmpty ? "本地音乐库还没有音频" : "当前筛选条件下没有匹配曲目")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text("支持导入本地 MP3/WAV/M4A/FLAC、从视频提取音轨，或粘贴 Google Drive 分享链接直下。")
                .font(.system(size: 11.5))
                .foregroundStyle(DevelopTheme.labelSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Google Drive Public Catalog Tab

    private var cloudCategories: [String] {
        let raw = musicLibrary.catalogDocument?.tracks.map(\.category) ?? []
        var unique: [String] = []
        for c in raw where !unique.contains(c) {
            unique.append(c)
        }
        return unique
    }

    private var filteredCloudTracks: [WorkspaceMusicCatalogEntry] {
        let tracks = musicLibrary.catalogDocument?.tracks ?? []
        return tracks.filter { entry in
            if selectedCloudCategory != "全部" && entry.category != selectedCloudCategory { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return entry.title.lowercased().contains(q)
                || entry.artist.lowercased().contains(q)
                || entry.category.lowercased().contains(q)
                || (entry.mood?.lowercased().contains(q) ?? false)
        }
    }

    private var cloudCatalogContent: some View {
        VStack(spacing: 0) {
            // Catalog URL bar
            HStack(spacing: 8) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 13))
                    .foregroundStyle(DevelopTheme.accent)
                TextField("粘贴 Google Drive catalog.json 分享链接 / File ID / HTTPS URL…", text: $musicLibrary.catalogURLString)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))

                Button {
                    Task {
                        await musicLibrary.refreshCloudCatalog()
                    }
                } label: {
                    if musicLibrary.isLoadingCatalog {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("刷新曲库", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(musicLibrary.isLoadingCatalog || musicLibrary.catalogURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(white: 0.115))

            if !cloudCategories.isEmpty {
                Divider().background(DevelopTheme.divider)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(title: "全部", isSelected: selectedCloudCategory == "全部") {
                            selectedCloudCategory = "全部"
                        }
                        ForEach(cloudCategories, id: \.self) { cat in
                            categoryChip(title: cat, isSelected: selectedCloudCategory == cat) {
                                selectedCloudCategory = cat
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .background(Color(white: 0.10))
            }

            Divider().background(DevelopTheme.divider)

            if let doc = musicLibrary.catalogDocument, !filteredCloudTracks.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        HStack {
                            Text(doc.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                            if let updatedAt = doc.updatedAt, !updatedAt.isEmpty {
                                Text("· 更新于 \(updatedAt)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DevelopTheme.labelMuted)
                            }
                            Spacer()
                            Text("\(filteredCloudTracks.count) 首曲目")
                                .font(.system(size: 11))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }
                        .padding(.bottom, 2)

                        ForEach(filteredCloudTracks) { entry in
                            cloudTrackRow(entry)
                        }
                    }
                    .padding(14)
                }
            } else {
                cloudEmptyState
            }
        }
    }

    private func cloudTrackRow(_ entry: WorkspaceMusicCatalogEntry) -> some View {
        let previewID = "cloud-\(entry.id)"
        let isDownloading = musicLibrary.downloadingTrackIDs.contains(entry.id)
        let isCached = musicLibrary.isCatalogTrackCached(entry)
        let isInLocal = musicLibrary.isCatalogTrackInLocalLibrary(entry)
        let isThisPlaying = musicLibrary.playingPreviewID == previewID && musicLibrary.isPreviewPlaying
        let isThisLoaded = musicLibrary.playingPreviewID == previewID

        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    Task {
                        if let url = await musicLibrary.downloadCatalogTrack(entry, saveToLocalLibrary: false) {
                            musicLibrary.togglePreview(id: previewID, url: url)
                        }
                    }
                } label: {
                    if isDownloading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: isThisPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(isThisPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
                .help(isCached ? "试听" : "下载并试听")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .lineLimit(1)

                        sourceBadge(entry.inferredSourceKind)

                        if isCached {
                            Text("已缓存")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.16))
                                .cornerRadius(3)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(entry.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Text(entry.category)
                            .font(.system(size: 10.5))
                            .foregroundStyle(DevelopTheme.labelMuted)

                        if let mood = entry.mood, !mood.isEmpty {
                            Text("· \(mood)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }

                        if let bpm = entry.bpm {
                            Text("· \(bpm) BPM")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }

                        if let dur = entry.durationSeconds {
                            Text("· \(WorkspaceMusicFormatters.durationText(dur))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                        }
                    }
                }

                Spacer()

                Button {
                    Task {
                        _ = await musicLibrary.downloadCatalogTrack(entry, saveToLocalLibrary: true)
                    }
                } label: {
                    Label(isInLocal ? "已存本地" : "存到本地", systemImage: isInLocal ? "checkmark" : "arrow.down.to.line")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDownloading || isInLocal)

                Button {
                    Task {
                        if let url = await musicLibrary.downloadCatalogTrack(entry, saveToLocalLibrary: false) {
                            addTrackToTimeline(url: url, title: entry.title)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 11))
                        Text("添加到时间轴")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.accent)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
            }

            if isThisLoaded && musicLibrary.previewDuration > 0 {
                ProgressView(value: min(musicLibrary.previewCurrentTime, musicLibrary.previewDuration), total: musicLibrary.previewDuration)
                    .tint(DevelopTheme.accent)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(white: 0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isThisLoaded ? DevelopTheme.accent.opacity(0.6) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(7)
    }

    private var cloudEmptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 34))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("连接 Google Drive 公共音乐库")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text("在上方粘贴已设为公开只读的 catalog.json Google Drive 分享链接或 File ID，点击「刷新曲库」即可在线试听、缓存并一键加入时间轴。")
                .font(.system(size: 11.5))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let error = musicLibrary.errorMessage {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            } else if let status = musicLibrary.statusMessage {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(DevelopTheme.accent)
                    Text(status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .lineLimit(1)
                }
            } else {
                Text("本地曲库 \(musicLibrary.items.count) 首 · \(WorkspaceMusicFormatters.fileSizeText(musicLibrary.localLibraryBytes))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            Spacer()

            Button("清理未引用曲目") {
                isCleanupUnusedConfirmPresented = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(musicLibrary.items.isEmpty && musicLibrary.localLibraryBytes == 0)
            .help("清理未被当前时间轴引用的本地曲目与孤立音频文件")

            Text("云端缓存：\(WorkspaceMusicFormatters.fileSizeText(musicLibrary.cloudCacheBytes))")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelSecondary)

            Button("清理云端缓存") {
                musicLibrary.clearCloudCache()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(musicLibrary.cloudCacheBytes == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(white: 0.12))
    }

    // MARK: - Shared UI Helpers

    private func categoryChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? DevelopTheme.accent : Color(white: 0.17))
                .cornerRadius(12)
        }
        .buttonStyle(.plain)
    }

    private func sourceBadge(_ kind: WorkspaceAudioSourceKind) -> some View {
        HStack(spacing: 3) {
            Image(systemName: kind.iconName)
                .font(.system(size: 8.5, weight: .semibold))
            Text(kind.displayName)
                .font(.system(size: 9.5, weight: .medium))
        }
        .foregroundStyle(DevelopTheme.labelSecondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Color(white: 0.21))
        .cornerRadius(4)
    }

    private func addTrackToTimeline(url: URL, title: String) {
        workspace.importAudioFiles([url])
        timelineToast = "已将「\(title)」添加到音乐轨 (A2+)"
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if timelineToast == "已将「\(title)」添加到音乐轨 (A2+)" {
                timelineToast = nil
            }
        }
    }
}
