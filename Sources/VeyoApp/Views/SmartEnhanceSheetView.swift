import DevelopPanels
import EditEngine
import SwiftUI

struct SmartEnhanceSheetView: View {
    @ObservedObject var appState: AppState

    private var selectedRecommendation: SmartStyleRecommendation? {
        guard let session = appState.smartEnhanceSession,
              let selectedID = appState.smartEnhanceSelectedStyleID else {
            return nil
        }
        return session.recommendations.first(where: { $0.templateID == selectedID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            if appState.isAnalyzingSmartEnhance {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在分析原片影调、高光余量与色彩分布…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                    Spacer()
                }
                .frame(height: 128)
                .padding(.horizontal, 8)
            } else if let session = appState.smartEnhanceSession {
                HStack(spacing: 10) {
                    ForEach(session.recommendations) { rec in
                        SmartStyleCardView(
                            recommendation: rec,
                            thumbnail: appState.smartEnhanceThumbnails[rec.templateID],
                            isSelected: appState.smartEnhanceSelectedStyleID == rec.templateID,
                            onSelect: {
                                appState.selectSmartEnhanceStyle(rec.templateID)
                            }
                        )
                    }
                }
            }

            footerBar
        }
        .padding(14)
        .frame(maxWidth: 740)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DevelopTheme.panelBackground.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 22, x: 0, y: 10)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
                Text("智能风格推荐")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
            }

            if let analysis = appState.smartEnhanceSession?.analysis {
                Text(analysis.detectedKey.displayTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(DevelopTheme.accentForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(DevelopTheme.accent)
                    .clipShape(Capsule())

                Text(analysis.diagnosisText)
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                appState.cancelSmartEnhance()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .frame(width: 22, height: 22)
                    .background(DevelopTheme.surfaceSlate)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭并还原")
        }
    }

    private var footerBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Text("风格强度")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)

                Slider(
                    value: Binding(
                        get: { appState.smartEnhanceIntensity },
                        set: { appState.updateSmartEnhanceIntensity($0) }
                    ),
                    in: 0.0...1.0
                )
                .tint(DevelopTheme.accent)
                .frame(width: 170)
                .disabled(appState.isAnalyzingSmartEnhance || selectedRecommendation == nil)

                Text("\(Int((appState.smartEnhanceIntensity * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .frame(width: 34, alignment: .trailing)
            }

            Spacer()

            Button("取消") {
                appState.cancelSmartEnhance()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)

            Button {
                appState.commitSmartEnhance()
            } label: {
                Text(selectedRecommendation.map { "应用「\($0.name)」" } ?? "应用")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(DevelopTheme.accent)
            .controlSize(.small)
            .disabled(appState.isAnalyzingSmartEnhance || selectedRecommendation == nil)
            .keyboardShortcut(.defaultAction)
        }
    }
}

private struct SmartStyleCardView: View {
    let recommendation: SmartStyleRecommendation
    let thumbnail: CGImage?
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.45))

                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1.0, orientation: .up)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Text("\(recommendation.matchScore)%")
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(isSelected ? DevelopTheme.accentForeground : .white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(isSelected ? DevelopTheme.accent : Color.black.opacity(0.65))
                        .clipShape(Capsule())
                        .padding(5)
                }
                .frame(height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(recommendation.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }

                    Text(recommendation.reasonBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(isSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? DevelopTheme.accent.opacity(0.16)
                            : (isHovered ? DevelopTheme.surfaceSlate.opacity(0.85) : DevelopTheme.surfaceSlate.opacity(0.45))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected ? DevelopTheme.accent : Color.white.opacity(isHovered ? 0.22 : 0.08),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
