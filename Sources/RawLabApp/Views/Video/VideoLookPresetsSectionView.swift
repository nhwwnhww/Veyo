import DevelopPanels
import EditEngine
import SwiftUI

/// Collapsible Look Presets library inside Video Develop `Color` mode.
/// Presets are stored as JSON files under `~/Library/Application Support/Moving/VideoPresets/`
/// and preserve each clip's Input/Output CST when applied.
struct VideoLookPresetsSectionView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    @State private var isAddingPreset = false
    @State private var newPresetName = ""
    @State private var renamingPresetID: UUID?
    @State private var renameDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Look Presets")
                    .font(DevelopTheme.sectionHeaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)

                Spacer()

                Button {
                    newPresetName = "Look \(workspace.lookPresets.filter { !$0.isBuiltIn }.count + 1)"
                    isAddingPreset = true
                } label: {
                    Label("Save Preset", systemImage: "plus")
                        .font(DevelopTheme.smallActionFont)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isAddingPreset {
                HStack(spacing: 5) {
                    TextField("Preset name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit {
                            commitSavePreset()
                        }

                    Button("Save") {
                        commitSavePreset()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Cancel") {
                        isAddingPreset = false
                    }
                    .controlSize(.small)
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 5)], spacing: 5) {
                ForEach(workspace.lookPresets) { preset in
                    if renamingPresetID == preset.id {
                        HStack(spacing: 4) {
                            TextField("Name", text: $renameDraft)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.mini)
                                .onSubmit {
                                    commitRename(preset.id)
                                }
                            Button {
                                commitRename(preset.id)
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(4)
                        .background(DevelopTheme.fieldBackground)
                        .cornerRadius(4)
                    } else {
                        Button {
                            workspace.applyLookPreset(preset)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: preset.isBuiltIn ? "sparkles" : "slider.horizontal.3")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(preset.isBuiltIn ? Color.orange : DevelopTheme.accent)
                                Text(preset.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(DevelopTheme.labelPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.fieldBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border, lineWidth: 1)
                            )
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Apply Look") {
                                workspace.applyLookPreset(preset)
                            }
                            if !preset.isBuiltIn {
                                Divider()
                                Button("Rename") {
                                    renameDraft = preset.name
                                    renamingPresetID = preset.id
                                }
                                Button("Delete Preset", role: .destructive) {
                                    workspace.deleteLookPreset(id: preset.id)
                                }
                            }
                        }
                        .help(preset.isBuiltIn ? "Built-in Look (preserves Input CST)" : "User Preset · Right-click to rename/delete")
                    }
                }
            }
        }
        .padding(12)
    }

    private func commitSavePreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        workspace.saveCurrentGradeAsPreset(name: trimmed)
        isAddingPreset = false
    }

    private func commitRename(_ id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingPresetID = nil
        guard !trimmed.isEmpty else { return }
        workspace.renameLookPreset(id: id, newName: trimmed)
    }
}
