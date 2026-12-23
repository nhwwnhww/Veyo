import AppKit
import DevelopPanels
import SwiftUI

/// Independent macOS window providing a searchable operation guide & tutorial for all
/// Photo and Video shortcuts, plus live interactive key-recording customization.
struct ShortcutsGuideWindowView: View {
    @ObservedObject private var store = KeyboardShortcutStore.shared

    @State private var selectedCategory: CategoryFilter = .all
    @State private var searchText: String = ""
    @State private var showOnlyCustomized: Bool = false
    @State private var recordingActionID: ShortcutActionID? = nil
    @State private var conflictAlert: ConflictInfo? = nil
    @State private var eventMonitor: Any? = nil
    @State private var showResetAllConfirm: Bool = false

    private enum CategoryFilter: Hashable, Identifiable {
        case all
        case category(ShortcutCategory)

        var id: String {
            switch self {
            case .all: return "all"
            case .category(let cat): return cat.rawValue
            }
        }

        var title: String {
            switch self {
            case .all: return "全部操作指南"
            case .category(let cat): return cat.rawValue
            }
        }

        var iconName: String {
            switch self {
            case .all: return "book.pages"
            case .category(let cat): return cat.iconName
            }
        }
    }

    private struct ConflictInfo: Identifiable {
        let id = UUID()
        let targetAction: ShortcutDefinition
        let conflictingAction: ShortcutDefinition
        let proposedCombo: ShortcutCombo
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)

            HStack(spacing: 0) {
                sidebar
                    .frame(width: 196)
                    .background(DevelopTheme.panelBackground)

                Divider().background(DevelopTheme.divider)

                contentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DevelopTheme.canvasBackground)
            }
        }
        .frame(minWidth: 740, idealWidth: 860, minHeight: 540, idealHeight: 640)
        .preferredColorScheme(.dark)
        .onDisappear {
            stopRecording()
        }
        .alert(item: $conflictAlert) { conflict in
            Alert(
                title: Text("快捷键冲突"),
                message: Text("「\(conflict.proposedCombo.displayString)」当前已被「\(conflict.conflictingAction.title)」使用。要将它改绑到「\(conflict.targetAction.title)」吗？"),
                primaryButton: .default(Text("仍要替换")) {
                    store.setCombo(conflict.proposedCombo, for: conflict.targetAction.id)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .alert("恢复全部默认快捷键", isPresented: $showResetAllConfirm) {
            Button("取消", role: .cancel) {}
            Button("全部恢复默认", role: .destructive) {
                stopRecording()
                store.resetAll()
            }
        } message: {
            Text("这会清除所有 \(store.customizedCount) 项自定义按键设置，恢复为 Veyo 出厂默认配置。")
        }
    }

    // MARK: - Top Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("操作指南与快捷键自定义")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Text("涵盖照片暗房、AI 液化与视频剪辑调色，点击任意可编辑按键即可录制新快捷键")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.75))
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
                TextField("搜索操作、功能或按键…", text: $searchText)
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
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(width: 210)
            .background(DevelopTheme.fieldBackground)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(DevelopTheme.border, lineWidth: 1))
            .cornerRadius(6)

            if store.customizedCount > 0 {
                Button {
                    showResetAllConfirm = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("全部恢复默认 (\(store.customizedCount))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.surfaceSlate)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Category Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            sidebarRow(.all, count: totalCount(for: .all))

            Divider()
                .background(DevelopTheme.divider)
                .padding(.vertical, 6)

            ForEach(ShortcutCategory.allCases) { cat in
                let filter = CategoryFilter.category(cat)
                sidebarRow(filter, count: totalCount(for: filter))
            }

            Spacer()

            Divider().background(DevelopTheme.divider)

            Toggle(isOn: $showOnlyCustomized) {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.below.rectangle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.accent)
                    Text("仅看已自定义")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.top, 8)
            .padding(.horizontal, 6)
        }
        .padding(10)
    }

    private func sidebarRow(_ filter: CategoryFilter, count: Int) -> some View {
        let isSelected = selectedCategory == filter
        return Button {
            selectedCategory = filter
        } label: {
            HStack(spacing: 7) {
                Image(systemName: filter.iconName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.accent)
                    .frame(width: 16)
                Text(filter.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(isSelected ? DevelopTheme.accentForeground.opacity(0.8) : DevelopTheme.labelMuted)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(isSelected ? DevelopTheme.accent : Color.clear)
            .cornerRadius(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Content Area

    private var visibleCategories: [ShortcutCategory] {
        switch selectedCategory {
        case .all:
            return ShortcutCategory.allCases
        case .category(let cat):
            return [cat]
        }
    }

    private var filteredSections: [(ShortcutCategory, [ShortcutDefinition], [ReferenceShortcutItem])] {
        visibleCategories.compactMap { category in
            let defs = filteredDefinitions(in: category)
            let refs = showOnlyCustomized ? [] : filteredReferences(in: category)
            if defs.isEmpty && refs.isEmpty { return nil }
            return (category, defs, refs)
        }
    }

    private var contentArea: some View {
        let sections = filteredSections
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let recordingID = recordingActionID {
                    let def = store.definition(for: recordingID)
                    HStack(spacing: 8) {
                        Image(systemName: "record.circle")
                            .foregroundStyle(DevelopTheme.accent)
                        Text("正在为「\(def.title)」录制新快捷键：请直接按下新的按键组合（支持单键或搭配 ⌘ / ⇧ / ⌥ / ⌃），按 Esc 取消。")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        Spacer()
                        Button("取消") {
                            stopRecording()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(DevelopTheme.accent.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(DevelopTheme.accent.opacity(0.55), lineWidth: 1))
                    .cornerRadius(8)
                }

                ForEach(sections, id: \.0) { category, defs, refs in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: category.iconName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DevelopTheme.accent)
                            Text(category.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DevelopTheme.labelPrimary)
                            Text("\(defs.count + refs.count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }

                        VStack(spacing: 1) {
                            ForEach(defs) { def in
                                customizableRow(def)
                            }
                            ForEach(refs) { ref in
                                referenceRow(ref)
                            }
                        }
                        .background(DevelopTheme.border.opacity(0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(DevelopTheme.border, lineWidth: 1)
                        )
                    }
                }

                if sections.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 28))
                            .foregroundStyle(DevelopTheme.labelMuted)
                        Text(showOnlyCustomized ? "还没有自定义过快捷键" : "没有匹配的操作或快捷键")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                }
            }
            .padding(18)
        }
    }

    private func customizableRow(_ def: ShortcutDefinition) -> some View {
        let isRecording = recordingActionID == def.id
        let isModified = store.isCustomized(def.id)
        let currentCombo = store.combo(for: def.id)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(def.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    if isModified {
                        Text("已自定义")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DevelopTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DevelopTheme.accent.opacity(0.16))
                            .clipShape(Capsule())
                    }
                }
                Text(def.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.76))
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            if isModified {
                Button {
                    if isRecording { stopRecording() }
                    store.reset(def.id)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("恢复默认（\(def.defaultCombo.displayString)）")
            }

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(for: def.id)
                }
            } label: {
                Text(isRecording ? "按下新按键…" : currentCombo.displayString)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        isRecording
                            ? DevelopTheme.accentForeground
                            : (isModified ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minWidth: 74)
                    .background(
                        isRecording
                            ? DevelopTheme.accent
                            : DevelopTheme.fieldBackground
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(
                                isRecording
                                    ? DevelopTheme.accent
                                    : (isModified ? DevelopTheme.accent.opacity(0.6) : DevelopTheme.border),
                                lineWidth: 1
                            )
                    )
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .help("点击修改「\(def.title)」的快捷键")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DevelopTheme.panelBackground)
    }

    private func referenceRow(_ item: ReferenceShortcutItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Text(item.category == .gestures ? "交互技巧" : "系统默认")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.05))
                        .clipShape(Capsule())
                }
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.76))
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            Text(item.keysDisplay)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(DevelopTheme.canvasBackground.opacity(0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 1)
                )
                .cornerRadius(6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DevelopTheme.panelBackground.opacity(0.92))
    }

    // MARK: - Filtering

    private func totalCount(for filter: CategoryFilter) -> Int {
        switch filter {
        case .all:
            return KeyboardShortcutStore.definitions.count + KeyboardShortcutStore.referenceItems.count
        case .category(let cat):
            let defs = KeyboardShortcutStore.definitions.filter { $0.category == cat }.count
            let refs = KeyboardShortcutStore.referenceItems.filter { $0.category == cat }.count
            return defs + refs
        }
    }

    private func filteredDefinitions(in category: ShortcutCategory) -> [ShortcutDefinition] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return KeyboardShortcutStore.definitions.filter { def in
            guard def.category == category else { return false }
            if showOnlyCustomized && !store.isCustomized(def.id) { return false }
            guard !q.isEmpty else { return true }
            let comboText = store.combo(for: def.id).displayString.lowercased()
            return def.title.lowercased().contains(q)
                || def.subtitle.lowercased().contains(q)
                || comboText.contains(q)
                || def.defaultCombo.displayString.lowercased().contains(q)
        }
    }

    private func filteredReferences(in category: ShortcutCategory) -> [ReferenceShortcutItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return KeyboardShortcutStore.referenceItems.filter { item in
            guard item.category == category else { return false }
            guard !q.isEmpty else { return true }
            return item.title.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || item.keysDisplay.lowercased().contains(q)
        }
    }

    // MARK: - Live Key Recorder

    private func startRecording(for id: ShortcutActionID) {
        stopRecording()
        recordingActionID = id
        store.isRecordingShortcut = true

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording cleanly
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            guard let captured = ShortcutCombo.from(event: event) else {
                return nil
            }
            let targetDef = store.definition(for: id)
            stopRecording()

            if let conflict = store.conflictingAction(for: captured, excluding: id) {
                conflictAlert = ConflictInfo(
                    targetAction: targetDef,
                    conflictingAction: conflict,
                    proposedCombo: captured
                )
            } else {
                store.setCombo(captured, for: id)
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        recordingActionID = nil
        store.isRecordingShortcut = false
    }
}
