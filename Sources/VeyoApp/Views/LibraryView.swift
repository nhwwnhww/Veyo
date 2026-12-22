import AppKit
import DevelopPanels
import EditEngine
import RawCore
import SwiftUI

struct LibraryView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            LibraryFilterBar(
                sortOption: appState.photoSortOption,
                sortDirection: appState.photoSortDirection,
                onSelectSortOption: { appState.selectPhotoSortOption($0) },
                onToggleSortDirection: { appState.togglePhotoSortDirection() },
                minimumRating: $appState.minimumRating,
                ratingComparisonMode: $appState.ratingComparisonMode,
                availabilityFilter: $appState.availabilityFilter,
                thumbnailSize: $appState.thumbnailSize,
                totalCount: appState.photos.count,
                filteredCount: appState.filteredPhotos.count,
                selectedCount: appState.selectedPhotoIDs.count,
                missingCount: appState.missingPhotoCount,
                isRelinking: appState.isRelinkingMissingMedia,
                itemNounPlural: "Photos",
                sizeIconSystemName: "photo",
                onDeleteSelected: { appState.requestDeleteSelectedPhotos() },
                onRelinkMissing: { appState.presentBatchRelinkPanel(forMode: .photo) },
                onOpenSmartFilter: { appState.openSmartFilterSheet() }
            )
            Divider().background(Color(white: 0.1))

            if appState.photos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "photo.on.rectangle.angled",
                    title: "No Photos Imported",
                    subtitle: "Import a folder or drag and drop Canon .CR3, RAW, JPEG, HEIC, or TIFF files here.",
                    actionTitle: "Import Folder or Photos…",
                    actionSystemImage: "folder.badge.plus",
                    isProminent: true,
                    action: { appState.importViaPanel() }
                )
            } else if appState.filteredPhotos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "line.3.horizontal.decrease.circle",
                    title: "No matching items",
                    subtitle: "Adjust availability or rating filters to view photos.",
                    actionTitle: "Reset Filters",
                    actionSystemImage: nil,
                    isProminent: false,
                    action: {
                        appState.resetPhotoFilters()
                    }
                )
            } else {
                gridContent
            }
        }
        .background(DevelopTheme.canvasBackground)
    }

    private var isPinchZoomEnabled: Bool {
        !appState.isExportSheetPresented
            && !appState.isDeleteConfirmationPresented
            && !appState.isWorkspaceSetupPresented
            && !appState.isSyncSheetPresented
            && !appState.isHandoffImportSheetPresented
            && !appState.isLANSyncSheetPresented
    }

    private var gridContent: some View {
        let cellSize = appState.thumbnailSize
        let spacing: CGFloat = cellSize < 120 ? 8 : 12
        let columns = [GridItem(.adaptive(minimum: cellSize, maximum: cellSize + 50), spacing: spacing)]
        let displayed = appState.filteredPhotos

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: spacing) {
                    ForEach(displayed) { photo in
                        LibraryThumbnailCell(
                            photo: photo,
                            cellSize: cellSize,
                            isSelected: appState.selectedPhotoIDs.contains(photo.id),
                            isActive: appState.activePhotoID == photo.id,
                            onSelect: { cmd, shift in
                                appState.selectPhoto(photo, commandDown: cmd, shiftDown: shift)
                            },
                            onDoubleClick: {
                                appState.openInDevelop(photo)
                            },
                            onSetRating: { rating in
                                appState.setRating(rating, for: photo)
                            },
                            contextTargets: {
                                appState.contextTargets(for: photo)
                            },
                            onRemoveFromLibrary: { targets in
                                appState.removePhotosFromLibrary(targets)
                            },
                            onRequestMoveToTrash: { targets in
                                appState.requestDeletePhotos(targets)
                            },
                            onLocateOriginal: { target in
                                appState.relocateMissingPhoto(target)
                            }
                        )
                        .id(photo.id)
                    }
                }
                .padding(cellSize < 120 ? 12 : 16)
            }
            .overlay(
                LibraryPinchZoomMonitor(
                    thumbnailSize: $appState.thumbnailSize,
                    isEnabled: isPinchZoomEnabled
                )
            )
            .onChange(of: appState.photoSortOption) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
            .onChange(of: appState.photoSortDirection) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
            .onChange(of: appState.ratingComparisonMode) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
            .onChange(of: appState.minimumRating) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
            .onChange(of: appState.availabilityFilter) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
            .onChange(of: appState.activePhotoID) { _, _ in
                scrollActivePhotoIntoView(proxy: proxy, in: appState.filteredPhotos)
            }
        }
    }

    private func scrollActivePhotoIntoView(proxy: ScrollViewProxy, in displayed: [PhotoItem]) {
        guard let activeID = appState.activePhotoID,
              displayed.contains(where: { $0.id == activeID }) else {
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(activeID, anchor: .center)
        }
    }
}

struct LibraryThumbnailCell: View {
    @ObservedObject var photo: PhotoItem
    let cellSize: Double
    let isSelected: Bool
    let isActive: Bool
    let onSelect: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let onSetRating: (Int) -> Void
    let contextTargets: () -> [PhotoItem]
    let onRemoveFromLibrary: ([PhotoItem]) -> Void
    let onRequestMoveToTrash: ([PhotoItem]) -> Void
    let onLocateOriginal: (PhotoItem) -> Void

    private var isCompact: Bool { cellSize < 125 }
    private var isUltraCompact: Bool { cellSize < 105 }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.18)

                if let cgImage = photo.thumbnail {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .padding(isCompact ? 3 : 6)
                        .opacity(photo.isMissing ? 0.55 : 1.0)
                } else if photo.isMissing {
                    VStack(spacing: 4) {
                        Image(systemName: "questionmark.folder")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Original Missing")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.7))
                    }
                } else if photo.loadError != nil {
                    VStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Decode Error")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.6))
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                // Top badges
                VStack {
                    HStack {
                        Spacer()

                        if photo.isMissing {
                            Button {
                                onLocateOriginal(photo)
                            } label: {
                                Label("Missing", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.orange)
                                    .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                            .help("Click to relink missing file (\(photo.url.path))")
                        }
                        if photo.isEdited {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.65))
                                .cornerRadius(4)
                        }
                        if let mode = photo.source?.mode, mode != .nativeRAW {
                            Text(mode == .embeddedPreview ? "PRV" : "IMG")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(.orange)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.7))
                                .cornerRadius(3)
                                .help(photo.source?.nativeDecodeFailureReason ?? (mode == .embeddedPreview ? "Embedded preview" : "Bitmap image"))
                        }
                    }
                    .padding(isCompact ? 4 : 6)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .clipped()

            // Bottom metadata + stars overlay
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(photo.filename)
                        .font(.system(size: isCompact ? 10 : 11, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 2)
                    if isUltraCompact {
                        if photo.rating > 0 {
                            HStack(spacing: 1) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8))
                                Text("\(photo.rating)")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundColor(.yellow)
                        }
                    } else {
                        MediaStarRatingRow(rating: photo.rating, onSetRating: onSetRating)
                    }
                }

                if !isCompact {
                    if let meta = photo.metadata {
                        Text(exifSummary(meta))
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.62))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("Loading metadata…")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.45))
                    }
                }
            }
            .padding(.horizontal, isCompact ? 5 : 8)
            .padding(.vertical, isCompact ? 4 : 6)
            .background(DevelopTheme.panelBackground)
        }
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    isActive ? DevelopTheme.accent : (isSelected ? DevelopTheme.labelSecondary.opacity(0.65) : DevelopTheme.surfaceSlate),
                    lineWidth: isActive ? 2.5 : (isSelected ? 1.5 : 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            onSelect(flags.contains(.command), flags.contains(.shift))
        }
        .contextMenu {
            MediaContextMenuContent(
                item: photo,
                contextTargets: contextTargets,
                onLocateOriginal: onLocateOriginal,
                onRemoveFromLibrary: onRemoveFromLibrary,
                onRequestMoveToTrash: onRequestMoveToTrash
            )
        }
    }

    private func exifSummary(_ meta: PhotoMetadata) -> String {
        var parts: [String] = []
        if let model = meta.cameraModel, !model.isEmpty {
            parts.append(model)
        }
        if let iso = meta.iso {
            parts.append("ISO \(iso)")
        }
        if let shutter = meta.shutterSpeedDescription {
            parts.append("\(shutter)s")
        }
        if let f = meta.fNumber {
            parts.append(String(format: "f/%.1f", f))
        }
        return parts.isEmpty ? "\(meta.pixelWidth)×\(meta.pixelHeight)" : parts.joined(separator: " · ")
    }
}
