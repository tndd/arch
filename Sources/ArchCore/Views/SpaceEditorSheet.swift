import SwiftUI

public struct SpaceEditorSheet: View {
    @Bindable public var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var selectedColor: SpaceThemeColor = .default
    @State private var isSidebarBlurEnabled: Bool = true
    @State private var sidebarBlurMaterial: SidebarBlurMaterial = .hudWindow
    @State private var sidebarThemeOpacity: Double = 0.60
    @State private var originalSnapshot: SpaceSnapshot?
    @State private var hasLoadedInitialState: Bool = false

    private struct SpaceSnapshot {
        let name: String
        let themeColor: SpaceThemeColor
        let isSidebarBlurEnabled: Bool
        let sidebarBlurMaterial: SidebarBlurMaterial
        let sidebarThemeOpacity: Double
    }

    public init(store: BrowserStore) {
        self.store = store
    }

    private var editingSpace: Space? {
        guard let id = store.editingSpaceID else { return nil }
        return store.spaces.first(where: { $0.id == id })
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editingSpace == nil ? "新しいスペース" : "スペースを編集")
                .font(.title3.bold())

            Text("各スペースは独立した WKWebsiteDataStore（Cookie・ログイン状態）を持ちます。")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("名前")
                    .font(.caption.weight(.semibold))
                TextField("例: 仕事、リサーチ、個人", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("カラー")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(selectedColor.localizedName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    ForEach(SpaceThemeColor.paletteOrder) { option in
                        let isSelected = selectedColor == option
                        Button {
                            selectedColor = option
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(option.accentColor(isDarkTheme: store.isSystemDarkMode))
                                    .frame(width: 26, height: 26)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                Color.primary.opacity(0.14),
                                                lineWidth: 0.75
                                            )
                                    )

                                if isSelected {
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.85), lineWidth: 2.2)
                                        .frame(width: 33, height: 33)
                                }
                            }
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(option.localizedName)
                        .accessibilityLabel(option.localizedName)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("サイドバーのぼかし")
                    .font(.caption.weight(.semibold))

                Toggle("macOS すりガラス（ぼかし）を有効にする", isOn: $isSidebarBlurEnabled)
                    .font(.callout)

                Picker("マテリアル（質感）", selection: $sidebarBlurMaterial) {
                    ForEach(SidebarBlurMaterial.allCases) { material in
                        Text(material.displayName).tag(material)
                    }
                }
                .disabled(!isSidebarBlurEnabled)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("テーマ色の濃さ")
                            .font(.callout)
                        Spacer()
                        Text("\(Int((sidebarThemeOpacity * 100).rounded()))%")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    AdjustmentButtons(value: $sidebarThemeOpacity, in: 0.0...1.0, step: 0.05)
                }
                .disabled(!isSidebarBlurEnabled)
            }

            HStack {
                Spacer()
                Button("キャンセル") {
                    restoreOriginalIfEditing()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingSpace == nil ? "スペースを作成" : "保存") {
                    if let existing = editingSpace {
                        store.updateSpace(
                            id: existing.id,
                            name: name,
                            themeColor: selectedColor,
                            isSidebarBlurEnabled: isSidebarBlurEnabled,
                            sidebarBlurMaterial: sidebarBlurMaterial,
                            sidebarThemeOpacity: sidebarThemeOpacity
                        )
                    } else {
                        store.createSpace(
                            name: name,
                            themeColor: selectedColor,
                            isSidebarBlurEnabled: isSidebarBlurEnabled,
                            sidebarBlurMaterial: sidebarBlurMaterial,
                            sidebarThemeOpacity: sidebarThemeOpacity
                        )
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if let existing = editingSpace {
                originalSnapshot = SpaceSnapshot(
                    name: existing.name,
                    themeColor: existing.themeColor,
                    isSidebarBlurEnabled: existing.isSidebarBlurEnabled,
                    sidebarBlurMaterial: existing.sidebarBlurMaterial,
                    sidebarThemeOpacity: existing.sidebarThemeOpacity
                )
                name = existing.name
                selectedColor = existing.themeColor
                isSidebarBlurEnabled = existing.isSidebarBlurEnabled
                sidebarBlurMaterial = existing.sidebarBlurMaterial
                sidebarThemeOpacity = existing.sidebarThemeOpacity
            } else {
                selectedColor = .default
            }
            hasLoadedInitialState = true
        }
        .onChange(of: selectedColor) { _, _ in
            applyLivePreviewIfEditing()
        }
        .onChange(of: isSidebarBlurEnabled) { _, _ in
            applyLivePreviewIfEditing()
        }
        .onChange(of: sidebarBlurMaterial) { _, _ in
            applyLivePreviewIfEditing()
        }
        .onChange(of: sidebarThemeOpacity) { _, _ in
            applyLivePreviewIfEditing()
        }
    }

    private func applyLivePreviewIfEditing() {
        guard hasLoadedInitialState, let existing = editingSpace else { return }
        store.updateSpace(
            id: existing.id,
            name: name,
            themeColor: selectedColor,
            isSidebarBlurEnabled: isSidebarBlurEnabled,
            sidebarBlurMaterial: sidebarBlurMaterial,
            sidebarThemeOpacity: sidebarThemeOpacity
        )
    }

    private func restoreOriginalIfEditing() {
        guard let existing = editingSpace, let snap = originalSnapshot else { return }
        store.updateSpace(
            id: existing.id,
            name: snap.name,
            themeColor: snap.themeColor,
            isSidebarBlurEnabled: snap.isSidebarBlurEnabled,
            sidebarBlurMaterial: snap.sidebarBlurMaterial,
            sidebarThemeOpacity: snap.sidebarThemeOpacity
        )
    }
}
