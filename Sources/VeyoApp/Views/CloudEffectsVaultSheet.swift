import DevelopPanels
import SwiftUI
import VideoEngine

struct CloudEffectsVaultSheet: View {
    @ObservedObject var manager: CloudEffectsCacheManager
    var embeddedInHub: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: String = "全部"
    @State private var searchText: String = ""

    private var categories: [String] {
        var seen = Set<String>()
        var result = ["全部"]
        for item in manager.catalog.items {
            if seen.insert(item.category).inserted {
                result.append(item.category)
            }
        }
        return result
    }

    private var filteredItems: [CloudEffectCatalogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return manager.catalog.items.filter { item in
            if selectedCategory != "全部" && item.category != selectedCategory {
                return false
            }
            if query.isEmpty { return true }
            return item.name.lowercased().contains(query)
                || item.category.lowercased().contains(query)
                || item.summary.lowercased().contains(query)
                || item.id.lowercased().contains(query)
        }
    }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14)
    ]

    var body: some View {
        VStack(spacing: 0) {
            if !embeddedInHub {
                headerBar
                Divider().background(DevelopTheme.surfaceSlate)
            }
            connectionBanner
            Divider().background(DevelopTheme.surfaceSlate)
            filterBar

            if filteredItems.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(filteredItems) { entry in
                            CloudEffectCardView(
                                entry: entry,
                                state: manager.installState(for: entry),
                                onDownloadOrUpdate: {
                                    Task { await manager.downloadOrUpdate(entry) }
                                },
                                onRemoveCache: {
                                    manager.removeCachedEffect(id: entry.id)
                                }
                            )
                        }
                    }
                    .padding(18)
                }
            }

            Divider().background(DevelopTheme.surfaceSlate)
            footerBar
        }
        .frame(
            minWidth: embeddedInHub ? nil : 820,
            idealWidth: embeddedInHub ? nil : 820,
            maxWidth: embeddedInHub ? .infinity : 820,
            minHeight: embeddedInHub ? nil : 600,
            idealHeight: embeddedInHub ? nil : 600,
            maxHeight: embeddedInHub ? .infinity : 600
        )
        .background(DevelopTheme.canvasBackground)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(DevelopTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("云端特效与转场库")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("按需从 Google Drive 拉取 .veyofx 预设包 · 自动 MD5 校验与本地 LRU 缓存")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }
            Spacer()
            Button("完成") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(DevelopTheme.panelBackground)
    }

    private var connectionBanner: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(manager.isAuthenticated ? Color.green : (manager.hasLocalSecretsConfigured ? Color.orange : Color.red))
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(manager.statusMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .lineLimit(2)
                if let synced = manager.lastSyncedAt {
                    Text("上次同步：\(synced.formatted(date: .abbreviated, time: .shortened)) · 引擎版本 v\(CloudEffectsCacheManager.currentEngineVersion)")
                        .font(.system(size: 10.5))
                        .foregroundColor(DevelopTheme.labelMuted)
                }
            }

            Spacer()

            if manager.isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            if manager.isAuthenticated {
                Button {
                    Task { await manager.refreshCatalog(force: false) }
                } label: {
                    Label("刷新目录", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(manager.isBusy)

                Button {
                    Task { await manager.seedStarterTransitionsToCloud() }
                } label: {
                    Label("初始化示例转场库", systemImage: "sparkles")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(manager.isBusy)
                .help("在 VeyoCloudVault 中一键生成 5 套基础转场 .veyofx 与 catalog.json")

                Button("断开") {
                    Task { await manager.signOut() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(DevelopTheme.labelSecondary)
                .disabled(manager.isBusy)
            } else {
                Button {
                    Task { await manager.signInAndRefresh() }
                } label: {
                    Label("连接 Google Drive 授权", systemImage: "person.badge.key")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(manager.isBusy)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(DevelopTheme.panelBackground.opacity(0.65))
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(category)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(isSelected ? DevelopTheme.accentSoft : DevelopTheme.panelBackground)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? DevelopTheme.accent.opacity(0.55) : DevelopTheme.surfaceSlate, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                TextField("搜索转场、LUT 或预设…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .frame(width: 190)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(DevelopTheme.labelMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(DevelopTheme.panelBackground)
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
            )
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: manager.isAuthenticated ? "wand.and.stars" : "icloud")
                .font(.system(size: 34, weight: .light))
                .foregroundColor(DevelopTheme.labelMuted)
            Text(manager.catalog.items.isEmpty ? "云端目录暂无特效包" : "没有匹配的特效")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(DevelopTheme.labelPrimary)
            Text(manager.isAuthenticated
                 ? "点击上方「初始化示例转场库」即可自动上传 5 套跨端转场包和 catalog.json 到你的 Google Drive。"
                 : "请先点击上方「连接 Google Drive 授权」，登录你的个人 Google 账号后即可拉取或初始化特效库。")
                .font(.system(size: 12))
                .foregroundColor(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            let usedText = ByteCountFormatter.string(fromByteCount: manager.totalCacheSizeBytes, countStyle: .file)
            let quotaText = ByteCountFormatter.string(fromByteCount: manager.maxCacheBytes, countStyle: .file)
            Image(systemName: "internaldrive")
                .font(.system(size: 11))
                .foregroundColor(DevelopTheme.labelMuted)
            Text("本地已缓存 \(manager.installed.count) 项 · \(usedText) / 上限 \(quotaText)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(DevelopTheme.labelSecondary)

            Spacer()

            Button("清理本地缓存") {
                manager.clearAllCache()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(manager.installed.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(DevelopTheme.panelBackground)
    }
}

private struct CloudEffectCardView: View {
    let entry: CloudEffectCatalogEntry
    let state: CloudEffectInstallState
    let onDownloadOrUpdate: () -> Void
    let onRemoveCache: () -> Void

    private var isUndownloaded: Bool {
        if case .notDownloaded = state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if entry.kind == .transition {
                TransitionPreviewThumbnailView(
                    effectID: entry.id,
                    parameters: BuiltInTransitionsLibrary.defaultParameters(for: entry),
                    symbolName: BuiltInTransitionsLibrary.symbolName(for: entry.id),
                    isCloudUndownloaded: isUndownloaded,
                    cornerRadius: 6
                )
                .frame(height: 96)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
                        .allowsHitTesting(false)
                )
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: iconName(for: entry.kind))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
                    .frame(width: 30, height: 30)
                    .background(DevelopTheme.accentSoft.opacity(0.45))
                    .cornerRadius(7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(entry.category)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(DevelopTheme.labelSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(DevelopTheme.surfaceSlate.opacity(0.8))
                            .clipShape(Capsule())
                        Text("v\(entry.version)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(DevelopTheme.labelMuted)
                    }
                }
                Spacer(minLength: 0)
            }

            Text(entry.summary.isEmpty ? "跨端视频特效预设包（.veyofx）" : entry.summary)
                .font(.system(size: 11))
                .foregroundColor(DevelopTheme.labelSecondary)
                .lineLimit(2)
                .frame(minHeight: 30, alignment: .topLeading)

            HStack(spacing: 8) {
                let sizeLabel = ByteCountFormatter.string(fromByteCount: max(entry.sizeBytes, 1), countStyle: .file)
                Text("\(entry.kind.displayNameZh) · \(String(format: "%.2fs", entry.defaultDurationSec)) · \(sizeLabel)")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundColor(DevelopTheme.labelMuted)
                Spacer(minLength: 4)
                actionView
            }
        }
        .padding(12)
        .background(DevelopTheme.panelBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var actionView: some View {
        switch state {
        case .notDownloaded:
            Button {
                onDownloadOrUpdate()
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

        case .downloading(let progress):
            ProgressView(value: progress)
                .frame(width: 68)
                .controlSize(.small)

        case .installed:
            HStack(spacing: 6) {
                Label("已缓存", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(red: 0.48, green: 0.88, blue: 0.60))
                Button {
                    onRemoveCache()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundColor(DevelopTheme.labelMuted)
                }
                .buttonStyle(.plain)
                .help("删除此项本地缓存")
            }

        case .updateAvailable(_, let latest):
            Button {
                onDownloadOrUpdate()
            } label: {
                Label("↑ v\(latest)", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)

        case .incompatibleEngine(let required):
            Text("需引擎 v\(required)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.orange)
        }
    }

    private func iconName(for kind: CloudEffectKind) -> String {
        switch kind {
        case .transition: return "sparkles.rectangle.stack"
        case .lut: return "paintpalette"
        case .overlay: return "square.stack.3d.up"
        case .preset: return "slider.horizontal.3"
        }
    }
}
