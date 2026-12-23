import AppKit
import DevelopPanels
import EditEngine
import os
import SwiftUI
import UniformTypeIdentifiers
import VideoEngine

/// Premiere Pro-style V1 / A1 dual-track timeline shared between Video Develop `Edit` and `Color`.
/// Supports drag-and-drop from Media Bin, in-track reordering, left/right edge trimming,
/// click/Shift/Cmd/marquee selection, linked A1 audio blocks, and zero-copy playhead scrubbing.
struct VideoTimelineView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    var onOpenMusicLibrary: (() -> Void)? = nil

    var body: some View {
        if let player = workspace.playerController {
            VideoTimelineContent(
                workspace: workspace,
                player: player,
                onOpenMusicLibrary: onOpenMusicLibrary
            )
        } else {
            VStack {
                Spacer()
                Text("Initializing Timeline…")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }
}

private struct VideoTimelineContent: View {
    private enum Layout {
        static let transportHeight: CGFloat = 32
        static let trackHeaderWidth: CGFloat = 76
        static let rulerHeight: CGFloat = 22
        static let textTrackHeight: CGFloat = 34
        static let minV1Height: CGFloat = 48
        static let minA1Height: CGFloat = 34
        static let extraAudioHeight: CGFloat = 38
        static let footerRowHeight: CGFloat = 24
        static let trackSpacing: CGFloat = 4
        static let buttonCornerRadius: CGFloat = 4
        static let trimHandleWidth: CGFloat = 8
        static let minZoomPPS: CGFloat = 8
        static let maxZoomPPS: CGFloat = 400
        static let defaultZoomPPS: CGFloat = 60
        static let minClipWidth: CGFloat = 26
        static let rulerCoordinateSpace = "prTimelineRulerSpace"
        static let tracksCoordinateSpace = "prTimelineTracksSpace"
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var player: VideoPlayerController
    let onOpenMusicLibrary: (() -> Void)?

    @State private var pixelsPerSecond: CGFloat = Layout.defaultZoomPPS
    @State private var lastViewportWidth: CGFloat = 600
    @State private var scrollRequestID: Int = 0
    @State private var requestedScrollX: CGFloat? = nil
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    @State private var isDropTargeted = false
    @State private var dropInsertIndex: Int?
    @State private var reorderDragClipID: UUID?
    @State private var reorderTargetIndex: Int?
    @State private var marqueeOrigin: CGPoint?
    @State private var marqueeCurrent: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            transportBar
            Divider().background(DevelopTheme.divider)
            dualTrackBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DevelopTheme.panelBackground)
        .sheet(isPresented: $workspace.isBeatSyncSheetPresented) {
            VideoBeatSyncSheetView(workspace: workspace)
        }
    }

    // MARK: - Top Transport Bar

    private var effectiveDuration: Double {
        max(workspace.timeline.totalDurationSeconds, player.durationSeconds)
    }

    private var displaySeconds: Double {
        let raw = isScrubbing ? scrubSeconds : player.currentTimeSeconds
        guard effectiveDuration > 0 else { return 0 }
        return min(max(raw, 0), effectiveDuration)
    }

    private var transportBar: some View {
        HStack(spacing: 12) {
            timecodeCluster
            Spacer(minLength: 8)
            transportButtons
            Spacer(minLength: 8)
            toolsAndAudioCluster
        }
        .padding(.horizontal, 12)
        .frame(height: Layout.transportHeight)
        .background(Color(white: 0.13))
    }

    private var timecodeCluster: some View {
        HStack(spacing: 6) {
            Text(VideoMetadataDisplay.smpteTimecode(
                seconds: displaySeconds,
                fps: player.nominalFrameRate
            ))
            .font(DevelopTheme.valueFont)
            .foregroundStyle(player.isPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)

            Text("/")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)

            Text(VideoMetadataDisplay.smpteTimecode(
                seconds: effectiveDuration,
                fps: player.nominalFrameRate
            ))
            .font(DevelopTheme.valueFont)
            .foregroundStyle(DevelopTheme.labelSecondary)

            if player.clipRange.inPoint != nil || player.clipRange.outPoint != nil {
                let inSec = player.clipRange.inPoint?.seconds ?? 0
                let outSec = player.clipRange.outPoint?.seconds ?? effectiveDuration
                let span = max(0, outSec - inSec)
                Text("IO \(VideoMetadataDisplay.smpteTimecode(seconds: span, fps: player.nominalFrameRate))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(DevelopTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(DevelopTheme.accent.opacity(0.16))
                    .cornerRadius(3)
            }
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 4) {
            transportIconButton(
                systemName: "backward.fill",
                isActive: player.playbackRate < 0,
                helpText: "Shuttle Reverse (J)"
            ) {
                player.handle(.shuttleReverse)
            }

            transportIconButton(
                systemName: "backward.frame.fill",
                isActive: false,
                helpText: "Step Back 1 Frame (Left Arrow)"
            ) {
                player.handle(.stepFrame(-1))
            }

            transportIconButton(
                systemName: "stop.fill",
                isActive: false,
                helpText: "Pause / Stop (K)"
            ) {
                player.handle(.pause)
            }

            Button {
                player.handle(.togglePlayPause)
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 22)
                    .background(player.isPlaying ? DevelopTheme.accent : Color(white: 0.28))
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Play / Pause (Space)")

            transportIconButton(
                systemName: "forward.frame.fill",
                isActive: false,
                helpText: "Step Forward 1 Frame (Right Arrow)"
            ) {
                player.handle(.stepFrame(1))
            }

            transportIconButton(
                systemName: "forward.fill",
                isActive: player.playbackRate > 1.0,
                helpText: "Shuttle Forward (L)"
            ) {
                player.handle(.shuttleForward)
            }

            if player.playbackRate != 0 && abs(player.playbackRate - 1.0) > 0.01 {
                Text(formattedRate(player.playbackRate))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
        }
    }

    private var toolsAndAudioCluster: some View {
        HStack(spacing: 5) {
            let hasIn = player.clipRange.inPoint != nil
            let hasOut = player.clipRange.outPoint != nil
            let hasAnyIO = hasIn || hasOut

            Button { player.handle(.markIn) } label: {
                Text("I")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(hasIn ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(hasIn ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Mark In Point (I)")

            Button { player.handle(.markOut) } label: {
                Text("O")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(hasOut ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(hasOut ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Mark Out Point (O)")

            Button { player.handle(.clearInOut) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hasAnyIO ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(width: 18, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(!hasAnyIO)
            .help("Clear In / Out (Option+X)")

            Button { player.handle(.toggleLoop) } label: {
                Image(systemName: "repeat")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(player.isLoopEnabled ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(player.isLoopEnabled ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Loop Range")

            Button {
                workspace.splitTimelineClipAtPlayhead()
            } label: {
                Image(systemName: "scissors")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(workspace.canSplitAtPlayhead ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(!workspace.canSplitAtPlayhead)
            .help("Split Clip at Playhead (⌘B)")

            Divider().frame(height: 14).background(DevelopTheme.border).padding(.horizontal, 2)

            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
            Slider(value: $pixelsPerSecond, in: Layout.minZoomPPS...Layout.maxZoomPPS)
                .frame(width: 64)
                .controlSize(.mini)
                .help("Timeline Zoom (支持触控板双指捏合 / Option+滚轮)")
            Button {
                fitTimelineToViewport()
            } label: {
                Text("适应")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("缩放时间轴以完整显示全片")

            Divider().frame(height: 14).background(DevelopTheme.border).padding(.horizontal, 2)

            Button {
                player.toggleMute()
            } label: {
                Image(systemName: player.isMuted || player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(player.isMuted ? .orange : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help(player.isMuted ? "Unmute Monitor" : "Mute Monitor")

            Slider(
                value: Binding(
                    get: { Double(player.volume) },
                    set: { player.setVolume(Float($0)) }
                ),
                in: 0...1
            )
            .frame(width: 52)
            .controlSize(.mini)
            .opacity(player.isMuted ? 0.45 : 1.0)

            let extraAudioIDs = Set(workspace.timeline.allExtraAudioClips.map(\.id))
            let hasDeletableText = workspace.selectedTextClipID != nil && !workspace.timeline.textTrack.isLocked
            let hasDeletableSelection = hasDeletableText ||
                workspace.selectedTransitionClipID != nil ||
                !workspace.selectedTimelineClipIDs.isEmpty ||
                !workspace.selectedAudioClipIDs.intersection(extraAudioIDs).isEmpty

            Button {
                workspace.toggleTimelineAudioMute()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: workspace.timeline.isAudioTrackMuted ? "speaker.slash.fill" : "speaker.wave.1.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(workspace.timeline.isAudioTrackMuted ? "原声已关" : "关原声")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(workspace.timeline.isAudioTrackMuted ? .black : DevelopTheme.labelPrimary)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(workspace.timeline.isAudioTrackMuted ? Color.orange : DevelopTheme.sectionHeaderBackground)
                .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help(workspace.timeline.isAudioTrackMuted ? "恢复视频原声 (A1)" : "一键关闭视频原声 (A1)")

            if let onOpenMusicLibrary {
                Button {
                    onOpenMusicLibrary()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("音乐库")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(DevelopTheme.accent.opacity(0.85))
                    .cornerRadius(Layout.buttonCornerRadius)
                }
                .buttonStyle(.plain)
                .help("打开本地音乐库与云端公共曲库")
            }

            let hasBGM = !workspace.timeline.allExtraAudioClips.isEmpty
            Button {
                workspace.openBeatSyncSheet()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "metronome")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("卡点")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(hasBGM ? .white : DevelopTheme.labelMuted)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(hasBGM ? Color.orange.opacity(0.88) : DevelopTheme.sectionHeaderBackground)
                .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help(hasBGM ? "端侧 Accelerate 节拍与高潮点智能卡点" : "请先添加 BGM 背景音乐以使用卡点")

            Button {
                workspace.toggleMuteSelectedAudioClips()
            } label: {
                Image(systemName: "speaker.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(workspace.canMuteSelectedAudio ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(!workspace.canMuteSelectedAudio)
            .help("Mute / Unmute Selected Audio (⌘M)")

            Button {
                workspace.removeSelectedTimelineClips()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundStyle(hasDeletableSelection ? DevelopTheme.labelSecondary : DevelopTheme.labelMuted)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(!hasDeletableSelection)
            .help("Remove Selected Clip(s) from Timeline")
        }
    }

    // MARK: - Multi-Track Body (T1 + V1 + A1 + A2+)

    private var dualTrackBody: some View {
        GeometryReader { bodyGeo in
            let extraTracks = workspace.timeline.extraAudioTracks
            let availableTracksHeight = max(
                Layout.minV1Height + Layout.minA1Height,
                bodyGeo.size.height - Layout.rulerHeight - Layout.textTrackHeight - Layout.footerRowHeight - Layout.trackSpacing * 4 - 6
            )
            let v1H: CGFloat = extraTracks.isEmpty
                ? max(Layout.minV1Height, floor(availableTracksHeight * 0.58))
                : 56
            let a1H: CGFloat = extraTracks.isEmpty
                ? max(Layout.minA1Height, floor(availableTracksHeight * 0.42))
                : 38
            let extraH = Layout.extraAudioHeight

            ScrollView(.vertical, showsIndicators: true) {
                HStack(alignment: .top, spacing: 0) {
                    trackHeadersColumn(
                        v1Height: v1H,
                        a1Height: a1H,
                        extraHeight: extraH,
                        extraTracks: extraTracks
                    )
                    Divider().background(DevelopTheme.divider)
                    scrollableTracksArea(
                        v1Height: v1H,
                        a1Height: a1H,
                        extraHeight: extraH,
                        extraTracks: extraTracks
                    )
                }
            }
        }
    }

    private func trackHeadersColumn(
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some View {
        VStack(spacing: Layout.trackSpacing) {
            Color(white: 0.12)
                .frame(height: Layout.rulerHeight)
                .overlay(
                    Text("TC")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelMuted)
                )

            VideoTextTrackHeaderView(
                trackState: workspace.timeline.textTrack,
                height: Layout.textTrackHeight,
                onToggleVisibility: { workspace.toggleTextTrackVisibility() },
                onToggleLock: { workspace.toggleTextTrackLock() }
            )

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.25, green: 0.56, blue: 0.96))
                    .frame(width: 3, height: 24)
                Text("V1")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: v1Height)
            .background(Color(white: 0.14))

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.18, green: 0.72, blue: 0.65))
                    .frame(width: 3, height: 18)
                Text("A1")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(workspace.timeline.isAudioTrackMuted ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                Spacer()
                Button {
                    workspace.toggleTimelineAudioMute()
                } label: {
                    Text("M")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(workspace.timeline.isAudioTrackMuted ? .black : DevelopTheme.labelSecondary)
                        .frame(width: 16, height: 16)
                        .background(workspace.timeline.isAudioTrackMuted ? Color.orange : Color(white: 0.22))
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("Mute A1 Audio Track")
            }
            .padding(.horizontal, 8)
            .frame(height: a1Height)
            .background(Color(white: 0.14))

            ForEach(extraTracks) { track in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(red: 0.32, green: 0.78, blue: 0.52))
                        .frame(width: 3, height: 18)
                    Text(track.name)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(track.isMuted ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        workspace.importAudioViaPanel(intoTrackID: track.id)
                    } label: {
                        Image(systemName: "music.note")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .frame(width: 15, height: 16)
                            .background(Color(white: 0.22))
                            .cornerRadius(3)
                    }
                    .buttonStyle(.plain)
                    .help("Import Audio / BGM to \(track.name)")

                    Button {
                        workspace.toggleAudioTrackMute(trackID: track.id)
                    } label: {
                        Text("M")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(track.isMuted ? .black : DevelopTheme.labelSecondary)
                            .frame(width: 16, height: 16)
                            .background(track.isMuted ? Color.orange : Color(white: 0.22))
                            .cornerRadius(3)
                    }
                    .buttonStyle(.plain)
                    .help("Mute \(track.name) Audio Track")
                }
                .padding(.horizontal, 6)
                .frame(height: extraHeight)
                .background(Color(white: 0.135))
            }

            HStack(spacing: 4) {
                Button {
                    workspace.addExtraAudioTrack()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .frame(width: 20, height: 18)
                        .background(Color(white: 0.20))
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("Add Audio Track (A2+)")

                Button {
                    if let onOpenMusicLibrary {
                        onOpenMusicLibrary()
                    } else {
                        workspace.importAudioViaPanel()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "waveform")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("BGM")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(Color(white: 0.18))
                    .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("打开音乐库或导入 BGM (.mp3 / .wav / .m4a / .aac)")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Layout.footerRowHeight)
            .background(Color(white: 0.115))
        }
        .frame(width: Layout.trackHeaderWidth)
        .background(Color(white: 0.11))
    }

    private func scrollableTracksArea(
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some View {
        GeometryReader { viewportGeo in
            let clips = workspace.timeline.v1Clips
            let contentWidth = max(
                viewportGeo.size.width,
                CGFloat(effectiveDuration) * pixelsPerSecond + 160
            )
            let playheadX = CGFloat(displaySeconds) * pixelsPerSecond
            let extraTracksTotalHeight = CGFloat(extraTracks.count) * (extraHeight + Layout.trackSpacing)
            let playheadHeight = Layout.rulerHeight + Layout.textTrackHeight + v1Height + a1Height + Layout.trackSpacing * 3 + extraTracksTotalHeight

            ScrollView(.horizontal, showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: Layout.trackSpacing) {
                        rulerStrip(contentWidth: contentWidth)
                        VideoTextTrackLaneView(
                            trackState: workspace.timeline.textTrack,
                            selectedClipID: workspace.selectedTextClipID,
                            pixelsPerSecond: pixelsPerSecond,
                            playheadSeconds: displaySeconds,
                            contentWidth: contentWidth,
                            height: Layout.textTrackHeight,
                            onSelect: { id in
                                if let id {
                                    workspace.selectTextClip(id: id)
                                } else {
                                    workspace.clearTimelineSelection()
                                }
                            },
                            onUpdateClip: { clip, commit in
                                workspace.updateTextClip(clip, commitUndo: commit)
                            },
                            onDeleteClip: { id in
                                workspace.deleteTextClip(id: id)
                            }
                        )
                        v1TrackStrip(
                            clips: clips,
                            contentWidth: contentWidth,
                            trackHeight: v1Height,
                            v1Height: v1Height,
                            a1Height: a1Height,
                            extraHeight: extraHeight,
                            extraTracks: extraTracks
                        )
                        a1TrackStrip(
                            clips: clips,
                            contentWidth: contentWidth,
                            trackHeight: a1Height,
                            v1Height: v1Height,
                            a1Height: a1Height,
                            extraHeight: extraHeight,
                            extraTracks: extraTracks
                        )
                        ForEach(extraTracks) { track in
                            extraAudioTrackStrip(
                                track: track,
                                clips: clips,
                                contentWidth: contentWidth,
                                trackHeight: extraHeight,
                                v1Height: v1Height,
                                a1Height: a1Height,
                                extraHeight: extraHeight,
                                extraTracks: extraTracks
                            )
                        }
                        Color(white: 0.095)
                            .frame(width: contentWidth, height: Layout.footerRowHeight)
                    }
                    .frame(width: contentWidth, alignment: .topLeading)

                    if let rect = marqueeRect {
                        Rectangle()
                            .fill(DevelopTheme.accent.opacity(0.18))
                            .overlay(
                                Rectangle()
                                    .stroke(DevelopTheme.accent, lineWidth: 1)
                            )
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                            .allowsHitTesting(false)
                    }

                    // Unified vertical playhead across Ruler + T1 + V1 + A1 + A2+
                    VStack(spacing: 0) {
                        TrianglePlayheadCap()
                            .fill(Color.orange)
                            .frame(width: 11, height: 9)
                        Rectangle()
                            .fill(Color.orange)
                            .frame(width: 1.5)
                    }
                    .frame(height: playheadHeight)
                    .offset(x: playheadX - 5.5)
                    .allowsHitTesting(false)
                }
                .coordinateSpace(name: Layout.tracksCoordinateSpace)
                .frame(width: contentWidth)
                .background(
                    TimelinePinchZoomBridge(
                        onMagnify: { delta, anchorX, vpW, scrollView in
                            handleTimelinePinchZoom(
                                delta: delta,
                                anchorXInViewport: anchorX,
                                viewportWidth: vpW,
                                scrollView: scrollView
                            )
                        },
                        scrollRequestID: scrollRequestID,
                        requestedScrollX: requestedScrollX
                    )
                )
            }
            .background(Color(white: 0.095))
            .onAppear {
                lastViewportWidth = viewportGeo.size.width
            }
            .onChange(of: viewportGeo.size.width) { _, newW in
                lastViewportWidth = newW
            }
            .onDrop(of: [.plainText, .fileURL], isTargeted: $isDropTargeted) { providers, location in
                handleDrop(providers: providers, dropX: location.x, clips: clips)
            }
        }
        .frame(height: Layout.rulerHeight + Layout.textTrackHeight + v1Height + a1Height + Layout.footerRowHeight + Layout.trackSpacing * 4 + CGFloat(extraTracks.count) * (extraHeight + Layout.trackSpacing))
    }

    private func handleTimelinePinchZoom(
        delta: Double,
        anchorXInViewport: CGFloat,
        viewportWidth: CGFloat,
        scrollView: NSScrollView?
    ) {
        let oldPPS = max(Layout.minZoomPPS, pixelsPerSecond)
        let factor = CGFloat(exp(delta * 1.15))
        let newPPS = min(Layout.maxZoomPPS, max(Layout.minZoomPPS, oldPPS * factor))
        guard abs(newPPS - oldPPS) > 0.01 else { return }

        let currentScrollX = scrollView?.contentView.bounds.origin.x ?? 0
        let anchorSeconds = Double(max(0, currentScrollX + anchorXInViewport) / oldPPS)

        pixelsPerSecond = newPPS

        if let scrollView {
            let newContentW = max(viewportWidth, CGFloat(effectiveDuration) * newPPS + 160)
            let maxScrollX = max(0, newContentW - viewportWidth)
            let desiredScrollX = min(max(CGFloat(anchorSeconds) * newPPS - anchorXInViewport, 0), maxScrollX)
            DispatchQueue.main.async {
                let y = scrollView.contentView.bounds.origin.y
                scrollView.contentView.scroll(to: NSPoint(x: desiredScrollX, y: y))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    private func fitTimelineToViewport() {
        let dur = max(0.5, effectiveDuration)
        let usableWidth = max(120, lastViewportWidth - 40)
        let targetPPS = min(Layout.maxZoomPPS, max(Layout.minZoomPPS, usableWidth / CGFloat(dur)))
        withAnimation(.easeOut(duration: 0.16)) {
            pixelsPerSecond = targetPPS
        }
        requestedScrollX = 0
        scrollRequestID += 1
    }

    private var marqueeRect: CGRect? {
        guard let origin = marqueeOrigin, let current = marqueeCurrent else { return nil }
        let x = min(origin.x, current.x)
        let y = min(origin.y, current.y)
        let w = abs(current.x - origin.x)
        let h = abs(current.y - origin.y)
        guard w > 3 || h > 3 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func rulerStrip(contentWidth: CGFloat) -> some View {
        let stepSeconds: Double = {
            if pixelsPerSecond >= 260 { return 0.25 }
            if pixelsPerSecond >= 140 { return 0.5 }
            if pixelsPerSecond >= 70 { return 1.0 }
            if pixelsPerSecond >= 32 { return 2.0 }
            if pixelsPerSecond >= 14 { return 5.0 }
            return 10.0
        }()
        let tickCount = max(1, Int(ceil(Double(contentWidth) / (Double(pixelsPerSecond) * stepSeconds))))

        return ZStack(alignment: .leading) {
            Color(white: 0.13)

            ForEach(0..<tickCount, id: \.self) { idx in
                let sec = Double(idx) * stepSeconds
                let x = CGFloat(sec) * pixelsPerSecond
                let isSubSecond = stepSeconds < 1.0 && abs(sec - sec.rounded()) > 0.01
                let labelText: String = {
                    if isSubSecond {
                        let frac = sec - floor(sec)
                        return String(format: ".%02d", Int((frac * 100).rounded()))
                    }
                    return VideoMetadataDisplay.shortDuration(sec)
                }()
                VStack(alignment: .leading, spacing: 1) {
                    Text(labelText)
                        .font(.system(size: isSubSecond ? 7.5 : 8.5, design: .monospaced))
                        .foregroundStyle(isSubSecond ? DevelopTheme.labelMuted.opacity(0.65) : DevelopTheme.labelMuted)
                        .offset(x: 3)
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Color.white.opacity(0.24))
                        .frame(width: 1, height: 6)
                }
                .offset(x: x)
            }
        }
        .frame(width: contentWidth, height: Layout.rulerHeight, alignment: .leading)
        .coordinateSpace(name: Layout.rulerCoordinateSpace)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.rulerCoordinateSpace))
                .onChanged { value in
                    let sec = max(0, min(effectiveDuration, Double(value.location.x / pixelsPerSecond)))
                    isScrubbing = true
                    scrubSeconds = sec
                    player.seek(toSeconds: sec, exact: false)
                }
                .onEnded { value in
                    let sec = max(0, min(effectiveDuration, Double(value.location.x / pixelsPerSecond)))
                    scrubSeconds = sec
                    isScrubbing = false
                    player.seek(toSeconds: sec, exact: true)
                }
        )
    }

    private func v1TrackStrip(
        clips: [TimelineClip],
        contentWidth: CGFloat,
        trackHeight: CGFloat,
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some View {
        ZStack(alignment: .leading) {
            Color(white: 0.115)
                .contentShape(Rectangle())
                .onTapGesture {
                    workspace.clearTimelineSelection()
                }
                .gesture(
                    marqueeDragGesture(
                        clips: clips,
                        v1Height: v1Height,
                        a1Height: a1Height,
                        extraHeight: extraHeight,
                        extraTracks: extraTracks
                    )
                )

            if clips.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 11))
                    Text("Drag clips from Media Bin or double-click to add to V1")
                        .font(DevelopTheme.labelFont)
                }
                .foregroundStyle(isDropTargeted ? DevelopTheme.accent : DevelopTheme.labelMuted)
                .padding(.horizontal, 16)
                .allowsHitTesting(false)
            }

            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                let x = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                let w = max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                let source = workspace.sourceVideo(for: clip)

                TimelineVideoClipView(
                    clip: clip,
                    source: source,
                    width: w,
                    height: trackHeight - 4,
                    isSelected: workspace.selectedTimelineClipIDs.contains(clip.id),
                    isPlayingClip: workspace.playingTimelineClipID == clip.id,
                    pixelsPerSecond: pixelsPerSecond,
                    onSelect: { cmd, shift in
                        workspace.selectTimelineClip(clip.id, commandDown: cmd, shiftDown: shift)
                    },
                    onTrim: { newStart, newEnd, commit in
                        workspace.trimTimelineClip(
                            id: clip.id,
                            trimStart: newStart,
                            trimEnd: newEnd,
                            commitComposition: commit
                        )
                    },
                    onReorderChanged: { translationX in
                        reorderDragClipID = clip.id
                        let centerX = x + w * 0.5 + translationX
                        reorderTargetIndex = insertionIndex(forX: centerX, clips: clips)
                    },
                    onReorderEnded: { translationX in
                        let centerX = x + w * 0.5 + translationX
                        let rawIdx = insertionIndex(forX: centerX, clips: clips)
                        let adjustedIdx = rawIdx > index ? rawIdx - 1 : rawIdx
                        reorderDragClipID = nil
                        reorderTargetIndex = nil
                        workspace.moveTimelineClip(id: clip.id, toIndex: adjustedIdx)
                    }
                )
                .contextMenu {
                    clipContextMenu(for: clip)
                }
                .offset(x: x)
            }

            if clips.count >= 2 {
                ForEach(0..<(clips.count - 1), id: \.self) { index in
                    let fromClip = clips[index]
                    let toClip = clips[index + 1]
                    let window = workspace.timeline.transitionWindow(afterClipAt: index)
                    let centerX: CGFloat = {
                        if let window {
                            return CGFloat((window.start + window.end) * 0.5) * pixelsPerSecond
                        }
                        return CGFloat(fromClip.timelineEndSeconds) * pixelsPerSecond
                    }()
                    let seamWidth: CGFloat = {
                        if let window {
                            return max(34, CGFloat(window.end - window.start) * pixelsPerSecond)
                        }
                        return 26
                    }()

                    TimelineSeamTransitionSlot(
                        fromClip: fromClip,
                        window: window,
                        width: seamWidth,
                        height: trackHeight - 4,
                        isSelected: workspace.selectedTransitionClipID == fromClip.id,
                        draggingEntry: workspace.draggingTransitionEntry,
                        onSelectTransition: {
                            workspace.selectTransition(forClipID: fromClip.id)
                        },
                        onDropTransition: { payload in
                            applyDroppedTransition(payload: payload, toClipID: fromClip.id)
                        },
                        onQuickApply: { effectID in
                            workspace.applyTransition(effectID: effectID, toClipID: fromClip.id, preferredSource: .builtIn)
                        },
                        onPreviewTransition: {
                            workspace.previewTransition(forClipID: fromClip.id)
                        },
                        onRemoveTransition: {
                            workspace.removeTransition(fromClipID: fromClip.id)
                        }
                    )
                    .id("seam-\(fromClip.id)-\(toClip.id)")
                    .offset(x: max(0, centerX - seamWidth * 0.5))
                    .zIndex(workspace.selectedTransitionClipID == fromClip.id ? 25 : 20)
                }
            }

            if let targetIdx = reorderTargetIndex ?? dropInsertIndex {
                let indicatorX = insertionX(forIndex: targetIdx, clips: clips)
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: trackHeight)
                    .offset(x: max(0, indicatorX - 1))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: contentWidth, height: trackHeight, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(isDropTargeted ? DevelopTheme.accent : Color.clear, lineWidth: 1.5)
        )
    }

    private func a1TrackStrip(
        clips: [TimelineClip],
        contentWidth: CGFloat,
        trackHeight: CGFloat,
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some View {
        let isTrackMuted = workspace.timeline.isAudioTrackMuted

        return ZStack(alignment: .leading) {
            Color(white: 0.105)
                .contentShape(Rectangle())
                .gesture(
                    marqueeDragGesture(
                        clips: clips,
                        v1Height: v1Height,
                        a1Height: a1Height,
                        extraHeight: extraHeight,
                        extraTracks: extraTracks
                    )
                )

            ForEach(clips) { clip in
                if clip.hasAudio {
                    let x = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                    let w = max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                    let isAudioIndependent = workspace.selectedAudioClipIDs.contains(clip.id)
                    let isVideoSelected = workspace.selectedTimelineClipIDs.contains(clip.id)
                    let isClipMuted = isTrackMuted || clip.isAudioMuted
                    let sourceName = workspace.sourceVideo(for: clip)?.filename ?? "Audio"

                    TimelineAudioClipView(
                        title: sourceName,
                        width: w,
                        height: trackHeight - 4,
                        isSelected: isAudioIndependent || isVideoSelected,
                        isAudioOnlySelected: isAudioIndependent && !isVideoSelected,
                        isMuted: isClipMuted
                    )
                    .offset(x: x)
                    .onTapGesture {
                        let flags = NSEvent.modifierFlags
                        if flags.contains(.option) {
                            workspace.selectA1AudioOnly(
                                clip.id,
                                shiftDown: flags.contains(.shift),
                                commandDown: flags.contains(.command)
                            )
                        } else {
                            workspace.selectTimelineClip(
                                clip.id,
                                commandDown: flags.contains(.command),
                                shiftDown: flags.contains(.shift)
                            )
                        }
                    }
                    .contextMenu {
                        audioContextMenu(forClipID: clip.id, isExtraAudio: false, isMuted: clip.isAudioMuted)
                    }
                }
            }
        }
        .frame(width: contentWidth, height: trackHeight, alignment: .leading)
    }

    private func extraAudioTrackStrip(
        track: TimelineTrack,
        clips: [TimelineClip],
        contentWidth: CGFloat,
        trackHeight: CGFloat,
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some View {
        ZStack(alignment: .leading) {
            Color(white: 0.095)
                .contentShape(Rectangle())
                .gesture(
                    marqueeDragGesture(
                        clips: clips,
                        v1Height: v1Height,
                        a1Height: a1Height,
                        extraHeight: extraHeight,
                        extraTracks: extraTracks
                    )
                )

            if track.audioClips.isEmpty {
                Text("Drop audio (.mp3 / .wav / .m4a / .aac) or BGM onto \(track.name)")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }

            ForEach(track.audioClips) { audioClip in
                let x = CGFloat(audioClip.startTime) * pixelsPerSecond
                let w = max(Layout.minClipWidth, CGFloat(audioClip.durationSeconds) * pixelsPerSecond)
                let peaks = workspace.audioWaveformPeaks[audioClip.sourcePath] ?? []

                TimelineIndependentAudioClipView(
                    clip: audioClip,
                    waveformPeaks: peaks,
                    width: w,
                    height: trackHeight - 4,
                    pixelsPerSecond: pixelsPerSecond,
                    isSelected: workspace.selectedAudioClipIDs.contains(audioClip.id),
                    isTrackMuted: track.isMuted,
                    onSelect: { cmd, shift in
                        workspace.selectExtraAudioClip(
                            audioClip.id,
                            onTrack: track.id,
                            shiftDown: shift,
                            commandDown: cmd
                        )
                    },
                    onMove: { newStart, commit in
                        workspace.moveAudioClip(
                            id: audioClip.id,
                            toTrackID: nil,
                            newStartTime: newStart,
                            commitUndo: commit
                        )
                    },
                    onTrim: { newTrimStart, newTrimEnd, newStartTime, commit in
                        workspace.trimAudioClip(
                            id: audioClip.id,
                            trimStart: newTrimStart,
                            trimEnd: newTrimEnd,
                            newStartTime: newStartTime,
                            commitComposition: commit
                        )
                    }
                )
                .contextMenu {
                    audioContextMenu(forClipID: audioClip.id, isExtraAudio: true, isMuted: audioClip.isMuted)
                }
                .offset(x: x)
            }
        }
        .frame(width: contentWidth, height: trackHeight, alignment: .leading)
        .onDrop(of: [.fileURL, .plainText], isTargeted: nil) { providers, location in
            handleExtraAudioTrackDrop(providers: providers, dropX: location.x, trackID: track.id)
        }
    }

    private func marqueeDragGesture(
        clips: [TimelineClip],
        v1Height: CGFloat,
        a1Height: CGFloat,
        extraHeight: CGFloat,
        extraTracks: [TimelineTrack]
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Layout.tracksCoordinateSpace))
            .onChanged { value in
                marqueeOrigin = value.startLocation
                marqueeCurrent = value.location
                let minX = min(value.startLocation.x, value.location.x)
                let maxX = max(value.startLocation.x, value.location.x)
                let minY = min(value.startLocation.y, value.location.y)
                let maxY = max(value.startLocation.y, value.location.y)

                let v1Y0 = Layout.rulerHeight + Layout.textTrackHeight + Layout.trackSpacing * 2
                let v1Y1 = v1Y0 + v1Height
                let a1Y0 = v1Y1 + Layout.trackSpacing
                let a1Y1 = a1Y0 + a1Height

                var matchedVideoIDs: Set<UUID> = []
                var matchedAudioIDs: Set<UUID> = []

                if maxY >= v1Y0 && minY <= v1Y1 {
                    for clip in clips {
                        let cx0 = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                        let cx1 = cx0 + max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                        if cx1 >= minX && cx0 <= maxX {
                            matchedVideoIDs.insert(clip.id)
                        }
                    }
                }

                if maxY >= a1Y0 && minY <= a1Y1 {
                    for clip in clips where clip.hasAudio {
                        let cx0 = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                        let cx1 = cx0 + max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                        if cx1 >= minX && cx0 <= maxX {
                            matchedAudioIDs.insert(clip.id)
                        }
                    }
                }

                var cursorY = a1Y1 + Layout.trackSpacing
                for track in extraTracks {
                    let ty0 = cursorY
                    let ty1 = ty0 + extraHeight
                    if maxY >= ty0 && minY <= ty1 {
                        for audioClip in track.audioClips {
                            let cx0 = CGFloat(audioClip.startTime) * pixelsPerSecond
                            let cx1 = cx0 + max(Layout.minClipWidth, CGFloat(audioClip.durationSeconds) * pixelsPerSecond)
                            if cx1 >= minX && cx0 <= maxX {
                                matchedAudioIDs.insert(audioClip.id)
                            }
                        }
                    }
                    cursorY = ty1 + Layout.trackSpacing
                }

                workspace.selectByMarquee(videoClipIDs: matchedVideoIDs, audioClipIDs: matchedAudioIDs)
            }
            .onEnded { _ in
                marqueeOrigin = nil
                marqueeCurrent = nil
            }
    }

    // MARK: - Drop & Insertion Geometry

    private func insertionIndex(forX x: CGFloat, clips: [TimelineClip]) -> Int {
        for (idx, clip) in clips.enumerated() {
            let midX = (CGFloat(clip.timelineStartSeconds) + CGFloat(clip.durationSeconds) * 0.5) * pixelsPerSecond
            if x < midX {
                return idx
            }
        }
        return clips.count
    }

    private func insertionX(forIndex index: Int, clips: [TimelineClip]) -> CGFloat {
        guard !clips.isEmpty else { return 0 }
        if index <= 0 { return 0 }
        if index >= clips.count {
            return CGFloat(clips[clips.count - 1].timelineEndSeconds) * pixelsPerSecond
        }
        return CGFloat(clips[index].timelineStartSeconds) * pixelsPerSecond
    }

    private func handleDrop(providers: [NSItemProvider], dropX: CGFloat, clips: [TimelineClip]) -> Bool {
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            let dropSec = max(0, Double(dropX / max(pixelsPerSecond, 1)))
            loadDroppedFileURLs(from: providers) { urls in
                let audioURLs = urls.filter { VideoSupportedFormats.isSupportedAudio($0) }
                if !audioURLs.isEmpty {
                    workspace.importAudioFiles(audioURLs, intoTrackID: nil, atSeconds: dropSec)
                }
            }
            return true
        }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            return false
        }
        let targetIndex = insertionIndex(forX: dropX, clips: clips)
        provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let idString = item as? String else { return }
            let trimmed = idString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("veyo-text-preset:") {
                let presetID = String(trimmed.dropFirst("veyo-text-preset:".count))
                let dropSec = max(0, Double(dropX / max(pixelsPerSecond, 1)))
                Task { @MainActor in
                    if let preset = TextStylePreset.preset(id: presetID) {
                        workspace.addTextPreset(preset, at: dropSec)
                    }
                }
                return
            }
            if trimmed.hasPrefix("veyo-transition:") {
                Task { @MainActor in
                    guard clips.count >= 2 else { return }
                    var nearestIdx = 0
                    var bestDist = CGFloat.greatestFiniteMagnitude
                    for idx in 0..<(clips.count - 1) {
                        let seamX = CGFloat(clips[idx].timelineEndSeconds) * pixelsPerSecond
                        let dist = abs(dropX - seamX)
                        if dist < bestDist {
                            bestDist = dist
                            nearestIdx = idx
                        }
                    }
                    applyDroppedTransition(payload: trimmed, toClipID: clips[nearestIdx].id)
                }
                return
            }
            if trimmed.hasPrefix("veyo-clips:") {
                let rawList = String(trimmed.dropFirst("veyo-clips:".count))
                let uuids = rawList.split(separator: ",").compactMap {
                    UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                guard !uuids.isEmpty else { return }
                Task { @MainActor in
                    let videoByID = Dictionary(uniqueKeysWithValues: workspace.videos.map { ($0.id, $0) })
                    let matchedVideos = uuids.compactMap { videoByID[$0] }
                    if !matchedVideos.isEmpty {
                        workspace.appendVideosToTimeline(matchedVideos, at: targetIndex)
                    }
                }
                return
            }
            guard let uuid = UUID(uuidString: trimmed) else { return }
            Task { @MainActor in
                if let video = workspace.videos.first(where: { $0.id == uuid }) {
                    workspace.appendVideoToTimeline(video, at: targetIndex)
                }
            }
        }
        return true
    }

    private func applyDroppedTransition(payload: String, toClipID clipID: UUID) {
        workspace.draggingTransitionEntry = nil
        let prefix = "veyo-transition:"
        guard payload.hasPrefix(prefix) else { return }
        let remainder = String(payload.dropFirst(prefix.count))
        if remainder.hasPrefix("cloud:") {
            let effectID = String(remainder.dropFirst("cloud:".count))
            workspace.applyTransition(effectID: effectID, toClipID: clipID, preferredSource: .cloud)
        } else {
            workspace.applyTransition(effectID: remainder, toClipID: clipID)
        }
    }

    private func handleExtraAudioTrackDrop(
        providers: [NSItemProvider],
        dropX: CGFloat,
        trackID: UUID
    ) -> Bool {
        let dropSec = max(0, Double(dropX / max(pixelsPerSecond, 1)))
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            loadDroppedFileURLs(from: providers) { urls in
                let mediaURLs = urls.filter {
                    VideoSupportedFormats.isSupportedAudio($0) || VideoSupportedFormats.isSupportedVideo($0)
                }
                if !mediaURLs.isEmpty {
                    workspace.importAudioFiles(mediaURLs, intoTrackID: trackID, atSeconds: dropSec)
                }
            }
            return true
        }
        if let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) {
            provider.loadObject(ofClass: NSString.self) { item, _ in
                guard let idString = item as? String else { return }
                let trimmed = idString.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("veyo-clips:") {
                    let rawList = String(trimmed.dropFirst("veyo-clips:".count))
                    let uuids = rawList.split(separator: ",").compactMap {
                        UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    guard !uuids.isEmpty else { return }
                    Task { @MainActor in
                        let videoByID = Dictionary(uniqueKeysWithValues: workspace.videos.map { ($0.id, $0) })
                        var cursor = dropSec
                        for uuid in uuids {
                            if let video = videoByID[uuid] {
                                workspace.appendVideoAudioToExtraTrack(video, trackID: trackID, atSeconds: cursor)
                                if let dur = video.metadata?.durationSeconds, dur.isFinite, dur > 0 {
                                    cursor += dur
                                }
                            }
                        }
                    }
                    return
                }
                guard let uuid = UUID(uuidString: trimmed) else { return }
                Task { @MainActor in
                    if let video = workspace.videos.first(where: { $0.id == uuid }) {
                        workspace.appendVideoAudioToExtraTrack(video, trackID: trackID, atSeconds: dropSec)
                    }
                }
            }
            return true
        }
        return false
    }

    private func loadDroppedFileURLs(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor ([URL]) -> Void
    ) {
        let urlProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !urlProviders.isEmpty else { return }
        let collector = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let group = DispatchGroup()
        for provider in urlProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolved: URL?
                if let url = item as? URL {
                    resolved = url
                } else if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let str = item as? String {
                    resolved = URL(string: str)
                } else {
                    resolved = nil
                }
                if let resolved {
                    collector.withLock { $0.append(resolved.standardizedFileURL) }
                }
            }
        }
        group.notify(queue: .main) {
            let urls = collector.withLock { $0 }
            Task { @MainActor in
                completion(urls)
            }
        }
    }

    @ViewBuilder
    private func audioContextMenu(forClipID clipID: UUID, isExtraAudio: Bool, isMuted: Bool) -> some View {
        Button(isMuted ? "Unmute Audio Clip (⌘M)" : "Mute Audio Clip (⌘M)") {
            workspace.toggleMuteSelectedAudioClips(explicitClipID: clipID)
        }

        if isExtraAudio {
            Divider()
            Button("节拍卡点…") {
                workspace.openBeatSyncSheet(forAudioClipID: clipID)
            }
            Divider()
            Button("Split at Playhead (⌘B)") {
                workspace.splitTimelineClipAtPlayhead()
            }
            .disabled(!workspace.canSplitAtPlayhead)

            Button("Remove from Timeline") {
                let targets = workspace.selectedAudioClipIDs.contains(clipID)
                    ? workspace.selectedAudioClipIDs
                    : [clipID]
                workspace.removeAudioClips(targets)
            }
        }
    }

    private func transportIconButton(
        systemName: String,
        isActive: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isActive ? .white : DevelopTheme.labelPrimary)
                .frame(width: 24, height: 22)
                .background(isActive ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                .cornerRadius(Layout.buttonCornerRadius)
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    @ViewBuilder
    private func clipContextMenu(for clip: TimelineClip) -> some View {
        Button("Copy Grade") {
            workspace.copySelectedClipGrade(from: clip.id)
        }
        Button("Paste Grade") {
            workspace.pasteGradeToSelectedClips(targetClipID: clip.id)
        }
        .disabled(workspace.copiedGrade == nil)

        Divider()

        Button("Split at Playhead") {
            workspace.splitTimelineClipAtPlayhead()
        }
        .disabled(!workspace.canSplitAtPlayhead)

        Button("Remove from Timeline") {
            let targets = workspace.selectedTimelineClipIDs.contains(clip.id)
                ? workspace.selectedTimelineClipIDs
                : [clip.id]
            workspace.removeTimelineClips(targets)
        }
    }

    private func formattedRate(_ rate: Float) -> String {
        let intRate = Int(rate.rounded())
        if abs(Float(intRate) - rate) < 0.05 {
            return "\(intRate)x"
        }
        return String(format: "%.1fx", rate)
    }
}

// MARK: - V1 Seam Transition Hot Zone & Overlap Badge

private struct TimelineSeamTransitionSlot: View {
    let fromClip: TimelineClip
    let window: (start: Double, end: Double, transition: TimelineTransition)?
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let draggingEntry: CloudEffectCatalogEntry?
    let onSelectTransition: () -> Void
    let onDropTransition: (String) -> Void
    let onQuickApply: (String) -> Void
    let onPreviewTransition: () -> Void
    let onRemoveTransition: () -> Void

    @State private var isDropHovered = false
    @State private var isPointerHovered = false

    private var tooltipText: String {
        let name = draggingEntry?.name ?? "转场"
        let dur = draggingEntry.map { String(format: "%.2fs", $0.defaultDurationSec) } ?? "0.50s"
        if window != nil {
            return "释放替换为「\(name)」"
        }
        return "释放添加「\(name)」· \(dur)"
    }

    var body: some View {
        ZStack {
            if isDropHovered {
                RoundedRectangle(cornerRadius: 4)
                    .fill(DevelopTheme.accent.opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.accent, lineWidth: 2)
                    )
                    .shadow(color: DevelopTheme.accent.opacity(0.8), radius: 6)
                    .frame(width: max(width, 40), height: height)
            } else if let window {
                let trans = window.transition
                HStack(spacing: 3) {
                    Image(systemName: BuiltInTransitionsLibrary.symbolName(for: trans.effectID))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                    if width >= 58 {
                        Text(trans.name)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 4)
                .frame(width: width, height: max(18, height - 4))
                .background(DevelopTheme.accent.opacity(isSelected ? 0.62 : (isPointerHovered ? 0.46 : 0.34)))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isSelected ? Color.white : DevelopTheme.accent, lineWidth: isSelected ? 1.8 : 1.0)
                )
                .cornerRadius(4)
                .contentShape(Rectangle())
                .onTapGesture {
                    onSelectTransition()
                }
                .contextMenu {
                    Menu("更换转场") {
                        ForEach(BuiltInTransitionsLibrary.entries) { entry in
                            Button {
                                onQuickApply(entry.id)
                            } label: {
                                Label(entry.name, systemImage: BuiltInTransitionsLibrary.symbolName(for: entry.id))
                            }
                        }
                    }
                    Button("从转场前 1 秒播放") {
                        onPreviewTransition()
                    }
                    Divider()
                    Button("删除转场", role: .destructive) {
                        onRemoveTransition()
                    }
                }
                .help("\(trans.name) · \(String(format: "%.2fs", window.end - window.start))（单击调整参数，Delete 删除）")
            } else {
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())

                if isPointerHovered {
                    Menu {
                        Button {
                            onQuickApply("cross_dissolve")
                        } label: {
                            Label("快速添加：胶片柔和叠化", systemImage: "circle.lefthalf.filled")
                        }
                        Divider()
                        ForEach(BuiltInTransitionsLibrary.entries) { entry in
                            Button {
                                onQuickApply(entry.id)
                            } label: {
                                Label(entry.name, systemImage: BuiltInTransitionsLibrary.symbolName(for: entry.id))
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(DevelopTheme.accent.opacity(0.9))
                            .clipShape(Circle())
                            .shadow(color: .black.opacity(0.45), radius: 2)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("点击添加转场")
                }
            }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .top) {
            if isDropHovered {
                Text(tooltipText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.90))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.accent, lineWidth: 1)
                    )
                    .cornerRadius(4)
                    .fixedSize()
                    .offset(y: -26)
                    .allowsHitTesting(false)
            }
        }
        .onHover { isPointerHovered = $0 }
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first(where: { $0.hasPrefix("veyo-transition:") }) else {
                return false
            }
            onDropTransition(payload)
            return true
        } isTargeted: { targeted in
            isDropHovered = targeted
        }
    }
}

// MARK: - V1 Clip Block (with Edge Trim Handles & Reorder Drag)

private struct TimelineVideoClipView: View {
    private enum Layout {
        static let trimHandleWidth: CGFloat = 8
        static let cornerRadius: CGFloat = 4
    }

    let clip: TimelineClip
    let source: VideoItem?
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isPlayingClip: Bool
    let pixelsPerSecond: CGFloat
    let onSelect: (Bool, Bool) -> Void
    let onTrim: (Double, Double, Bool) -> Void
    let onReorderChanged: (CGFloat) -> Void
    let onReorderEnded: (CGFloat) -> Void

    @State private var trimAnchorStart: Double?
    @State private var trimAnchorEnd: Double?
    @State private var bodyDragOffsetX: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 6) {
                if let thumb = source?.thumbnail, width >= 72 {
                    Image(decorative: thumb, scale: 1.0, orientation: .up)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: min(44, width * 0.32), height: height - 6)
                        .clipped()
                        .cornerRadius(2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(source?.filename ?? "Clip")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if !clip.grade.isDefault {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                        }
                    }

                    Text(VideoMetadataDisplay.shortDuration(clip.durationSeconds))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.72))
                }

                Spacer(minLength: 2)
            }
            .padding(.horizontal, Layout.trimHandleWidth + 2)
            .frame(width: max(1, width - 2), height: height)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.34, blue: 0.56),
                        Color(red: 0.12, green: 0.25, blue: 0.42),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Layout.cornerRadius)
                    .strokeBorder(
                        isSelected ? Color.white : (isPlayingClip ? Color.orange : Color(red: 0.35, green: 0.62, blue: 0.94).opacity(0.6)),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .cornerRadius(Layout.cornerRadius)
            .contentShape(Rectangle())
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                onSelect(flags.contains(.command), flags.contains(.shift))
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        bodyDragOffsetX = value.translation.width
                        onReorderChanged(value.translation.width)
                    }
                    .onEnded { value in
                        bodyDragOffsetX = 0
                        onReorderEnded(value.translation.width)
                    }
            )

            // Left Edge Trim Handle
            trimHandle(isLeft: true)
                .offset(x: 0)

            // Right Edge Trim Handle
            trimHandle(isLeft: false)
                .offset(x: max(0, width - 2 - Layout.trimHandleWidth))
        }
        .frame(width: max(1, width - 2), height: height)
        .offset(x: bodyDragOffsetX * 0.25)
    }

    private func trimHandle(isLeft: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 2, height: height * 0.48)
            )
            .frame(width: Layout.trimHandleWidth, height: height)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if trimAnchorStart == nil || trimAnchorEnd == nil {
                            trimAnchorStart = clip.trimStartSeconds
                            trimAnchorEnd = clip.trimEndSeconds
                        }
                        let baseStart = trimAnchorStart ?? clip.trimStartSeconds
                        let baseEnd = trimAnchorEnd ?? clip.trimEndSeconds
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        if isLeft {
                            onTrim(baseStart + deltaSec, baseEnd, false)
                        } else {
                            onTrim(baseStart, baseEnd + deltaSec, false)
                        }
                    }
                    .onEnded { value in
                        let baseStart = trimAnchorStart ?? clip.trimStartSeconds
                        let baseEnd = trimAnchorEnd ?? clip.trimEndSeconds
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        trimAnchorStart = nil
                        trimAnchorEnd = nil
                        if isLeft {
                            onTrim(baseStart + deltaSec, baseEnd, true)
                        } else {
                            onTrim(baseStart, baseEnd + deltaSec, true)
                        }
                    }
            )
            .help(isLeft ? "Drag left edge to trim In" : "Drag right edge to trim Out")
    }
}

// MARK: - A1 Linked Audio Block

private struct TimelineAudioClipView: View {
    let title: String
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isAudioOnlySelected: Bool
    let isMuted: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 2) {
                let barCount = max(4, min(64, Int((width - 8) / 4)))
                ForEach(0..<barCount, id: \.self) { idx in
                    let hFrac = 0.25 + 0.55 * abs(sin(Double(idx) * 0.72 + 0.4))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            isMuted
                                ? Color.gray.opacity(0.32)
                                : Color(red: 0.35, green: 0.88, blue: 0.80).opacity(0.68)
                        )
                        .frame(width: 2, height: height * CGFloat(hFrac))
                }
            }
            .padding(.horizontal, 4)

            HStack(spacing: 4) {
                if isMuted {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.orange.opacity(0.9))
                }
                Text(title)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(isMuted ? 0.45 : 0.88))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
        }
        .frame(width: max(1, width - 2), height: height, alignment: .leading)
        .background(
            (isMuted ? Color(white: 0.22).opacity(0.55) : Color(red: 0.08, green: 0.34, blue: 0.32).opacity(0.9))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(
                    isAudioOnlySelected
                        ? Color.cyan
                        : (isSelected ? Color.white : Color(red: 0.18, green: 0.72, blue: 0.65).opacity(0.55)),
                    lineWidth: (isSelected || isAudioOnlySelected) ? 1.5 : 1
                )
        )
        .cornerRadius(3)
    }
}

// MARK: - A2+ Independent Audio / BGM Block

private struct TimelineIndependentAudioClipView: View {
    private enum Layout {
        static let trimHandleWidth: CGFloat = 8
        static let cornerRadius: CGFloat = 3
    }

    let clip: AudioClip
    let waveformPeaks: [Float]
    let width: CGFloat
    let height: CGFloat
    let pixelsPerSecond: CGFloat
    let isSelected: Bool
    let isTrackMuted: Bool
    let onSelect: (Bool, Bool) -> Void
    let onMove: (Double, Bool) -> Void
    let onTrim: (Double, Double, Double?, Bool) -> Void

    @State private var dragOriginStartTime: Double?
    @State private var trimAnchorStartTime: Double?
    @State private var trimAnchorTrimStart: Double?
    @State private var trimAnchorTrimEnd: Double?

    private var effectivelyMuted: Bool {
        isTrackMuted || clip.isMuted
    }

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 2) {
                let barCount = max(4, min(64, Int((width - 12) / 4)))
                ForEach(0..<barCount, id: \.self) { idx in
                    let hFrac: CGFloat = {
                        if !waveformPeaks.isEmpty {
                            let peakIdx = min(waveformPeaks.count - 1, idx * waveformPeaks.count / max(1, barCount))
                            return CGFloat(max(0.14, min(0.92, waveformPeaks[peakIdx])))
                        }
                        return CGFloat(0.22 + 0.58 * abs(sin(Double(idx) * 0.61 + 0.8)))
                    }()
                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            effectivelyMuted
                                ? Color.gray.opacity(0.30)
                                : Color(red: 0.45, green: 0.90, blue: 0.62).opacity(0.68)
                        )
                        .frame(width: 2, height: height * hFrac)
                }
            }
            .padding(.horizontal, Layout.trimHandleWidth)

            if let analysis = clip.beatAnalysis {
                audioBeatMarkersOverlay(analysis: analysis)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 4) {
                if effectivelyMuted {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.orange.opacity(0.9))
                }
                Text(clip.filename)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(effectivelyMuted ? 0.48 : 0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let bpm = clip.beatAnalysis?.bpm, width >= 110 {
                    Text("\(Int(bpm.rounded())) BPM")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.85))
                        .cornerRadius(3)
                }
                Spacer(minLength: 2)
                Text(VideoMetadataDisplay.shortDuration(clip.durationSeconds))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(effectivelyMuted ? 0.35 : 0.7))
            }
            .padding(.horizontal, Layout.trimHandleWidth + 2)
            .frame(width: max(1, width - 2), height: height)
            .contentShape(Rectangle())
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                onSelect(flags.contains(.command), flags.contains(.shift))
            }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        if dragOriginStartTime == nil {
                            dragOriginStartTime = clip.startTime
                        }
                        let baseStart = dragOriginStartTime ?? clip.startTime
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        onMove(max(0, baseStart + deltaSec), false)
                    }
                    .onEnded { value in
                        let baseStart = dragOriginStartTime ?? clip.startTime
                        dragOriginStartTime = nil
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        onMove(max(0, baseStart + deltaSec), true)
                    }
            )

            trimHandle(isLeft: true)
                .offset(x: 0)
            trimHandle(isLeft: false)
                .offset(x: max(0, width - 2 - Layout.trimHandleWidth))
        }
        .frame(width: max(1, width - 2), height: height, alignment: .leading)
        .background(
            effectivelyMuted
                ? Color(white: 0.22).opacity(0.55)
                : Color(red: 0.11, green: 0.38, blue: 0.24).opacity(0.92)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .strokeBorder(
                    isSelected ? Color.white : Color(red: 0.32, green: 0.78, blue: 0.52).opacity(0.65),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .cornerRadius(Layout.cornerRadius)
    }

    @ViewBuilder
    private func audioBeatMarkersOverlay(analysis: WorkspaceAudioBeatAnalysis) -> some View {
        let clipWidth = max(1, width - 2)
        ZStack(alignment: .topLeading) {
            ForEach(analysis.enabledMarkers) { marker in
                let localSec = marker.timeSeconds - clip.trimStart
                if localSec >= 0 && localSec <= clip.durationSeconds {
                    let x = CGFloat(localSec) * pixelsPerSecond
                    if x >= 4 && x <= clipWidth - 4 {
                        switch marker.kind {
                        case .peak:
                            VStack(spacing: 0) {
                                Image(systemName: "diamond.fill")
                                    .font(.system(size: 6.5))
                                    .foregroundStyle(.orange)
                                Rectangle()
                                    .fill(Color.orange.opacity(0.75))
                                    .frame(width: 1, height: max(4, height - 9))
                            }
                            .offset(x: x - 3.5, y: 1)
                        case .downbeat:
                            Capsule()
                                .fill(DevelopTheme.accent)
                                .frame(width: 2, height: 8)
                                .offset(x: x - 1, y: height - 9)
                        case .beat:
                            Circle()
                                .fill(Color.white.opacity(0.72))
                                .frame(width: 3, height: 3)
                                .offset(x: x - 1.5, y: height - 5)
                        }
                    }
                }
            }
        }
        .frame(width: clipWidth, height: height, alignment: .topLeading)
    }

    private func trimHandle(isLeft: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 2, height: height * 0.45)
            )
            .frame(width: Layout.trimHandleWidth, height: height)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if trimAnchorTrimStart == nil {
                            trimAnchorStartTime = clip.startTime
                            trimAnchorTrimStart = clip.trimStart
                            trimAnchorTrimEnd = clip.trimEnd
                        }
                        applyTrim(translationX: value.translation.width, isLeft: isLeft, commit: false)
                    }
                    .onEnded { value in
                        applyTrim(translationX: value.translation.width, isLeft: isLeft, commit: true)
                        trimAnchorStartTime = nil
                        trimAnchorTrimStart = nil
                        trimAnchorTrimEnd = nil
                    }
            )
    }

    private func applyTrim(translationX: CGFloat, isLeft: Bool, commit: Bool) {
        let baseTimelineStart = trimAnchorStartTime ?? clip.startTime
        let baseTrimStart = trimAnchorTrimStart ?? clip.trimStart
        let baseTrimEnd = trimAnchorTrimEnd ?? clip.trimEnd
        let rawDelta = Double(translationX / max(pixelsPerSecond, 1))
        if isLeft {
            let maxDelta = baseTrimEnd - AudioClip.minimumDurationSeconds - baseTrimStart
            let minDelta = max(-baseTrimStart, -baseTimelineStart)
            let clampedDelta = min(max(rawDelta, minDelta), maxDelta)
            onTrim(
                baseTrimStart + clampedDelta,
                baseTrimEnd,
                baseTimelineStart + clampedDelta,
                commit
            )
        } else {
            onTrim(baseTrimStart, baseTrimEnd + rawDelta, nil, commit)
        }
    }
}

private struct TrianglePlayheadCap: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.height * 0.55))
        path.closeSubpath()
        return path
    }
}

// MARK: - Shared Native ScrollView Pinch-to-Zoom & Scroll-Sync Bridge (Edit & Color Timelines)

/// Placed inside a SwiftUI `ScrollView(.horizontal)` content view so macOS `NSScrollView`
/// natively handles two-finger horizontal trackpad scrolling with inertia & rubber-banding,
/// while trackpad pinch (`.magnify`) and `Option + scrollWheel` perform cursor-anchored zooming.
struct TimelinePinchZoomBridge: NSViewRepresentable {
    let onMagnify: (_ delta: Double, _ anchorXInViewport: CGFloat, _ viewportWidth: CGFloat, _ scrollView: NSScrollView?) -> Void
    var onScrollOffsetChanged: ((_ offsetX: CGFloat, _ viewportWidth: CGFloat) -> Void)? = nil
    var scrollRequestID: Int = 0
    var requestedScrollX: CGFloat? = nil

    func makeNSView(context: Context) -> TimelinePinchZoomHostView {
        let view = TimelinePinchZoomHostView()
        view.onMagnify = onMagnify
        view.onScrollOffsetChanged = onScrollOffsetChanged
        return view
    }

    func updateNSView(_ nsView: TimelinePinchZoomHostView, context: Context) {
        nsView.onMagnify = onMagnify
        nsView.onScrollOffsetChanged = onScrollOffsetChanged
        nsView.attachScrollObserverIfNeeded()
        nsView.applyScrollRequestIfNeeded(requestID: scrollRequestID, targetX: requestedScrollX)
    }
}

@MainActor
final class TimelinePinchZoomHostView: NSView {
    var onMagnify: ((_ delta: Double, _ anchorXInViewport: CGFloat, _ viewportWidth: CGFloat, _ scrollView: NSScrollView?) -> Void)?
    var onScrollOffsetChanged: ((_ offsetX: CGFloat, _ viewportWidth: CGFloat) -> Void)?

    private nonisolated(unsafe) var eventMonitor: Any?
    private nonisolated(unsafe) var boundsObserver: NSObjectProtocol?
    private weak var observedClipView: NSClipView?
    private weak var registeredExclusionView: NSView?
    private var lastHandledScrollRequestID: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Never block SwiftUI clicks, drags, or native ScrollView panning.
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installEventMonitorIfNeeded()
            attachScrollObserverIfNeeded()
            registerScrollExclusionIfNeeded()
        } else {
            teardownMonitors()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            teardownMonitors()
        }
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func resolvedScrollView() -> NSScrollView? {
        enclosingScrollView
    }

    private func registerScrollExclusionIfNeeded() {
        let target: NSView = resolvedScrollView() ?? self
        if registeredExclusionView === target { return }
        if let prev = registeredExclusionView {
            TrackpadScrubRouter.shared.unregisterScrollExclusion(prev)
        }
        registeredExclusionView = target
        TrackpadScrubRouter.shared.registerScrollExclusion(target)
    }

    func attachScrollObserverIfNeeded() {
        registerScrollExclusionIfNeeded()
        guard onScrollOffsetChanged != nil,
              let scrollView = resolvedScrollView() else {
            return
        }
        let clipView = scrollView.contentView
        if observedClipView === clipView, boundsObserver != nil {
            return
        }
        if let existing = boundsObserver {
            NotificationCenter.default.removeObserver(existing)
            boundsObserver = nil
        }
        clipView.postsBoundsChangedNotifications = true
        observedClipView = clipView
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self, weak clipView] _ in
            MainActor.assumeIsolated {
                guard let self, let clipView else { return }
                self.onScrollOffsetChanged?(clipView.bounds.origin.x, max(1, clipView.bounds.width))
            }
        }
    }

    func applyScrollRequestIfNeeded(requestID: Int, targetX: CGFloat?) {
        guard requestID != lastHandledScrollRequestID, let targetX else { return }
        lastHandledScrollRequestID = requestID
        guard let scrollView = resolvedScrollView() else { return }
        DispatchQueue.main.async { [weak scrollView] in
            guard let scrollView else { return }
            let docWidth = scrollView.documentView?.bounds.width ?? 0
            let vpWidth = scrollView.contentView.bounds.width
            let maxScrollX = max(0, docWidth - vpWidth)
            let clampedX = min(max(targetX, 0), maxScrollX)
            let y = scrollView.contentView.bounds.origin.y
            scrollView.contentView.scroll(to: NSPoint(x: clampedX, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func installEventMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.handleLocalEvent(event)
            }
        }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard let window = self.window, event.window === window else {
            return event
        }
        let scrollView = resolvedScrollView()
        let hitView: NSView = scrollView ?? self
        let pointInHitView = hitView.convert(event.locationInWindow, from: nil)
        guard hitView.bounds.contains(pointInHitView) else {
            return event
        }

        let viewportWidth = max(1, scrollView?.contentView.bounds.width ?? hitView.bounds.width)
        let anchorX: CGFloat = {
            if let clipView = scrollView?.contentView {
                let ptInClip = clipView.convert(event.locationInWindow, from: nil)
                return min(max(ptInClip.x - clipView.bounds.origin.x, 0), viewportWidth)
            }
            return min(max(pointInHitView.x, 0), viewportWidth)
        }()

        switch event.type {
        case .magnify:
            let delta = Double(event.magnification)
            guard abs(delta) > 0.0001 else { return nil }
            onMagnify?(delta, anchorX, viewportWidth, scrollView)
            return nil

        case .scrollWheel:
            if event.modifierFlags.contains(.option) {
                let rawY = Double(event.scrollingDeltaY)
                guard abs(rawY) > 0.001 else { return nil }
                let delta = event.hasPreciseScrollingDeltas ? (rawY * 0.008) : (rawY * 0.06)
                onMagnify?(delta, anchorX, viewportWidth, scrollView)
                return nil
            }

            // Directly drive horizontal scrolling on the enclosing NSScrollView and consume
            // horizontal swipes so no slider scrub monitor (e.g. Gamma/Lift/Gain) can steal them.
            let rawX = event.scrollingDeltaX
            let rawY = event.scrollingDeltaY
            let isHorizontalIntent = abs(rawX) > 0.001 && abs(rawX) >= abs(rawY) * 0.85
            guard isHorizontalIntent else {
                return event
            }

            if let scrollView {
                let docWidth = scrollView.documentView?.bounds.width ?? 0
                let vpWidth = scrollView.contentView.bounds.width
                let maxScrollX = max(0, docWidth - vpWidth)
                if maxScrollX > 0.5 {
                    let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
                    let currentX = scrollView.contentView.bounds.origin.x
                    let nextX = min(max(currentX - rawX * scale, 0), maxScrollX)
                    let y = scrollView.contentView.bounds.origin.y
                    scrollView.contentView.scroll(to: NSPoint(x: nextX, y: y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    onScrollOffsetChanged?(nextX, max(1, vpWidth))
                }
            }
            return nil

        default:
            return event
        }
    }

    private func teardownMonitors() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
            boundsObserver = nil
        }
        if let prev = registeredExclusionView {
            TrackpadScrubRouter.shared.unregisterScrollExclusion(prev)
            registeredExclusionView = nil
        }
        observedClipView = nil
    }
}
