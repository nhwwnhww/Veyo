import AppKit
import CoreImage
import DevelopPanels
import EditEngine
import SwiftUI

struct LiquifyStudioSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    enum StudioTab: String, CaseIterable, Identifiable {
        case manual = "手动液化"
        case face = "AI 美颜"
        case body = "AI 美体"
        var id: String { rawValue }
    }

    @State private var activeTab: StudioTab = .manual
    @State private var draftLiquify: PhotoLiquifySettings = .default
    @State private var strokeRedoStack: [PhotoLiquifyStroke] = []

    // Manual brush state
    @State private var activeTool: PhotoLiquifyToolKind = .push
    @State private var brushRadius: Double = 0.10
    @State private var brushStrength: Double = 0.55
    @State private var activeStroke: PhotoLiquifyStroke? = nil
    @State private var hoverPoint: CGPoint? = nil

    // Base & warped display images
    @State private var baseCIImage: CIImage? = nil
    @State private var baseCGImage: CGImage? = nil
    @State private var warpedCGImage: CGImage? = nil
    @State private var isLoadingBase: Bool = true
    @State private var isComparingBefore: Bool = false

    // Vision detections & person mask
    @State private var detectedFaces: [PhotoLiquifyDetectedFace] = []
    @State private var detectedBodies: [PhotoLiquifyDetectedBody] = []
    @State private var selectedFaceID: UUID? = nil
    @State private var selectedBodyID: UUID? = nil
    @State private var cachedPersonMask: [Float]? = nil
    @State private var isDetectingAnchors: Bool = false

    // Coalesced GPU warp task
    @State private var renderTask: Task<Void, Never>? = nil
    @State private var keyMonitor: Any? = nil

    private var displayedCGImage: CGImage? {
        if isComparingBefore || !draftLiquify.isEnabled {
            return baseCGImage
        }
        return warpedCGImage ?? baseCGImage
    }

    private var effectiveSettingsForRender: PhotoLiquifySettings {
        var s = draftLiquify
        if let activeStroke {
            s.strokes.append(activeStroke)
        }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.09))

            HStack(spacing: 0) {
                canvasPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider().background(Color.white.opacity(0.09))

                inspectorPane
                    .frame(width: 324)
                    .frame(maxHeight: .infinity)
            }

            Divider().background(Color.white.opacity(0.09))
            footerBar
        }
        .frame(minWidth: 980, idealWidth: 1120, minHeight: 680, idealHeight: 740)
        .background(DevelopTheme.windowBackground)
        .onAppear {
            if let photo = appState.activePhoto {
                draftLiquify = photo.settings.liquify
            }
            loadBaseImageAndDetectAnchors()
            installKeyboardShortcuts()
        }
        .onDisappear {
            renderTask?.cancel()
            removeKeyboardShortcuts()
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.rays")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
                Text("非破坏性液化工作台")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("GPU Metal Liquify")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }

            if isDetectingAnchors {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在识别人脸、人体骨架与人像保护蒙版…")
                        .font(.system(size: 11))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .padding(.leading, 8)
            } else {
                HStack(spacing: 8) {
                    if !detectedFaces.isEmpty {
                        Label("\(detectedFaces.count) 张人脸", systemImage: "face.smiling")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(DevelopTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(DevelopTheme.accent.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    if !detectedBodies.isEmpty {
                        Label("\(detectedBodies.count) 位人体", systemImage: "figure.stand")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.cyan.opacity(0.14))
                            .clipShape(Capsule())
                    }
                }
                .padding(.leading, 6)
            }

            Spacer()

            Toggle("启用液化", isOn: $draftLiquify.isEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11))
                .foregroundColor(DevelopTheme.labelSecondary)

            // Hold-to-compare button
            Text(isComparingBefore ? "原图对比中" : "按住对比原图")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isComparingBefore ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(isComparingBefore ? DevelopTheme.accent : Color.white.opacity(0.09))
                .clipShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in isComparingBefore = true }
                        .onEnded { _ in isComparingBefore = false }
                )

            Button {
                appState.isLiquifyStudioPresented = false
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
        .padding(.vertical, 11)
        .background(DevelopTheme.chromeBackground)
    }

    // MARK: - Interactive GPU Canvas

    private var canvasPane: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.08)

                if isLoadingBase {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载高清画布…")
                            .font(.system(size: 12))
                            .foregroundColor(DevelopTheme.labelSecondary)
                    }
                } else if let cgImg = displayedCGImage {
                    let imgSize = CGSize(width: CGFloat(cgImg.width), height: CGFloat(cgImg.height))
                    let fit = fittedRect(imageSize: imgSize, in: geo.size.insetBy(dx: 24, dy: 24), offset: CGPoint(x: 24, y: 24))

                    Image(decorative: cgImg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: fit.width, height: fit.height)
                        .position(x: fit.midX, y: fit.midY)
                        .allowsHitTesting(false)

                    // Face selection boxes in AI Face tab
                    if activeTab == .face && !isComparingBefore {
                        ForEach(draftLiquify.faceAdjustments) { face in
                            let rect = CGRect(
                                x: fit.minX + face.boxX * fit.width,
                                y: fit.minY + face.boxY * fit.height,
                                width: face.boxWidth * fit.width,
                                height: face.boxHeight * fit.height
                            )
                            let isSelected = selectedFaceID == face.id
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isSelected ? DevelopTheme.accent : Color.white.opacity(0.55), lineWidth: isSelected ? 2 : 1)
                                .frame(width: max(18, rect.width), height: max(18, rect.height))
                                .position(x: rect.midX, y: rect.midY)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedFaceID = face.id
                                }
                        }
                    }

                    // Body selection boxes in AI Body tab
                    if activeTab == .body && !isComparingBefore {
                        ForEach(draftLiquify.bodyAdjustments) { bodyAdj in
                            let rect = CGRect(
                                x: fit.minX + bodyAdj.boxX * fit.width,
                                y: fit.minY + bodyAdj.boxY * fit.height,
                                width: bodyAdj.boxWidth * fit.width,
                                height: bodyAdj.boxHeight * fit.height
                            )
                            let isSelected = selectedBodyID == bodyAdj.id
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isSelected ? Color.cyan : Color.white.opacity(0.45), style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: [6, 4]))
                                .frame(width: max(24, rect.width), height: max(24, rect.height))
                                .position(x: rect.midX, y: rect.midY)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedBodyID = bodyAdj.id
                                }
                        }
                    }

                    // Manual Liquify Brush Interaction Layer
                    if activeTab == .manual && !isComparingBefore {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: fit.width, height: fit.height)
                            .position(x: fit.midX, y: fit.midY)
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    hoverPoint = CGPoint(x: fit.minX + loc.x, y: fit.minY + loc.y)
                                case .ended:
                                    hoverPoint = nil
                                }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let nx = Double(value.location.x / max(1, fit.width))
                                        let ny = Double(value.location.y / max(1, fit.height))
                                        let pt = PhotoLiquifyPoint(x: nx, y: ny)
                                        hoverPoint = CGPoint(x: fit.minX + value.location.x, y: fit.minY + value.location.y)

                                        if activeStroke == nil {
                                            activeStroke = PhotoLiquifyStroke(
                                                tool: activeTool,
                                                points: [pt],
                                                radius: brushRadius,
                                                strength: brushStrength
                                            )
                                        } else {
                                            if let last = activeStroke?.points.last {
                                                let dist = hypot(pt.x - last.x, pt.y - last.y)
                                                if dist >= 0.003 || activeTool != .push {
                                                    activeStroke?.points.append(pt)
                                                }
                                            } else {
                                                activeStroke?.points.append(pt)
                                            }
                                        }
                                        scheduleWarpRender()
                                    }
                                    .onEnded { _ in
                                        if let finished = activeStroke {
                                            draftLiquify.strokes.append(finished)
                                            strokeRedoStack.removeAll()
                                            activeStroke = nil
                                            scheduleWarpRender()
                                        }
                                    }
                            )

                        // Brush cursor ring
                        if let hover = hoverPoint {
                            let radiusPx = CGFloat(brushRadius) * min(fit.width, fit.height)
                            Circle()
                                .stroke(Color.white.opacity(0.9), lineWidth: 1.2)
                                .shadow(color: .black.opacity(0.65), radius: 1.5)
                                .frame(width: radiusPx * 2, height: radiusPx * 2)
                                .position(hover)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Right Inspector Pane

    private var inspectorPane: some View {
        VStack(spacing: 0) {
            Picker("", selection: $activeTab) {
                ForEach(StudioTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider().background(Color.white.opacity(0.08))

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch activeTab {
                    case .manual:
                        manualBrushControls
                    case .face:
                        aiFaceControls
                    case .body:
                        aiBodyControls
                    }
                }
                .padding(14)
            }
        }
        .background(Color(white: 0.115))
    }

    private var manualBrushControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手动液化画笔")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DevelopTheme.labelPrimary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(PhotoLiquifyToolKind.allCases) { tool in
                    let isSelected = activeTool == tool
                    Button {
                        activeTool = tool
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tool.iconName)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tool.title)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                        .background(isSelected ? DevelopTheme.accent : Color.white.opacity(0.07))
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
            }

            liquifySlider(
                title: "画笔大小",
                value: $brushRadius,
                range: 0.02...0.30,
                displayText: "\(Int((brushRadius * 100).rounded()))%"
            )

            liquifySlider(
                title: "画笔力度",
                value: $brushStrength,
                range: 0.05...1.0,
                displayText: "\(Int((brushStrength * 100).rounded()))%"
            )

            backgroundProtectionToggle

            Divider().background(Color.white.opacity(0.08))

            HStack(spacing: 8) {
                Button {
                    undoStroke()
                } label: {
                    Label("撤销笔画", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(draftLiquify.strokes.isEmpty)

                Button {
                    redoStroke()
                } label: {
                    Label("重做", systemImage: "arrow.uturn.forward")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(strokeRedoStack.isEmpty)
            }

            if !draftLiquify.strokes.isEmpty {
                Button("清空全部手动画笔 (\(draftLiquify.strokes.count))", role: .destructive) {
                    draftLiquify.strokes.removeAll()
                    strokeRedoStack.removeAll()
                    scheduleWarpRender()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }

            Text("提示：按 [ / ] 可快速调节画笔大小，按住顶部「按住对比原图」可实时查看前后差异。")
                .font(.system(size: 10.5))
                .foregroundColor(DevelopTheme.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var aiFaceControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if draftLiquify.faceAdjustments.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 24))
                        .foregroundColor(DevelopTheme.labelSecondary.opacity(0.6))
                    Text(isDetectingAnchors ? "正在检测画面中的人脸特征点…" : "未检测到可美型的人脸")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                // Multi-face selector
                if draftLiquify.faceAdjustments.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("选择人脸（支持多人独立调节）")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(DevelopTheme.labelSecondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(draftLiquify.faceAdjustments.enumerated()), id: \.element.id) { idx, face in
                                    let isSelected = selectedFaceID == face.id
                                    let avatar = detectedFaces.first(where: { $0.id == face.id })?.avatarJPEGData
                                    Button {
                                        selectedFaceID = face.id
                                    } label: {
                                        VStack(spacing: 3) {
                                            if let avatar, let nsImg = NSImage(data: avatar) {
                                                Image(nsImage: nsImg)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 42, height: 42)
                                                    .clipShape(Circle())
                                                    .overlay(
                                                        Circle().stroke(isSelected ? DevelopTheme.accent : Color.white.opacity(0.2), lineWidth: isSelected ? 2 : 1)
                                                    )
                                            } else {
                                                Circle()
                                                    .fill(Color.white.opacity(0.1))
                                                    .frame(width: 42, height: 42)
                                                    .overlay(Text("#\(idx + 1)").font(.system(size: 11, weight: .semibold)))
                                            }
                                            Text("人脸 \(idx + 1)")
                                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                                .foregroundColor(isSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if let idx = selectedFaceIndex {
                    let binding = $draftLiquify.faceAdjustments[idx]
                    liquifySlider(title: "瘦脸", value: binding.slimFace, range: 0...100, displayText: "\(Int(binding.wrappedValue.slimFace.rounded()))", onChange: scheduleWarpRender)
                    liquifySlider(title: "瘦下颌", value: binding.jawline, range: 0...100, displayText: "\(Int(binding.wrappedValue.jawline.rounded()))", onChange: scheduleWarpRender)
                    liquifySlider(title: "大眼", value: binding.eyeEnlarge, range: 0...100, displayText: "\(Int(binding.wrappedValue.eyeEnlarge.rounded()))", onChange: scheduleWarpRender)
                    liquifySlider(title: "瘦鼻", value: binding.slimNose, range: 0...100, displayText: "\(Int(binding.wrappedValue.slimNose.rounded()))", onChange: scheduleWarpRender)
                    liquifySlider(title: "小脸", value: binding.smallFace, range: 0...100, displayText: "\(Int(binding.wrappedValue.smallFace.rounded()))", onChange: scheduleWarpRender)

                    Button("重置当前人脸参数") {
                        draftLiquify.faceAdjustments[idx].resetSliders()
                        scheduleWarpRender()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(draftLiquify.faceAdjustments[idx].isDefault)
                }

                backgroundProtectionToggle
            }
        }
    }

    private var aiBodyControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if draftLiquify.bodyAdjustments.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "figure.stand")
                        .font(.system(size: 24))
                        .foregroundColor(DevelopTheme.labelSecondary.opacity(0.6))
                    Text(isDetectingAnchors ? "正在检测人体骨架关节点…" : "未检测到可美型的人体骨架")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                if draftLiquify.bodyAdjustments.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(Array(draftLiquify.bodyAdjustments.enumerated()), id: \.element.id) { idx, bodyAdj in
                            let isSelected = selectedBodyID == bodyAdj.id
                            Button("人物 \(idx + 1)") {
                                selectedBodyID = bodyAdj.id
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? .cyan : .secondary)
                            .controlSize(.small)
                        }
                    }
                }

                if let idx = selectedBodyIndex {
                    let binding = $draftLiquify.bodyAdjustments[idx]
                    liquifySlider(title: "收腰", value: binding.slimWaist, range: 0...100, displayText: "\(Int(binding.wrappedValue.slimWaist.rounded()))", onChange: scheduleWarpRender)
                    liquifySlider(title: "小头", value: binding.smallHead, range: 0...100, displayText: "\(Int(binding.wrappedValue.smallHead.rounded()))", onChange: scheduleWarpRender)

                    if binding.wrappedValue.hasLegs {
                        liquifySlider(title: "瘦腿", value: binding.slimLegs, range: 0...100, displayText: "\(Int(binding.wrappedValue.slimLegs.rounded()))", onChange: scheduleWarpRender)
                        liquifySlider(title: "拉长腿", value: binding.elongateLegs, range: 0...100, displayText: "\(Int(binding.wrappedValue.elongateLegs.rounded()))", onChange: scheduleWarpRender)
                    } else {
                        Text("当前人物画面未包含完整下肢，已自动隐藏瘦腿/长腿滑块。")
                            .font(.system(size: 10.5))
                            .foregroundColor(DevelopTheme.labelSecondary)
                    }

                    Button("重置当前美体参数") {
                        draftLiquify.bodyAdjustments[idx].resetSliders()
                        scheduleWarpRender()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(draftLiquify.bodyAdjustments[idx].isDefault)
                }

                backgroundProtectionToggle
            }
        }
    }

    private var backgroundProtectionToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { draftLiquify.protectBackground },
                set: { newVal in
                    draftLiquify.protectBackground = newVal
                    scheduleWarpRender()
                }
            )) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 11))
                        .foregroundColor(DevelopTheme.accent)
                    Text("背景防畸变保护")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(DevelopTheme.labelPrimary)
                }
            }
            .toggleStyle(.checkbox)

            Text("开启后自动利用人像分割蒙版抑制背景门框、栏杆与地平线变形。")
                .font(.system(size: 10))
                .foregroundColor(DevelopTheme.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .background(Color.white.opacity(0.05))
        .cornerRadius(8)
    }

    private func liquifySlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        displayText: String,
        onChange: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Spacer()
                Text(displayText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range)
                .controlSize(.small)
                .tint(DevelopTheme.accent)
                .onChange(of: value.wrappedValue) { _, _ in
                    onChange?()
                }
        }
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button("全部重置", role: .destructive) {
                draftLiquify.reset()
                strokeRedoStack.removeAll()
                scheduleWarpRender()
            }
            .buttonStyle(.bordered)
            .disabled(draftLiquify.isDefault && draftLiquify.strokes.isEmpty)

            Spacer()

            Button("取消") {
                appState.isLiquifyStudioPresented = false
                dismiss()
            }
            .buttonStyle(.bordered)

            Button("应用液化") {
                appState.applyLiquifySettings(draftLiquify)
                appState.isLiquifyStudioPresented = false
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(DevelopTheme.chromeBackground)
    }

    // MARK: - Data Loading, Vision Detection & GPU Warp Rendering

    private var selectedFaceIndex: Int? {
        if let id = selectedFaceID,
           let idx = draftLiquify.faceAdjustments.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return draftLiquify.faceAdjustments.isEmpty ? nil : 0
    }

    private var selectedBodyIndex: Int? {
        if let id = selectedBodyID,
           let idx = draftLiquify.bodyAdjustments.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return draftLiquify.bodyAdjustments.isEmpty ? nil : 0
    }

    private func loadBaseImageAndDetectAnchors() {
        guard let photo = appState.activePhoto else {
            isLoadingBase = false
            return
        }
        var unliquifiedSettings = photo.settings
        unliquifiedSettings.liquify = .default

        Task {
            guard let pipeline = await appState.ensureSourceLoaded(for: photo) else {
                await MainActor.run { isLoadingBase = false }
                return
            }

            let rendered: (CIImage, CGImage)? = await Task.detached(priority: .userInitiated) {
                guard let ci = try? pipeline.renderForDisplay(
                    unliquifiedSettings,
                    quality: .preview(maxPixelSize: 1600),
                    includeCrop: true,
                    overlays: .init(),
                    interactive: false
                ),
                      let cg = RenderContext.shared.ciContext.createCGImage(ci, from: ci.extent) else {
                    return nil
                }
                return (ci, cg)
            }.value

            await MainActor.run {
                if let (ci, cg) = rendered {
                    baseCIImage = ci
                    baseCGImage = cg
                    isLoadingBase = false
                    scheduleWarpRender()
                    detectAnchorsAndMask(from: cg)
                } else {
                    isLoadingBase = false
                }
            }
        }
    }

    private func detectAnchorsAndMask(from cgImage: CGImage) {
        isDetectingAnchors = true
        let existingFaces = draftLiquify.faceAdjustments
        let existingBodies = draftLiquify.bodyAdjustments

        Task.detached(priority: .userInitiated) {
            let mask = PhotoLiquifyPersonMaskGenerator().generateMask(from: cgImage, gridSize: 224)
            let faces = PhotoLiquifyFaceAnchorDetector().detectFaces(
                in: cgImage,
                existingAdjustments: existingFaces
            )
            let bodies = PhotoLiquifyBodyAnchorDetector().detectBodies(
                in: cgImage,
                personMask: mask,
                maskGridSize: 224,
                existingAdjustments: existingBodies
            )

            await MainActor.run {
                detectedFaces = faces
                detectedBodies = bodies
                cachedPersonMask = mask
                draftLiquify.faceAdjustments = faces.map(\.adjustment)
                draftLiquify.bodyAdjustments = bodies.map(\.adjustment)
                selectedFaceID = draftLiquify.faceAdjustments.first?.id
                selectedBodyID = draftLiquify.bodyAdjustments.first?.id
                isDetectingAnchors = false
                if !draftLiquify.isDefault {
                    scheduleWarpRender()
                }
            }
        }
    }

    private func scheduleWarpRender() {
        guard let baseCI = baseCIImage else { return }
        let settings = effectiveSettingsForRender
        let mask = cachedPersonMask

        renderTask?.cancel()
        if settings.isDefault {
            warpedCGImage = baseCGImage
            return
        }

        renderTask = Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return }
            let warpedCI = PhotoLiquifyProcessor(gridSize: 224).apply(
                to: baseCI,
                settings: settings,
                personMask: mask
            )
            if Task.isCancelled { return }
            guard let cg = RenderContext.shared.ciContext.createCGImage(warpedCI, from: warpedCI.extent) else {
                return
            }
            if Task.isCancelled { return }
            await MainActor.run {
                warpedCGImage = cg
            }
        }
    }

    private func undoStroke() {
        guard let last = draftLiquify.strokes.popLast() else { return }
        strokeRedoStack.append(last)
        scheduleWarpRender()
    }

    private func redoStroke() {
        guard let next = strokeRedoStack.popLast() else { return }
        draftLiquify.strokes.append(next)
        scheduleWarpRender()
    }

    private func fittedRect(imageSize: CGSize, in bounds: CGSize, offset: CGPoint) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return .zero
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: offset.x + (bounds.width - w) * 0.5,
            y: offset.y + (bounds.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func installKeyboardShortcuts() {
        removeKeyboardShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if event.keyCode == 53 && mods.isEmpty { // Esc
                appState.isLiquifyStudioPresented = false
                dismiss()
                return nil
            }
            if mods == [.command] && event.charactersIgnoringModifiers?.lowercased() == "z" {
                undoStroke()
                return nil
            }
            if mods == [.command, .shift] && event.charactersIgnoringModifiers?.lowercased() == "z" {
                redoStroke()
                return nil
            }
            if mods.isEmpty, let ch = event.charactersIgnoringModifiers {
                if ch == "[" {
                    brushRadius = max(0.02, brushRadius - 0.015)
                    return nil
                } else if ch == "]" {
                    brushRadius = min(0.30, brushRadius + 0.015)
                    return nil
                }
            }
            return event
        }
    }

    private func removeKeyboardShortcuts() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

private extension CGSize {
    func insetBy(dx: CGFloat, dy: CGFloat) -> CGSize {
        CGSize(width: max(1, width - dx * 2), height: max(1, height - dy * 2))
    }
}
