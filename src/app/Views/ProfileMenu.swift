import SwiftUI

/// Items of the profile menu: right click, (⋯) and the menu bar (rotation-app 14).
struct ProfileMenuItems: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    var shortcuts = false
    var body: some View {
        Button("지금 교체...") { model.selected = p.profile; model.confirmRotate = p.profile }
            .disabled(!model.canRotate(p))
        Button("편집...") { model.selected = p.profile; model.sheet = .edit(p.profile) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("e") : nil)
            .disabled(!model.canChange)
        Divider()
        Button("프로파일 이름 복사") { model.copyName(p.profile) }
        Divider()
        Button("삭제...", role: .destructive) { model.selected = p.profile; model.sheet = .delete(p.profile) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .disabled(!model.canChange)
    }
}

/// The (⋯) button that opens the same menu.
struct MoreMenu: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    var body: some View {
        Menu { ProfileMenuItems(model: model, p: p) } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("프로파일 작업")
    }
}
