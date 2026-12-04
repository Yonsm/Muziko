#if os(macOS) || os(iOS)
import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

enum PlaylistDialogMode: Identifiable {
    case create
    case rename(PlaylistInfo)
    case delete(PlaylistInfo)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let pl): return "rename-\(pl.id)"
        case .delete(let pl): return "delete-\(pl.id)"
        }
    }
}

/// 统一风格的歌单操作对话框（新建 / 重命名 / 删除，与会员、设置、播放中对话框共用同一视觉规范）
struct PlaylistDialogSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let mode: PlaylistDialogMode
    let onClose: () -> Void
    let onCreated: (PlaylistInfo) -> Void
    let onDeleted: () -> Void

    @State private var nameInput: String
    @State private var isSubmitting: Bool = false
    @FocusState private var isNameFocused: Bool

    init(
        mode: PlaylistDialogMode,
        onClose: @escaping () -> Void,
        onCreated: @escaping (PlaylistInfo) -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.mode = mode
        self.onClose = onClose
        self.onCreated = onCreated
        self.onDeleted = onDeleted
        switch mode {
        case .create: _nameInput = State(initialValue: "")
        case .rename(let pl): _nameInput = State(initialValue: pl.name)
        case .delete: _nameInput = State(initialValue: "")
        }
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    private var titleText: String {
        switch mode {
        case .create: return tr("新建歌单", "New Playlist")
        case .rename: return tr("重命名歌单", "Rename Playlist")
        case .delete: return tr("删除歌单", "Delete Playlist")
        }
    }

    private var hintText: String {
        switch mode {
        case .create, .rename: return ""
        case .delete(let pl): return tr("确定删除歌单「\(pl.name)」？此操作不可撤销。", "Delete playlist \"\(pl.name)\"? This cannot be undone.")
        }
    }

    private var confirmLabel: String {
        switch mode {
        case .create: return tr("创建", "Create")
        case .rename: return tr("保存", "Save")
        case .delete: return tr("删除", "Delete")
        }
    }

    private var isDeleteMode: Bool {
        if case .delete = mode { return true }
        return false
    }

    private var canSubmit: Bool {
        if isSubmitting { return false }
        let trimmed = nameInput
        switch mode {
        case .delete: return true
        case .rename(let pl): return !trimmed.isEmpty && trimmed != pl.name
        case .create: return !trimmed.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MuzikoModalHeader(title: titleText, pal: pal, onClose: onClose)

            if !hintText.isEmpty {
                Text(hintText)
                    .font(.system(size: 13))
                    .foregroundStyle(pal.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isDeleteMode {
                TextField(mode.id == "create" ? tr("歌单名称", "Playlist name") : tr("新歌单名称", "New playlist name"), text: $nameInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .simultaneousGesture(TapGesture().onEnded { isNameFocused = true })
                    .focused($isNameFocused)
                    .onSubmit { submit() }
            }

            HStack(spacing: 8) {
                Spacer()
                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md, action: onClose)
                MuzikoBtn(confirmLabel, pal: pal, variant: isDeleteMode ? .danger : .primary, size: .md) { submit() }
                    .disabled(!canSubmit)
            }
            #if os(iOS)
            if horizontalSizeClass != .regular {
                Spacer(minLength: 0)
            }
            #endif
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        #if os(macOS)
        .muzikoSheetFrame(idealWidth: 420)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        #if os(iOS)
        .presentationDetents([.height(isDeleteMode ? 200 : 210)])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(!isDeleteMode)
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .task(id: mode.id) {
            guard !isDeleteMode && nameInput.isEmpty else { return }
            isNameFocused = true
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled && nameInput.isEmpty && !isNameFocused { isNameFocused = true }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        isSubmitting = true
        Task {
            switch mode {
            case .create:
                let name = nameInput
                if let created = await state.createPlaylist(name: name) {
                    onCreated(created)
                }
            case .rename(let pl):
                let next = nameInput
                await state.renamePlaylist(id: pl.id, name: next)
            case .delete(let pl):
                onDeleted()
                await state.deletePlaylist(pl)
            }
            isSubmitting = false
            onClose()
        }
    }
}
#endif
