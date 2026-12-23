import AppKit
import DevelopPanels
import EditEngine
import RawCore
import SwiftUI

struct ExportSheetView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var scenarioPreset: ExportScenarioPreset = .originalHighQuality
    @State private var options: ExportOptions = {
        var opts = ExportOptions()
        ExportScenarioPreset.originalHighQuality.apply(to: &opts)
        return opts
    }()
    @State private var limitLongEdge = false
    @State private var longEdgeValue: Int = 2560
    @State private var destinationFolder: URL? = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

    @State private var isExporting = false
    @State private var completedCount = 0
    @State private var totalCount = 0
    @State private var currentFilename = ""
    @State private var exportErrors: [String] = []
    @State private var exportedURLs: [URL] = []
    @State private var exportTask: Task<Void, Never>?

    private var effectiveOptions: ExportOptions {
        var opts = options
        opts.longEdge = limitLongEdge ? max(64, longEdgeValue) : nil
        return opts
    }

    var body: some View {
        let targets = appState.exportTargets
        let estimate = computeEstimate(for: targets, options: effectiveOptions)
        let previewMetadata = targets.first?.metadata

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("导出 \(targets.count) 张照片")
                        .font(.system(size: 16, weight: .semibold))
                    Text(scenarioPreset.subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("关闭") {
                    exportTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            // Quick scenario & social media presets (2x3 grid)
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ], spacing: 6) {
                ForEach(ExportScenarioPreset.allCases) { preset in
                    let isSelected = (scenarioPreset == preset)
                    Button {
                        applyScenarioPreset(preset)
                    } label: {
                        Text(preset.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(isSelected ? DevelopTheme.accent : DevelopTheme.surfaceSlate)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                }
            }

            Form {
                Section("文件格式") {
                    Picker("格式", selection: $options.format) {
                        Text("JPEG").tag(ExportFormat.jpeg)
                        Text("HEIC").tag(ExportFormat.heic)
                        Text("16-bit TIFF").tag(ExportFormat.tiff16)
                        Text("PNG").tag(ExportFormat.png)
                    }

                    if options.format == .jpeg || options.format == .heic {
                        HStack {
                            Text("画质")
                            Slider(value: $options.quality, in: 0.1...1.0, step: 0.01)
                            Text("\(Int((options.quality * 100).rounded()))%")
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }

                    Picker("色彩空间", selection: $options.colorSpace) {
                        Text("sRGB（网页 / 社交通用）").tag(ExportColorSpace.sRGB)
                        Text("Display P3（Apple 广色域）").tag(ExportColorSpace.displayP3)
                        Text("Adobe RGB（印刷）").tag(ExportColorSpace.adobeRGB)
                    }

                    TextField("文件名后缀", text: $options.filenameSuffix, prompt: Text("例如 _edit"))
                }

                Section("EXIF 摄影相框与水印") {
                    Picker("相框样式", selection: $options.frameStyle) {
                        ForEach(ExportFrameStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    Picker("社媒画幅适配", selection: $options.targetAspectFit) {
                        ForEach(ExportAspectFitPreset.allCases) { fit in
                            Text(fit.displayName).tag(fit)
                        }
                    }

                    if options.frameStyle.supportsEXIFText {
                        Toggle("在底栏显示 EXIF 拍摄参数", isOn: $options.showEXIFInFrame)
                        if options.showEXIFInFrame {
                            let camText = previewMetadata?.displayCameraName ?? "Veyo Photography"
                            let specs = Exporter.formattedEXIFSpecs(from: previewMetadata)
                            HStack(spacing: 6) {
                                Image(systemName: "camera.aperture")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(DevelopTheme.accent)
                                Text(specs.isEmpty ? camText : "\(camText)  |  \(specs)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }

                    TextField(
                        "自定义水印署名",
                        text: $options.watermarkText,
                        prompt: Text(options.frameStyle == .none ? "例如 © Your Name（右下角半透明署名）" : "例如 © Your Name（显示在相框底栏）")
                    )
                }

                Section("尺寸与隐私保护") {
                    Toggle("限制长边像素", isOn: $limitLongEdge)
                    if limitLongEdge {
                        HStack {
                            Text("长边 (px)")
                            TextField("像素", value: $longEdgeValue, format: .number)
                                .frame(width: 90)
                            Picker("", selection: $longEdgeValue) {
                                Text("1600 px").tag(1600)
                                Text("1800 px").tag(1800)
                                Text("1920 px").tag(1920)
                                Text("2560 px").tag(2560)
                                Text("3840 px").tag(3840)
                                Text("4096 px").tag(4096)
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("保留 EXIF 拍摄信息与 GPS 位置", isOn: $options.includeMetadata)
                        HStack(spacing: 4) {
                            Image(systemName: options.includeMetadata ? "info.circle" : "lock.shield.fill")
                                .font(.system(size: 10))
                                .foregroundColor(options.includeMetadata ? .secondary : .green)
                            Text(
                                options.includeMetadata
                                    ? "将保留相机型号、镜头参数、拍摄时间与 GPS 定位"
                                    : "已开启隐私保护：导出时自动剥离设备信息、拍摄时间与 GPS 定位"
                            )
                            .font(.system(size: 10.5))
                            .foregroundColor(options.includeMetadata ? .secondary : .green)
                        }
                    }
                }

                Section("保存位置") {
                    HStack {
                        Text(destinationFolder?.path ?? "未选择文件夹")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Button("选择文件夹…") {
                            chooseDestinationFolder()
                        }
                        .disabled(isExporting)
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: options) { _, _ in
                syncScenarioPresetFromCurrentOptions()
            }
            .onChange(of: limitLongEdge) { _, _ in
                syncScenarioPresetFromCurrentOptions()
            }
            .onChange(of: longEdgeValue) { _, _ in
                syncScenarioPresetFromCurrentOptions()
            }

            // Real-time estimated file size summary
            if !targets.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.checkmark")
                        .font(.system(size: 14))
                        .foregroundColor(DevelopTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        if targets.count == 1, let singleDims = estimate.firstDimensions {
                            Text("预估导出尺寸：\(Int(singleDims.width)) × \(Int(singleDims.height)) px")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                        } else {
                            Text("批量导出 \(targets.count) 张 · 平均约 \(Exporter.formattedByteCount(estimate.averageBytes))/张")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                        }
                        Text("预估体积随画面细节略有浮动")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("预计体积")
                            .font(.system(size: 9.5))
                            .foregroundColor(.secondary)
                        Text("≈ \(Exporter.formattedByteCount(estimate.totalBytes))")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundColor(DevelopTheme.accent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(DevelopTheme.wellBackground)
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
            }

            if isExporting {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(completedCount), total: Double(max(1, totalCount)))
                    HStack {
                        Text("正在导出 \(currentFilename)…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(completedCount) / \(totalCount)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                    }
                }
            } else if !exportedURLs.isEmpty || !exportErrors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !exportedURLs.isEmpty {
                        Text("已导出 \(exportedURLs.count) 个文件至 \(destinationFolder?.lastPathComponent ?? "目标文件夹")。")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.green)
                    }
                    ForEach(exportErrors, id: \.self) { err in
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundColor(.red)
                    }
                }
            }

            HStack {
                if !exportedURLs.isEmpty, let folder = destinationFolder {
                    Button("在访达中显示") {
                        NSWorkspace.shared.selectFile(exportedURLs.first?.path, inFileViewerRootedAtPath: folder.path)
                    }
                }
                Spacer()
                if isExporting {
                    Button("取消导出") {
                        exportTask?.cancel()
                        isExporting = false
                    }
                } else {
                    Button("开始导出") {
                        startExport(targets: targets)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targets.isEmpty || destinationFolder == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .preferredColorScheme(.dark)
    }

    private func applyScenarioPreset(_ preset: ExportScenarioPreset) {
        scenarioPreset = preset
        guard preset != .custom else { return }
        var next = options
        preset.apply(to: &next)
        options = next
        if let le = next.longEdge {
            limitLongEdge = true
            longEdgeValue = le
        } else {
            limitLongEdge = false
        }
    }

    private func syncScenarioPresetFromCurrentOptions() {
        let detected = ExportScenarioPreset.detect(from: effectiveOptions)
        if scenarioPreset != detected {
            scenarioPreset = detected
        }
    }

    private struct ExportEstimate {
        let totalBytes: Int64
        let averageBytes: Int64
        let firstDimensions: CGSize?
    }

    private func computeEstimate(for targets: [PhotoItem], options: ExportOptions) -> ExportEstimate {
        guard !targets.isEmpty else {
            return ExportEstimate(totalBytes: 0, averageBytes: 0, firstDimensions: nil)
        }
        var total: Int64 = 0
        var firstDims: CGSize? = nil
        for item in targets {
            let nativeSize: CGSize = {
                if let src = item.source, src.nativeSize.width > 0, src.nativeSize.height > 0 {
                    return src.nativeSize
                }
                if let meta = item.metadata, meta.pixelWidth > 0, meta.pixelHeight > 0 {
                    return CGSize(width: meta.pixelWidth, height: meta.pixelHeight)
                }
                return CGSize(width: 6000, height: 4000)
            }()
            let dims = Exporter.estimatedOutputDimensions(
                nativeSize: nativeSize,
                crop: item.settings.crop,
                longEdge: options.longEdge,
                frameStyle: options.frameStyle,
                targetAspectFit: options.targetAspectFit
            )
            if firstDims == nil {
                firstDims = dims
            }
            total += Exporter.estimatedFileSizeBytes(outputDimensions: dims, options: options)
        }
        let avg = total / Int64(targets.count)
        return ExportEstimate(totalBytes: total, averageBytes: avg, firstDimensions: firstDims)
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择导出文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            destinationFolder = panel.url
        }
    }

    private func startExport(targets: [PhotoItem]) {
        guard let folder = destinationFolder, !targets.isEmpty else { return }

        let exportOpts = effectiveOptions

        isExporting = true
        completedCount = 0
        totalCount = targets.count
        exportedURLs = []
        exportErrors = []

        exportTask = Task {
            for item in targets {
                if Task.isCancelled { break }
                currentFilename = item.filename

                if item.isMissing {
                    exportErrors.append("\(item.filename): 原图文件丢失（离线）")
                    completedCount += 1
                    continue
                }

                if item.source == nil {
                    _ = await appState.ensureSourceLoaded(for: item)
                }
                guard let source = item.source else {
                    exportErrors.append("\(item.filename): 无法打开原图文件")
                    completedCount += 1
                    continue
                }

                let settings = item.settings
                let pipeline = item.pipeline
                do {
                    let outputURL = try await Exporter.export(
                        source: source,
                        pipeline: pipeline,
                        settings: settings,
                        options: exportOpts,
                        toFolder: folder
                    )
                    exportedURLs.append(outputURL)
                } catch {
                    exportErrors.append("\(item.filename): \(error.localizedDescription)")
                }
                completedCount += 1
            }

            isExporting = false
            currentFilename = ""
            if exportErrors.isEmpty && !exportedURLs.isEmpty {
                appState.showToast("已导出 \(exportedURLs.count) 张照片")
            }
        }
    }
}
