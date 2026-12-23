import AppKit
import AVFoundation
import EditEngine
import Foundation
import UniformTypeIdentifiers

/// Manages Veyo Desktop's local music library (`Application Support/Veyo/Music/`),
/// Google Drive public `catalog.json` cloud library (`Caches/VeyoMusic/`),
/// direct URL / Drive link import, video audio extraction, and live audition playback.
@MainActor
final class MusicLibraryManager: ObservableObject {
    private static let catalogURLDefaultsKey = "Veyo.MusicLibrary.catalogURLString"
    private static let supportedAudioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "aiff", "aif", "caf"]

    @Published var items: [LocalMusicLibraryItem] = []
    @Published var customCategories: [String] = []

    @Published var catalogURLString: String {
        didSet {
            UserDefaults.standard.set(catalogURLString, forKey: Self.catalogURLDefaultsKey)
        }
    }
    @Published var catalogDocument: WorkspaceMusicCatalogDocument?
    @Published var isLoadingCatalog: Bool = false
    @Published var downloadingTrackIDs: Set<String> = []
    @Published var isImporting: Bool = false

    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var localLibraryBytes: Int64 = 0
    @Published var cloudCacheBytes: Int64 = 0

    // Live audition state
    @Published var playingPreviewID: String?
    @Published var isPreviewPlaying: Bool = false
    @Published var previewCurrentTime: Double = 0
    @Published var previewDuration: Double = 0

    private var audioPlayer: AVAudioPlayer?
    private var previewDelegate: AudioPreviewDelegateBridge?
    private var previewTimer: Timer?

    private let libraryRootURL: URL
    private let tracksDirectoryURL: URL
    private let indexFileURL: URL
    private let cloudCacheDirectoryURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        self.libraryRootURL = appSupport.appendingPathComponent("Veyo/Music", isDirectory: true)
        self.tracksDirectoryURL = libraryRootURL.appendingPathComponent("Tracks", isDirectory: true)
        self.indexFileURL = libraryRootURL.appendingPathComponent("library.json", isDirectory: false)

        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        self.cloudCacheDirectoryURL = caches.appendingPathComponent("VeyoMusic", isDirectory: true)

        self.catalogURLString = UserDefaults.standard.string(forKey: Self.catalogURLDefaultsKey) ?? ""

        try? fm.createDirectory(at: tracksDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: cloudCacheDirectoryURL, withIntermediateDirectories: true)

        loadIndex()
        recalculateCacheSize()
    }

    var allCategories: [String] {
        var result = LocalMusicLibraryItem.defaultCategories
        for cat in customCategories where !result.contains(cat) {
            result.append(cat)
        }
        return result
    }

    func localFileURL(for item: LocalMusicLibraryItem) -> URL {
        libraryRootURL.appendingPathComponent(item.localRelativePath)
    }

    func cachedFileURL(for entry: WorkspaceMusicCatalogEntry) -> URL {
        let safeID = entry.id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let ext = entry.fileExtension.isEmpty ? "mp3" : entry.fileExtension
        return cloudCacheDirectoryURL.appendingPathComponent("\(safeID).\(ext)")
    }

    func isCatalogTrackCached(_ entry: WorkspaceMusicCatalogEntry) -> Bool {
        FileManager.default.fileExists(atPath: cachedFileURL(for: entry).path)
    }

    func isCatalogTrackInLocalLibrary(_ entry: WorkspaceMusicCatalogEntry) -> Bool {
        items.contains(where: { $0.remoteCatalogID == entry.id })
    }

    // MARK: - Persistence

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(LocalMusicLibraryIndex.self, from: data) {
            self.items = decoded.items
            self.customCategories = decoded.customCategories
        }
    }

    private func saveIndex() {
        let index = LocalMusicLibraryIndex(version: 1, items: items, customCategories: customCategories)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(index) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
        recalculateCacheSize()
    }

    // MARK: - Local File Import & Video Audio Extraction

    func importLocalAudioViaPanel(defaultCategory: String = "未分类") {
        let panel = NSOpenPanel()
        panel.title = "导入本地音乐到 Veyo 音乐库"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            .mp3,
            .mpeg4Audio,
            .wav,
            .aiff,
            .audio,
        ]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task {
            await importLocalAudioFiles(urls, category: defaultCategory)
        }
    }

    func importLocalAudioFiles(_ urls: [URL], category: String = "未分类") async {
        guard !urls.isEmpty else { return }
        isImporting = true
        errorMessage = nil
        statusMessage = nil
        defer { isImporting = false }

        var importedCount = 0
        for sourceURL in urls {
            do {
                let item = try await copyAudioFileIntoLibrary(
                    sourceURL: sourceURL,
                    title: sourceURL.deletingPathExtension().lastPathComponent,
                    artist: "本地导入",
                    category: category,
                    sourceKind: .localFile,
                    remoteCatalogID: nil,
                    sourceURLString: nil
                )
                items.insert(item, at: 0)
                importedCount += 1
            } catch {
                errorMessage = "导入 \(sourceURL.lastPathComponent) 失败：\(error.localizedDescription)"
            }
        }
        if importedCount > 0 {
            saveIndex()
            statusMessage = "已导入 \(importedCount) 首音频到本地音乐库"
        }
    }

    func extractAudioFromVideoViaPanel(defaultCategory: String = "未分类") {
        let panel = NSOpenPanel()
        panel.title = "选择视频以提取音轨到音乐库"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .video]
        guard panel.runModal() == .OK, let videoURL = panel.url else { return }
        Task {
            await extractAudioFromVideo(url: videoURL, category: defaultCategory)
        }
    }

    func extractAudioFromVideo(url videoURL: URL, category: String = "未分类") async {
        isImporting = true
        errorMessage = nil
        statusMessage = "正在从视频提取音轨…"
        defer { isImporting = false }

        let asset = AVURLAsset(url: videoURL)
        do {
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                errorMessage = "该视频不包含音轨：\(videoURL.lastPathComponent)"
                statusMessage = nil
                return
            }

            let id = UUID()
            let relPath = "Tracks/\(id.uuidString).m4a"
            let destURL = libraryRootURL.appendingPathComponent(relPath)
            try? FileManager.default.trashItem(at: destURL, resultingItemURL: nil)

            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                errorMessage = "无法初始化音频提取会话"
                statusMessage = nil
                return
            }
            session.outputURL = destURL
            session.outputFileType = .m4a
            await session.export()

            guard session.status == .completed else {
                let reason = session.error?.localizedDescription ?? "导出未完成"
                errorMessage = "提取视频音轨失败：\(reason)"
                statusMessage = nil
                return
            }

            let duration = await probeAudioDuration(url: destURL)
            let size = fileSize(at: destURL)
            let item = LocalMusicLibraryItem(
                id: id,
                title: "\(videoURL.deletingPathExtension().lastPathComponent) (提取音频)",
                artist: "视频提取",
                category: category,
                isFavorite: false,
                sourceKind: .extractedFromVideo,
                localRelativePath: relPath,
                remoteCatalogID: nil,
                sourceURLString: nil,
                durationSeconds: duration,
                fileSizeBytes: size,
                addedAt: Date()
            )
            items.insert(item, at: 0)
            saveIndex()
            statusMessage = "已提取音轨：\(item.title)"
        } catch {
            errorMessage = "读取视频失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    // MARK: - Direct URL & Google Drive Link Import

    func importAudioFromLink(
        rawInput: String,
        customTitle: String? = nil,
        category: String = "未分类"
    ) async {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入 Google Drive 分享链接、文件 ID 或音频直链"
            return
        }
        guard let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: trimmed) else {
            errorMessage = "无法识别该链接或文件 ID"
            return
        }

        isImporting = true
        errorMessage = nil
        statusMessage = "正在下载音频…"
        defer { isImporting = false }

        do {
            let fallbackURL = GoogleDriveURLResolver.fallbackDirectDownloadURL(from: trimmed)
            let (data, suggestedFilename) = try await fetchDataWithFallback(primary: primaryURL, fallback: fallbackURL)

            if GoogleDriveURLResolver.looksLikeHTMLResponse(data) {
                errorMessage = "下载返回了网页而非音频。请确认 Google Drive 文件已设为「知道链接的任何人均可查看」。"
                statusMessage = nil
                return
            }

            let ext = inferAudioExtension(suggestedFilename: suggestedFilename, rawInput: trimmed, data: data)
            let id = UUID()
            let relPath = "Tracks/\(id.uuidString).\(ext)"
            let destURL = libraryRootURL.appendingPathComponent(relPath)
            try data.write(to: destURL, options: .atomic)

            let duration = await probeAudioDuration(url: destURL)
            guard duration > 0.05 else {
                try? FileManager.default.trashItem(at: destURL, resultingItemURL: nil)
                errorMessage = "下载的文件不是有效的音频格式，请检查链接是否直达音频文件。"
                statusMessage = nil
                return
            }

            let isDrive = GoogleDriveURLResolver.extractFileID(from: trimmed) != nil
            let cleanTitle: String = {
                if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                    return custom
                }
                if let suggested = suggestedFilename, !suggested.isEmpty {
                    return URL(fileURLWithPath: suggested).deletingPathExtension().lastPathComponent
                }
                return isDrive ? "Google Drive 音频" : primaryURL.deletingPathExtension().lastPathComponent
            }()

            let item = LocalMusicLibraryItem(
                id: id,
                title: cleanTitle,
                artist: isDrive ? "Google Drive" : (primaryURL.host ?? "网络导入"),
                category: category,
                isFavorite: false,
                sourceKind: isDrive ? .googleDrivePublic : .localFile,
                localRelativePath: relPath,
                remoteCatalogID: GoogleDriveURLResolver.extractFileID(from: trimmed),
                sourceURLString: trimmed,
                durationSeconds: duration,
                fileSizeBytes: Int64(data.count),
                addedAt: Date()
            )
            items.insert(item, at: 0)
            saveIndex()
            statusMessage = "已导入：\(item.title)"
        } catch {
            errorMessage = "下载失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    // MARK: - Google Drive Public Catalog (`catalog.json`)

    func refreshCloudCatalog() async {
        let trimmed = catalogURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请先填写 Google Drive 公共曲库 catalog.json 链接或文件 ID"
            return
        }
        guard let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: trimmed) else {
            errorMessage = "无效的 catalog.json 链接或 Drive 文件 ID"
            return
        }

        isLoadingCatalog = true
        errorMessage = nil
        statusMessage = "正在拉取云端曲库索引…"
        defer { isLoadingCatalog = false }

        do {
            let fallbackURL = GoogleDriveURLResolver.fallbackDirectDownloadURL(from: trimmed)
            let (data, _) = try await fetchDataWithFallback(primary: primaryURL, fallback: fallbackURL)
            if GoogleDriveURLResolver.looksLikeHTMLResponse(data) {
                errorMessage = "拉取 catalog.json 返回了网页。请确认该文件在 Google Drive 中已开启公开查看权限。"
                statusMessage = nil
                return
            }
            let doc = try JSONDecoder().decode(WorkspaceMusicCatalogDocument.self, from: data)
            catalogDocument = doc
            statusMessage = "已加载「\(doc.name)」，共 \(doc.tracks.count) 首曲目"
        } catch {
            errorMessage = "解析 catalog.json 失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    /// Ensures a catalog track is downloaded to the cloud cache and optionally copies it into the persistent local library.
    func downloadCatalogTrack(_ entry: WorkspaceMusicCatalogEntry, saveToLocalLibrary: Bool = false) async -> URL? {
        let cachedURL = cachedFileURL(for: entry)
        errorMessage = nil

        if !FileManager.default.fileExists(atPath: cachedURL.path) {
            guard let rawSource = entry.resolvedSourceInput,
                  let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: rawSource) else {
                errorMessage = "曲目「\(entry.title)」缺少下载地址或 Drive File ID"
                return nil
            }

            downloadingTrackIDs.insert(entry.id)
            defer { downloadingTrackIDs.remove(entry.id) }

            do {
                let fallbackURL = GoogleDriveURLResolver.fallbackDirectDownloadURL(from: rawSource)
                let (data, _) = try await fetchDataWithFallback(primary: primaryURL, fallback: fallbackURL)
                if GoogleDriveURLResolver.looksLikeHTMLResponse(data) {
                    errorMessage = "「\(entry.title)」下载返回了网页，请检查 Google Drive 公开权限。"
                    return nil
                }
                try data.write(to: cachedURL, options: .atomic)
                recalculateCacheSize()
            } catch {
                errorMessage = "下载「\(entry.title)」失败：\(error.localizedDescription)"
                return nil
            }
        }

        if saveToLocalLibrary && !isCatalogTrackInLocalLibrary(entry) {
            do {
                let item = try await copyAudioFileIntoLibrary(
                    sourceURL: cachedURL,
                    title: entry.title,
                    artist: entry.artist,
                    category: entry.category,
                    sourceKind: entry.inferredSourceKind,
                    remoteCatalogID: entry.id,
                    sourceURLString: entry.resolvedSourceInput
                )
                items.insert(item, at: 0)
                saveIndex()
                statusMessage = "已收藏「\(entry.title)」到本地音乐库"
            } catch {
                errorMessage = "保存到本地音乐库失败：\(error.localizedDescription)"
            }
        }

        return cachedURL
    }

    // MARK: - Library Management & Cache Cleanup

    func toggleFavorite(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite.toggle()
        saveIndex()
    }

    func updateCategory(id: UUID, category: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].category = category
        saveIndex()
    }

    func addCustomCategory(_ rawName: String) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !allCategories.contains(trimmed) else { return }
        customCategories.append(trimmed)
        saveIndex()
    }

    func deleteItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        if playingPreviewID == removed.id.uuidString {
            stopPreview()
        }
        try? FileManager.default.trashItem(at: localFileURL(for: removed), resultingItemURL: nil)
        saveIndex()
        statusMessage = "已移除「\(removed.title)」"
    }

    func recalculateCacheSize() {
        localLibraryBytes = directorySizeBytes(at: tracksDirectoryURL)
        cloudCacheBytes = directorySizeBytes(at: cloudCacheDirectoryURL)
    }

    private func directorySizeBytes(at directoryURL: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: directoryURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearCloudCache() {
        stopPreview()
        let fm = FileManager.default
        if let children = try? fm.contentsOfDirectory(at: cloudCacheDirectoryURL, includingPropertiesForKeys: nil) {
            for child in children {
                try? fm.trashItem(at: child, resultingItemURL: nil)
            }
        }
        recalculateCacheSize()
        statusMessage = "已清理云端音频缓存"
    }

    /// Safely deletes local library items (and orphaned audio files in `Tracks/`) that are NOT referenced
    /// by the current video timeline's extra audio tracks (`A2+`).
    @discardableResult
    func cleanupUnusedItems(inUseFileURLs: Set<URL>) -> (removedCount: Int, freedBytes: Int64) {
        stopPreview()
        let standardizedInUse = Set(inUseFileURLs.map { $0.standardizedFileURL.path })
        let beforeBytes = directorySizeBytes(at: tracksDirectoryURL)
        let fm = FileManager.default
        var removedCount = 0

        let unused = items.filter { !standardizedInUse.contains(localFileURL(for: $0).standardizedFileURL.path) }
        for item in unused {
            try? fm.trashItem(at: localFileURL(for: item), resultingItemURL: nil)
            removedCount += 1
        }
        items.removeAll { !standardizedInUse.contains(localFileURL(for: $0).standardizedFileURL.path) }

        // Sweep any orphaned audio files in Tracks/ not in library index or active timeline
        let indexedPaths = Set(items.map { localFileURL(for: $0).standardizedFileURL.path })
        if let files = try? fm.contentsOfDirectory(at: tracksDirectoryURL, includingPropertiesForKeys: nil) {
            for file in files {
                let path = file.standardizedFileURL.path
                if !indexedPaths.contains(path) && !standardizedInUse.contains(path) {
                    try? fm.trashItem(at: file, resultingItemURL: nil)
                    removedCount += 1
                }
            }
        }

        saveIndex()
        let afterBytes = directorySizeBytes(at: tracksDirectoryURL)
        let freed = max(0, beforeBytes - afterBytes)
        if removedCount > 0 {
            statusMessage = "已清理 \(removedCount) 个未引用曲目，释放 \(WorkspaceMusicFormatters.fileSizeText(freed))"
        } else {
            statusMessage = "没有可清理的未引用曲目"
        }
        return (removedCount, freed)
    }

    // MARK: - Live Audition Player

    func togglePreview(id: String, url: URL) {
        if playingPreviewID == id, let player = audioPlayer {
            if player.isPlaying {
                player.pause()
                isPreviewPlaying = false
                previewTimer?.invalidate()
                previewTimer = nil
            } else {
                player.play()
                isPreviewPlaying = true
                startPreviewTimer()
            }
            return
        }

        stopPreview()

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            let bridge = AudioPreviewDelegateBridge { [weak self] in
                Task { @MainActor [weak self] in
                    self?.stopPreview()
                }
            }
            player.delegate = bridge
            player.prepareToPlay()
            player.play()

            self.audioPlayer = player
            self.previewDelegate = bridge
            self.playingPreviewID = id
            self.isPreviewPlaying = true
            self.previewDuration = player.duration
            self.previewCurrentTime = 0
            startPreviewTimer()
        } catch {
            errorMessage = "无法试听该音频：\(error.localizedDescription)"
        }
    }

    func stopPreview() {
        previewTimer?.invalidate()
        previewTimer = nil
        audioPlayer?.stop()
        audioPlayer = nil
        previewDelegate = nil
        playingPreviewID = nil
        isPreviewPlaying = false
        previewCurrentTime = 0
        previewDuration = 0
    }

    private func startPreviewTimer() {
        previewTimer?.invalidate()
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.audioPlayer else { return }
                self.previewCurrentTime = player.currentTime
                self.previewDuration = player.duration
                if !player.isPlaying && self.isPreviewPlaying {
                    self.isPreviewPlaying = false
                }
            }
        }
    }

    // MARK: - Internal Helpers

    private func copyAudioFileIntoLibrary(
        sourceURL: URL,
        title: String,
        artist: String,
        category: String,
        sourceKind: WorkspaceAudioSourceKind,
        remoteCatalogID: String?,
        sourceURLString: String?
    ) async throws -> LocalMusicLibraryItem {
        let id = UUID()
        let rawExt = sourceURL.pathExtension.lowercased()
        let ext = Self.supportedAudioExtensions.contains(rawExt) ? rawExt : "m4a"
        let relPath = "Tracks/\(id.uuidString).\(ext)"
        let destURL = libraryRootURL.appendingPathComponent(relPath)

        try? FileManager.default.trashItem(at: destURL, resultingItemURL: nil)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let duration = await probeAudioDuration(url: destURL)
        let size = fileSize(at: destURL)

        return LocalMusicLibraryItem(
            id: id,
            title: title,
            artist: artist,
            category: category,
            isFavorite: false,
            sourceKind: sourceKind,
            localRelativePath: relPath,
            remoteCatalogID: remoteCatalogID,
            sourceURLString: sourceURLString,
            durationSeconds: duration,
            fileSizeBytes: size,
            addedAt: Date()
        )
    }

    private func probeAudioDuration(url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds > 0 {
                return seconds
            }
        }
        return 0
    }

    private func fileSize(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else {
            return 0
        }
        return Int64(size)
    }

    private func fetchDataWithFallback(primary: URL, fallback: URL?) async throws -> (Data, String?) {
        do {
            let (data, response) = try await URLSession.shared.data(from: primary)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            if GoogleDriveURLResolver.looksLikeHTMLResponse(data), let fallback {
                let (fbData, fbResponse) = try await URLSession.shared.data(from: fallback)
                return (fbData, fbResponse.suggestedFilename)
            }
            return (data, response.suggestedFilename)
        } catch {
            if let fallback {
                let (fbData, fbResponse) = try await URLSession.shared.data(from: fallback)
                return (fbData, fbResponse.suggestedFilename)
            }
            throw error
        }
    }

    private func inferAudioExtension(suggestedFilename: String?, rawInput: String, data: Data) -> String {
        if let suggested = suggestedFilename {
            let ext = URL(fileURLWithPath: suggested).pathExtension.lowercased()
            if Self.supportedAudioExtensions.contains(ext) { return ext }
        }
        if let url = URL(string: rawInput) {
            let ext = url.pathExtension.lowercased()
            if Self.supportedAudioExtensions.contains(ext) { return ext }
        }
        // Magic bytes check for RIFF/WAV, fLaC, M4A/MP4 (`ftyp`), ID3/MP3
        if data.count >= 12 {
            let header = Array(data.prefix(12))
            if header[0] == 0x52, header[1] == 0x49, header[2] == 0x46, header[3] == 0x46 { return "wav" }
            if header[0] == 0x66, header[1] == 0x4C, header[2] == 0x61, header[3] == 0x43 { return "flac" }
            if header[4] == 0x66, header[5] == 0x74, header[6] == 0x79, header[7] == 0x70 { return "m4a" }
        }
        return "mp3"
    }
}

private final class AudioPreviewDelegateBridge: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let onFinish: @Sendable () -> Void

    init(onFinish: @escaping @Sendable () -> Void) {
        self.onFinish = onFinish
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish()
    }
}
