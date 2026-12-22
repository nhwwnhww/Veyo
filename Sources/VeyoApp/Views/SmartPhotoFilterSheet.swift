import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

struct SmartPhotoFilterSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    enum ResultTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case passed = "通过"
        case failed = "淘汰"
        var id: String { rawValue }
    }

    @State private var resultTab: ResultTab = .all
    @State private var selectedPhotoID: UUID? = nil
    @State private var selectedFaceID: Int? = nil
    @State private var selectedPersonFilterID: UUID? = nil
    @State private var registeringFace: DetectedFaceFocusResult? = nil
    @State private var newPersonName: String = ""
    @State private var keyMonitor: Any? = nil

    private var candidatePhotos: [PhotoItem] {
        appState.photos.filter { !$0.isMissing }
    }

    private var personMatchedPhotoIDs: Set<UUID>? {
        guard let personID = selectedPersonFilterID,
              let profile = appState.registeredPersons.first(where: { $0.id == personID }) else {
            return nil
        }
        return FaceIdentityMatcher.matchingPhotoIDs(
            for: profile,
            in: Array(appState.smartFilterResults.values)
        )
    }

    private var evaluatedEntries: [(photo: PhotoItem, result: PhotoFocusAnalysisResult, decision: PhotoFilterDecision)] {
        let options = appState.smartFilterOptions
        let matchedFilter = personMatchedPhotoIDs
        var list: [(PhotoItem, PhotoFocusAnalysisResult, PhotoFilterDecision)] = []
        list.reserveCapacity(candidatePhotos.count)
        for photo in candidatePhotos {
            guard let result = appState.smartFilterResults[photo.id] else { continue }
            if let matchedFilter, !matchedFilter.contains(photo.id) { continue }
            let decision = result.evaluate(with: options)
            list.append((photo, result, decision))
        }
        return list
    }

    private var passedEntries: [(photo: PhotoItem, result: PhotoFocusAnalysisResult, decision: PhotoFilterDecision)] {
        evaluatedEntries.filter { $0.decision.passed }
    }

    private var failedEntries: [(photo: PhotoItem, result: PhotoFocusAnalysisResult, decision: PhotoFilterDecision)] {
        evaluatedEntries.filter { !$0.decision.passed }
    }

    private var displayedEntries: [(photo: PhotoItem, result: PhotoFocusAnalysisResult, decision: PhotoFilterDecision)] {
        switch resultTab {
        case .all: evaluatedEntries
        case .passed: passedEntries
        case .failed: failedEntries
        }
    }

    private var activeEntry: (photo: PhotoItem, result: PhotoFocusAnalysisResult, decision: PhotoFilterDecision)? {
        if let id = selectedPhotoID,
           let match = displayedEntries.first(where: { $0.photo.id == id }) {
            return match
        }
        return displayedEntries.first
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.09))
            controlsBar
            Divider().background(Color.white.opacity(0.09))

            HSplitView {
                gridPane
                    .frame(minWidth: 460, idealWidth: 580, maxWidth: .infinity, maxHeight: .infinity)

                inspectorPane
                    .frame(minWidth: 340, idealWidth: 400, maxWidth: 480, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().background(Color.white.opacity(0.09))
            footerBar
        }
        .frame(minWidth: 960, idealWidth: 1100, minHeight: 680, idealHeight: 740)
        .background(DevelopTheme.canvasBackground)
        .onAppear {
            if appState.smartFilterResults.isEmpty && !appState.isRunningSmartFilter {
                appState.startSmartFilterScan()
            }
            if selectedPhotoID == nil {
                selectedPhotoID = displayedEntries.first?.photo.id
            }
            installKeyboardNavigation()
        }
        .onDisappear {
            removeKeyboardNavigation()
        }
        .onChange(of: displayedEntries.map(\.photo.id)) { _, ids in
            if let current = selectedPhotoID, ids.contains(current) {
                return
            }
            selectedPhotoID = ids.first
            selectedFaceID = nil
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
                Text("智能选片")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("Smart Photo Filter")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }

            if appState.isRunningSmartFilter {
                HStack(spacing: 8) {
                    ProgressView(
                        value: Double(appState.smartFilterProgressCompleted),
                        total: Double(max(1, appState.smartFilterProgressTotal))
                    )
                    .progressViewStyle(.linear)
                    .frame(width: 140)
                    .tint(DevelopTheme.accent)

                    Text("正在分析 \(appState.smartFilterProgressCompleted)/\(appState.smartFilterProgressTotal)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                        .monospacedDigit()

                    Button("停止") {
                        appState.cancelSmartFilterScan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.leading, 8)
            } else {
                Text("已分析 \(appState.smartFilterResults.count)/\(candidatePhotos.count) 张")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .monospacedDigit()
                    .padding(.leading, 6)
            }

            Spacer()

            Button {
                appState.startSmartFilterScan(forceRescan: true)
            } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appState.isRunningSmartFilter || candidatePhotos.isEmpty)

            Button {
                appState.isSmartFilterSheetPresented = false
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Controls & Filter Bar

    private var controlsBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // Scene Mode
                HStack(spacing: 4) {
                    Text("模式")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                    Picker("", selection: $appState.smartFilterOptions.sceneMode) {
                        ForEach(PhotoFilterSceneMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }

                // 3-Tier Strictness
                HStack(spacing: 4) {
                    Text("强度")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                    Picker("", selection: $appState.smartFilterOptions.intensity) {
                        ForEach(PhotoFilterIntensity.allCases) { tier in
                            Text(tier.title).tag(tier)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }

                Divider().frame(height: 18)

                Toggle("忽略路人", isOn: $appState.smartFilterOptions.ignoreBackgroundFaces)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundColor(DevelopTheme.labelPrimary)

                Toggle("闭眼检测", isOn: $appState.smartFilterOptions.checkClosedEyes)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundColor(DevelopTheme.labelPrimary)

                Spacer()

                // Result Filter Tabs
                HStack(spacing: 4) {
                    resultTabButton(.all, count: evaluatedEntries.count)
                    resultTabButton(.passed, count: passedEntries.count, tint: .green)
                    resultTabButton(.failed, count: failedEntries.count, tint: .red)
                }
            }

            HStack(spacing: 8) {
                Text(appState.smartFilterOptions.intensity.ruleDescription(for: appState.smartFilterOptions.sceneMode))
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelSecondary)

                Spacer()

                if !appState.registeredPersons.isEmpty {
                    registeredPersonsStrip
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(DevelopTheme.surfaceSlate.opacity(0.4))
    }

    private func resultTabButton(_ tab: ResultTab, count: Int, tint: Color? = nil) -> some View {
        let isSelected = resultTab == tab
        return Button {
            resultTab = tab
        } label: {
            HStack(spacing: 4) {
                if let tint {
                    Circle()
                        .fill(tint)
                        .frame(width: 6, height: 6)
                }
                Text("\(tab.rawValue) \(count)")
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .monospacedDigit()
            }
            .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(isSelected ? DevelopTheme.accent : Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var registeredPersonsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    selectedPersonFilterID = nil
                } label: {
                    Text("全部人物")
                        .font(.system(size: 10.5, weight: selectedPersonFilterID == nil ? .semibold : .medium))
                        .foregroundColor(selectedPersonFilterID == nil ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(selectedPersonFilterID == nil ? DevelopTheme.accent : Color.white.opacity(0.08))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                ForEach(appState.registeredPersons) { person in
                    let isSelected = selectedPersonFilterID == person.id
                    let matchCount = FaceIdentityMatcher.matchingPhotoIDs(
                        for: person,
                        in: Array(appState.smartFilterResults.values)
                    ).count
                    Button {
                        selectedPersonFilterID = isSelected ? nil : person.id
                    } label: {
                        HStack(spacing: 5) {
                            if let nsImg = NSImage(data: person.avatarJPEGData) {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 16, height: 16)
                                    .clipShape(Circle())
                            }
                            Text("\(person.name) (\(matchCount))")
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .monospacedDigit()
                        }
                        .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                        .padding(.leading, 4)
                        .padding(.trailing, 8)
                        .padding(.vertical, 3)
                        .background(isSelected ? DevelopTheme.accent : Color.white.opacity(0.10))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除已注册人物「\(person.name)」", role: .destructive) {
                            if selectedPersonFilterID == person.id {
                                selectedPersonFilterID = nil
                            }
                            appState.deleteRegisteredPerson(id: person.id)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 380)
    }

    // MARK: - Left Grid Pane

    private var gridPane: some View {
        Group {
            if displayedEntries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: appState.isRunningSmartFilter ? "sparkles" : "photo.on.rectangle.angled")
                        .font(.system(size: 28))
                        .foregroundColor(DevelopTheme.labelSecondary.opacity(0.7))
                    Text(appState.isRunningSmartFilter ? "正在对相册照片进行端侧合焦与场景分析…" : "当前筛选条件下暂无照片")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 152, maximum: 196), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(displayedEntries, id: \.photo.id) { entry in
                                SmartFilterPhotoCard(
                                    photo: entry.photo,
                                    decision: entry.decision,
                                    isSelected: activeEntry?.photo.id == entry.photo.id,
                                    onSelect: {
                                        selectedPhotoID = entry.photo.id
                                        selectedFaceID = nil
                                    },
                                    onDoubleClick: {
                                        appState.openPhotoInDevelopFromSmartFilter(photoID: entry.photo.id)
                                        dismiss()
                                    }
                                )
                                .id(entry.photo.id)
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: selectedPhotoID) { _, newID in
                        if let newID {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .background(Color(white: 0.09))
    }

    // MARK: - Right Inspector Pane (Leica-Style 1:1 Face Inspection)

    private var inspectorPane: some View {
        Group {
            if let entry = activeEntry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Preview with Face Bounding Boxes
                        faceOverlayPreview(photo: entry.photo, result: entry.result)

                        // Verdict Card
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: entry.decision.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(entry.decision.passed ? .green : .red)
                                Text(entry.decision.passed ? "通过筛选" : "建议淘汰")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(entry.decision.passed ? .green : .red)

                                Spacer()

                                Text("\(Int(entry.decision.headlineScore.rounded())) 分")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(DevelopTheme.labelPrimary)
                                    .monospacedDigit()
                            }

                            Text(entry.decision.reason)
                                .font(.system(size: 11.5))
                                .foregroundColor(DevelopTheme.labelSecondary)

                            // Scene Tag + Optical Cues
                            HStack(spacing: 5) {
                                HStack(spacing: 3.5) {
                                    Image(systemName: entry.decision.sceneTag.iconName)
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(entry.decision.sceneTag.label)
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundColor(DevelopTheme.labelPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.11))
                                .clipShape(Capsule())

                                ForEach(entry.decision.secondaryTags, id: \.self) { cue in
                                    Text(cue)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundColor(DevelopTheme.labelSecondary)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2.5)
                                        .background(Color.white.opacity(0.06))
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.top, 2)
                        }
                        .padding(11)
                        .background(DevelopTheme.surfaceSlate.opacity(0.55))
                        .cornerRadius(9)

                        // Leica-Style 1:1 Face Inspection Strip
                        if !entry.result.faces.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Leica 1:1 人脸检视 (\(entry.result.faces.count))")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(DevelopTheme.labelPrimary)
                                    Spacer()
                                    if entry.decision.ignoredBackgroundCount > 0 {
                                        Text("已忽略 \(entry.decision.ignoredBackgroundCount) 位路人")
                                            .font(.system(size: 10))
                                            .foregroundColor(DevelopTheme.labelSecondary)
                                    }
                                }

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 102, maximum: 124), spacing: 8)],
                                    spacing: 8
                                ) {
                                    ForEach(entry.result.faces) { face in
                                        faceCropCard(face: face)
                                    }
                                }
                            }
                        } else {
                            // Landscape / Non-Portrait Multi-Zone Metrics
                            landscapeMetricsCard(metrics: entry.result.landscapeMetrics)
                        }

                        // Inline Register Person Box
                        if let targetFace = registeringFace {
                            registerPersonPanel(for: targetFace)
                        }
                    }
                    .padding(14)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 24))
                        .foregroundColor(DevelopTheme.labelSecondary.opacity(0.6))
                    Text("选择一张照片查看 1:1 合焦详情")
                        .font(.system(size: 12))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(white: 0.115))
    }

    private func faceOverlayPreview(photo: PhotoItem, result: PhotoFocusAnalysisResult) -> some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.45))

                if let thumb = photo.thumbnail {
                    let imgW = CGFloat(thumb.width)
                    let imgH = CGFloat(thumb.height)
                    let fit = fittedRect(imageSize: CGSize(width: imgW, height: imgH), in: geo.size)

                    Image(decorative: thumb, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: fit.width, height: fit.height)
                        .position(x: fit.midX, y: fit.midY)

                    ForEach(result.faces) { face in
                        let rect = face.displayRect(in: fit)
                        let ignored = appState.smartFilterOptions.ignoreBackgroundFaces && face.isBackgroundPasserby
                        let passed = face.passes(under: appState.smartFilterOptions)
                        let isHighlighted = selectedFaceID == face.id
                        let boxColor: Color = ignored ? Color(white: 0.65) : (passed ? .green : .red)

                        Rectangle()
                            .stroke(
                                boxColor,
                                style: StrokeStyle(
                                    lineWidth: isHighlighted ? 2.5 : 1.5,
                                    dash: ignored ? [4, 3] : []
                                )
                            )
                            .frame(width: max(8, rect.width), height: max(8, rect.height))
                            .position(x: rect.midX, y: rect.midY)
                            .onTapGesture {
                                selectedFaceID = face.id
                            }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .frame(height: 215)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func faceCropCard(face: DetectedFaceFocusResult) -> some View {
        let ignored = appState.smartFilterOptions.ignoreBackgroundFaces && face.isBackgroundPasserby
        let passed = face.passes(under: appState.smartFilterOptions)
        let isHighlighted = selectedFaceID == face.id
        let matched = FaceIdentityMatcher.bestMatch(for: face, in: appState.registeredPersons)

        return VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                if let data = face.cropJPEGData, let nsImg = NSImage(data: data) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 92)
                        .clipped()
                } else {
                    Color.black.opacity(0.35)
                        .frame(height: 92)
                        .overlay(Image(systemName: "person.fill").foregroundColor(.secondary))
                }

                Text("\(Int(face.focusScore.rounded()))")
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background((ignored ? Color.gray : (passed ? Color.green : Color.red)).opacity(0.88))
                    .clipShape(Capsule())
                    .padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 4) {
                if let matched {
                    Text(matched.personName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DevelopTheme.accent)
                        .lineLimit(1)
                } else if ignored {
                    Text("路人")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                } else if face.isEyesClosed {
                    Text("闭眼")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                } else {
                    Text(passed ? "合焦" : "跑焦")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(passed ? .green : .red)
                }

                Spacer(minLength: 2)

                if face.featurePrintData != nil {
                    Button {
                        registeringFace = face
                        newPersonName = matched?.personName ?? ""
                    } label: {
                        Image(systemName: matched != nil ? "person.crop.circle.badge.checkmark" : "person.badge.plus")
                            .font(.system(size: 10.5))
                            .foregroundColor(DevelopTheme.labelSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(matched != nil ? "已识别为 \(matched!.personName)，点击更新/新增样本" : "注册此人物以便按人物筛选")
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(5)
        .background(isHighlighted ? DevelopTheme.accent.opacity(0.18) : Color.white.opacity(0.05))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isHighlighted ? DevelopTheme.accent : Color.white.opacity(0.08), lineWidth: isHighlighted ? 1.5 : 0.75)
        )
        .onTapGesture {
            selectedFaceID = face.id
        }
    }

    private func registerPersonPanel(for face: DetectedFaceFocusResult) -> some View {
        let similarCount = FaceIdentityMatcher.countSimilarFaces(
            to: face,
            in: Array(appState.smartFilterResults.values)
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let data = face.cropJPEGData, let nsImg = NSImage(data: data) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("端侧人物注册")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelPrimary)
                        if similarCount > 0 {
                            Text("当前相册约 \(similarCount) 张相似人脸")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(DevelopTheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DevelopTheme.accent.opacity(0.16))
                                .clipShape(Capsule())
                                .monospacedDigit()
                        }
                    }
                    Text("仅保存在本机，用于按人物快速筛片")
                        .font(.system(size: 10))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                Spacer()
                Button {
                    registeringFace = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                TextField("输入人物名称（如：小王）", text: $newPersonName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))

                Button("保存") {
                    let trimmed = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    appState.registerPerson(name: trimmed, fromFace: face)
                    registeringFace = nil
                    newPersonName = ""
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(newPersonName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(DevelopTheme.surfaceSlate.opacity(0.7))
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(DevelopTheme.accent.opacity(0.45), lineWidth: 1)
        )
    }

    private func landscapeMetricsCard(metrics: LandscapeQualityMetrics) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("多区域光学锐度与曝光健康")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(DevelopTheme.labelPrimary)

            metricRow("综合锐度", String(format: "%.0f 分", metrics.scenicSharpnessScore))
            metricRow("中心区域锐度", String(format: "%.0f 分", metrics.centerSharpnessScore))
            metricRow("峰值三分区域", String(format: "%.0f 分", metrics.peakZoneSharpnessScore))
            metricRow("径向景深反差", String(format: "%.0f", metrics.bokehContrast))
            metricRow("高光过曝占比", String(format: "%.1f%%", metrics.highlightClipRatio * 100))
            metricRow("暗部死黑占比", String(format: "%.1f%%", metrics.shadowCrushRatio * 100))
        }
        .padding(11)
        .background(DevelopTheme.surfaceSlate.opacity(0.45))
        .cornerRadius(9)
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(DevelopTheme.labelSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(DevelopTheme.labelPrimary)
                .monospacedDigit()
        }
    }

    // MARK: - Footer Batch Actions

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 12) {
                Label("通过 \(passedEntries.count) 张", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.green)
                    .monospacedDigit()
                Label("淘汰 \(failedEntries.count) 张", systemImage: "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.red.opacity(0.9))
                    .monospacedDigit()
                Text("快捷键：←/→ 切图 · 1/2/3 切换强度 · Return 精修")
                    .font(.system(size: 10.5))
                    .foregroundColor(DevelopTheme.labelSecondary.opacity(0.85))
            }

            Spacer()

            Button("选中通过照片") {
                let ids = passedEntries.map(\.photo.id)
                appState.applySmartFilterSelection(passedIDs: ids)
                appState.isSmartFilterSheetPresented = false
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(passedEntries.isEmpty)

            Button("通过标 5★") {
                appState.applySmartFilterRatings(
                    passedIDs: passedEntries.map(\.photo.id),
                    failedIDs: failedEntries.map(\.photo.id),
                    passRating: 5,
                    markFlags: false
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(passedEntries.isEmpty)

            Button("通过标旗 / 淘汰标弃") {
                appState.applySmartFilterRatings(
                    passedIDs: passedEntries.map(\.photo.id),
                    failedIDs: failedEntries.map(\.photo.id),
                    passRating: nil,
                    markFlags: true
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(evaluatedEntries.isEmpty)

            Button("进入精修") {
                if let id = activeEntry?.photo.id {
                    appState.openPhotoInDevelopFromSmartFilter(photoID: id)
                    dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(activeEntry == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Helpers & Desktop Keyboard Culling

    private func fittedRect(imageSize: CGSize, in bounds: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return .zero
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
    }

    private func installKeyboardNavigation() {
        removeKeyboardNavigation()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return event }

            switch event.keyCode {
            case 53: // Esc
                if registeringFace != nil {
                    registeringFace = nil
                } else {
                    appState.isSmartFilterSheetPresented = false
                    dismiss()
                }
                return nil
            case 123: // Left arrow
                moveSelection(by: -1)
                return nil
            case 124: // Right arrow
                moveSelection(by: 1)
                return nil
            case 36, 76: // Return / Enter
                if let id = activeEntry?.photo.id {
                    appState.openPhotoInDevelopFromSmartFilter(photoID: id)
                    dismiss()
                }
                return nil
            case 18: // 1 -> High
                appState.smartFilterOptions.intensity = .high
                return nil
            case 19: // 2 -> Medium
                appState.smartFilterOptions.intensity = .medium
                return nil
            case 20: // 3 -> Low
                appState.smartFilterOptions.intensity = .low
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardNavigation() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func moveSelection(by delta: Int) {
        let ids = displayedEntries.map(\.photo.id)
        guard !ids.isEmpty else { return }
        guard let current = selectedPhotoID, let idx = ids.firstIndex(of: current) else {
            selectedPhotoID = ids.first
            return
        }
        let nextIdx = max(0, min(ids.count - 1, idx + delta))
        selectedPhotoID = ids[nextIdx]
        selectedFaceID = nil
    }
}

// MARK: - Smart Filter Grid Card

private struct SmartFilterPhotoCard: View {
    @ObservedObject var photo: PhotoItem
    let decision: PhotoFilterDecision
    let isSelected: Bool
    let onSelect: () -> Void
    let onDoubleClick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Color.black.opacity(0.45)
                if let thumb = photo.thumbnail {
                    Image(decorative: thumb, scale: 1.0)
                        .resizable()
                        .scaledToFill()
                } else {
                    ProgressView().controlSize(.mini)
                }

                VStack {
                    HStack {
                        // Scene Tag
                        HStack(spacing: 3) {
                            Image(systemName: decision.sceneTag.iconName)
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(decision.sceneTag.label)
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Capsule())

                        Spacer()

                        // Pass / Fail Badge
                        HStack(spacing: 3) {
                            Image(systemName: decision.passed ? "checkmark" : "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("\(Int(decision.headlineScore.rounded()))")
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((decision.passed ? Color.green : Color.red).opacity(0.88))
                        .clipShape(Capsule())
                    }

                    Spacer()

                    if decision.closedEyeCount > 0 || !decision.secondaryTags.isEmpty {
                        HStack(spacing: 4) {
                            if decision.closedEyeCount > 0 {
                                Text("闭眼 ×\(decision.closedEyeCount)")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.orange)
                                    .clipShape(Capsule())
                            }
                            ForEach(decision.secondaryTags.prefix(1), id: \.self) { cue in
                                Text(cue)
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.92))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.black.opacity(0.55))
                                    .clipShape(Capsule())
                            }
                            Spacer()
                        }
                    }
                }
                .padding(5)
            }
            .frame(height: 118)
            .clipped()
            .cornerRadius(6)

            Text(photo.filename)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(DevelopTheme.labelPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(6)
        .background(isSelected ? DevelopTheme.accent.opacity(0.20) : Color.white.opacity(0.04))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isSelected ? DevelopTheme.accent : (decision.passed ? Color.green.opacity(0.28) : Color.red.opacity(0.25)),
                    lineWidth: isSelected ? 1.8 : 0.9
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture {
            onSelect()
        }
    }
}
