import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

/// Shared Library filter & sort toolbar used by both Photo `LibraryView` and Video `VideoLibraryView`.
/// Layout: `[ Date | Imported ] [ ↑ ]  |  Rating [ ≥ ] ☆☆☆☆☆ (Clear)  |  [ All | Available | Missing ]`
struct LibraryFilterBar: View {
    let sortOption: PhotoSortOption
    let sortDirection: SortDirection
    let onSelectSortOption: (PhotoSortOption) -> Void
    let onToggleSortDirection: () -> Void

    @Binding var minimumRating: Int
    @Binding var ratingComparisonMode: RatingComparisonMode
    @Binding var availabilityFilter: MediaAvailabilityFilter
    @Binding var thumbnailSize: Double

    let totalCount: Int
    let filteredCount: Int
    let selectedCount: Int
    let missingCount: Int
    let isRelinking: Bool
    let itemNounPlural: String
    let sizeIconSystemName: String
    let onDeleteSelected: () -> Void
    let onRelinkMissing: (() -> Void)?
    var onOpenSmartFilter: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                LibrarySegmentedControl(
                    options: PhotoSortOption.allCases,
                    selection: sortOption,
                    title: \.displayName,
                    onSelect: onSelectSortOption
                )

                CompactToolbarToggleButton(helpText: sortDirection.displayName) {
                    onToggleSortDirection()
                } label: {
                    Image(systemName: sortDirection.symbolName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.85))
                }
            }
            .fixedSize()

            toolbarDivider

            HStack(spacing: 4) {
                Text("Rating")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))

                CompactToolbarToggleButton(helpText: ratingComparisonMode.tooltip) {
                    ratingComparisonMode.toggle()
                } label: {
                    Text(ratingComparisonMode.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.85))
                }

                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            minimumRating = (minimumRating == star) ? 0 : star
                        } label: {
                            Image(systemName: star <= minimumRating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundColor(star <= minimumRating ? .yellow : Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if minimumRating > 0 {
                    Button("Clear") {
                        minimumRating = 0
                    }
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.65))
                    .buttonStyle(.plain)
                }
            }
            .fixedSize()

            toolbarDivider

            LibrarySegmentedControl(
                options: MediaAvailabilityFilter.allCases,
                selection: availabilityFilter,
                title: \.displayName,
                onSelect: { availabilityFilter = $0 }
            )
            .fixedSize()

            Spacer(minLength: 8)

            if missingCount > 0, let onRelinkMissing {
                Button(action: onRelinkMissing) {
                    if isRelinking {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Relinking…")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Color.orange)
                        .clipShape(Capsule())
                    } else {
                        Label("\(missingCount) Missing · Relink…", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(Color.orange)
                            .clipShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(isRelinking)
                .fixedSize()
                .help("Batch Relink Missing \(itemNounPlural)")
            }

            if totalCount > 0 {
                if let onOpenSmartFilter {
                    Button(action: onOpenSmartFilter) {
                        Label("智能选片", systemImage: "scope")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DevelopTheme.accentForeground)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(DevelopTheme.accent)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("打开智能选片：1:1 人脸合焦检视、闭眼检测、路人忽略与人物注册")
                }

                Text("\(filteredCount) of \(totalCount) shown · \(selectedCount) selected")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.58))
                    .lineLimit(1)
                    .fixedSize()

                toolbarDivider

                Button(action: onDeleteSelected) {
                    Label("Delete", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(selectedCount == 0 ? Color(white: 0.4) : Color(white: 0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(white: 0.20))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(selectedCount == 0)
                .fixedSize()
                .help("Delete Selected \(itemNounPlural) (Delete / Cmd+Delete)")
            }

            HStack(spacing: 6) {
                Image(systemName: sizeIconSystemName)
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.55))
                Slider(value: $thumbnailSize, in: LibraryThumbnailZoom.range)
                    .frame(width: 96)
                    .controlSize(.small)
                    .help("拖动滑块或在网格区域双指捏合缩放缩略图大小")
                Image(systemName: sizeIconSystemName)
                    .font(.system(size: 14))
                    .foregroundColor(Color(white: 0.55))
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(DevelopTheme.panelBackground)
    }

    private var toolbarDivider: some View {
        Divider()
            .frame(height: 16)
            .background(DevelopTheme.surfaceSlate)
    }
}

/// Shared thumbnail sizing bounds and presets for Photo and Video Media Bins.
enum LibraryThumbnailZoom {
    static let minSize: Double = 80
    static let maxSize: Double = 460
    static let range: ClosedRange<Double> = minSize...maxSize
    static let compactPreset: Double = 160
    static let detailPreset: Double = 340

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 180 }
        return max(minSize, min(maxSize, value))
    }
}

/// Non-hit-testing AppKit local event monitor that adds smooth trackpad two-finger
/// pinch-to-zoom (`.magnify`) and two-finger double-tap (`.smartMagnify`) to the
/// Library grid without blocking clicks, context menus, hover scrub, or scrolling.
struct LibraryPinchZoomMonitor: NSViewRepresentable {
    @Binding var thumbnailSize: Double
    var isEnabled: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator(thumbnailSize: $thumbnailSize, isEnabled: isEnabled)
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughPinchHostView()
        context.coordinator.hostView = view
        context.coordinator.installMonitorIfNeeded()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.thumbnailSize = $thumbnailSize
        context.coordinator.isEnabled = isEnabled
        context.coordinator.installMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    private final class PassthroughPinchHostView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        var thumbnailSize: Binding<Double>
        var isEnabled: Bool
        weak var hostView: NSView?

        private var monitor: Any?
        private var isPinching = false
        private var workingSize: Double = 180

        init(thumbnailSize: Binding<Double>, isEnabled: Bool) {
            self.thumbnailSize = thumbnailSize
            self.isEnabled = isEnabled
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] event in
                guard let self else { return event }
                return self.handleEvent(event)
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            isPinching = false
        }

        private func handleEvent(_ event: NSEvent) -> NSEvent? {
            guard isEnabled,
                  let host = hostView,
                  let window = host.window,
                  event.window === window else {
                return event
            }

            if let responder = window.firstResponder, responder is NSText {
                return event
            }

            let localPoint = host.convert(event.locationInWindow, from: nil)
            guard host.bounds.contains(localPoint) else {
                return event
            }

            switch event.type {
            case .magnify:
                if event.phase == .began || !isPinching {
                    isPinching = true
                    workingSize = LibraryThumbnailZoom.clamped(thumbnailSize.wrappedValue)
                }

                let factor = max(0.5, min(1.5, 1.0 + Double(event.magnification) * 1.15))
                workingSize = LibraryThumbnailZoom.clamped(workingSize * factor)

                let ended = event.phase == .ended || event.phase == .cancelled
                if ended || abs(workingSize - thumbnailSize.wrappedValue) >= 1.0 {
                    thumbnailSize.wrappedValue = workingSize
                }
                if ended {
                    isPinching = false
                }
                return nil

            case .smartMagnify:
                let current = thumbnailSize.wrappedValue
                let target = current < 250 ? LibraryThumbnailZoom.detailPreset : LibraryThumbnailZoom.compactPreset
                withAnimation(.easeInOut(duration: 0.18)) {
                    thumbnailSize.wrappedValue = target
                }
                return nil

            default:
                return event
            }
        }
    }
}

struct LibrarySegmentedControl<Option: Identifiable & Equatable>: View {
    let options: [Option]
    let selection: Option
    let title: KeyPath<Option, String>
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 2.5
    var fontSize: CGFloat = 11
    let onSelect: (Option) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = selection == option
                Button {
                    onSelect(option)
                } label: {
                    Text(option[keyPath: title])
                        .font(.system(size: fontSize, weight: active ? .semibold : .regular))
                        .foregroundColor(active ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .background(active ? DevelopTheme.accentSoft : Color.clear)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(DevelopTheme.canvasBackground)
        .cornerRadius(5)
    }
}

struct CompactToolbarToggleButton<Label: View>: View {
    let helpText: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 22, height: 22)
                .background(Color(white: isHovering ? 0.26 : 0.20))
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color(white: isHovering ? 0.36 : 0.28), lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
    }
}

/// Shared flag icon badge used on Photo and Video library cards.
struct MediaFlagBadgeView: View {
    let flag: PickFlag

    var body: some View {
        switch flag {
        case .pick:
            Image(systemName: "flag.fill")
                .font(.system(size: 10))
                .foregroundColor(.white)
                .padding(4)
                .background(Color.green.opacity(0.75))
                .cornerRadius(4)
        case .reject:
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .padding(4)
                .background(Color.red.opacity(0.8))
                .cornerRadius(4)
        case .none:
            Image(systemName: "flag")
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.75))
                .padding(4)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)
        }
    }
}

/// Shared 5-star interactive rating row used on Photo and Video library cards.
struct MediaStarRatingRow: View {
    let rating: Int
    let onSetRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    onSetRating(rating == star ? 0 : star)
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: 9))
                        .foregroundColor(star <= rating ? .yellow : Color(white: 0.42))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Shared empty-library and no-filter-matches views for Photo and Video modes.
struct MediaEmptyStateView: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let actionTitle: String
    let actionSystemImage: String?
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: systemImage)
                .font(.system(size: isProminent ? 46 : 34))
                .foregroundColor(Color(white: isProminent ? 0.4 : 0.45))
            Text(title)
                .font(.system(size: isProminent ? 16 : 14, weight: isProminent ? .semibold : .medium))
                .foregroundColor(Color(white: isProminent ? 0.85 : 0.78))
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.55))
            }
            if isProminent {
                Button(action: action) {
                    if let actionSystemImage {
                        Label(actionTitle, systemImage: actionSystemImage)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(DevelopTheme.accent)
                            .foregroundColor(DevelopTheme.accentForeground)
                            .cornerRadius(6)
                    } else {
                        Text(actionTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(DevelopTheme.accent)
                            .foregroundColor(DevelopTheme.accentForeground)
                            .cornerRadius(6)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared right-click context menu body for Photo and Video library cards / strip cells.
struct MediaContextMenuContent<Item: CatalogMediaItem>: View {
    let item: Item
    let contextTargets: () -> [Item]
    let onLocateOriginal: (Item) -> Void
    let onRemoveFromLibrary: ([Item]) -> Void
    let onRequestMoveToTrash: ([Item]) -> Void

    var body: some View {
        let targets = contextTargets()
        let count = targets.count
        if item.isMissing {
            Button("Relink Media…") {
                onLocateOriginal(item)
            }
            Divider()
        }
        Button("Remove from Library\(count > 1 ? " (\(count))" : "")") {
            onRemoveFromLibrary(targets)
        }
        Button("Move to Trash…\(count > 1 ? " (\(count))" : "")", role: .destructive) {
            onRequestMoveToTrash(targets)
        }
        let onlineURLs = targets.filter { !$0.isMissing }.map(\.url)
        if !onlineURLs.isEmpty {
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(onlineURLs)
            }
        }
    }
}
