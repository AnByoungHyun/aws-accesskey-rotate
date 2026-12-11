import AppKit
import SwiftUI

struct ProfileDetail: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProblemBanner(model: model, p: p)
            HStack(alignment: .top, spacing: 14) {
                ProfileCard(p: p).frame(minWidth: 240, maxWidth: .infinity)
                KeyCard(p: p).frame(minWidth: 330, maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
            SettingsCard(model: model, p: p)
            RotateLogCard(model: model, p: p)
        }
    }
}

struct DetailHeader: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 12) {
            AwsIcon(size: 44)  // also while loading and on the setup screen (the Dock icon stays the app icon)
            Text(model.ready ? (model.current?.profile ?? "AWS 액세스 키 교체") : "처음 설정").font(.title2.weight(.semibold))
            if let p = model.current, model.ready { MoreMenu(model: model, p: p) }
            Spacer()
            if model.loading { ProgressView().controlSize(.small) }
            Button {
                Task { await model.refresh() }
            } label: { Label("새로 고침", systemImage: "arrow.clockwise") }
            .disabled(model.loading || model.busy)
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                AlertStrip(model: model)
                DetailHeader(model: model)
                // AKR_HIDE_PREVIEW_LABEL=1: screenshots for the README without the preview label
                if let f = model.fakeList, ProcessInfo.processInfo.environment["AKR_HIDE_PREVIEW_LABEL"] != "1" {
                    Label("미리보기: \((f as NSString).lastPathComponent)", systemImage: "eye")
                        .font(.callout.weight(.medium)).foregroundStyle(.purple)
                }
                if let e = model.loadError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.15)))
                }
                if let m = model.message {
                    Label(m, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                }
                if let r = model.readiness, !r.ready {
                    SetupCard(model: model, r: r)
                    Spacer()
                } else if let p = model.current {
                    ProfileDetail(model: model, p: p)
                } else {
                    Spacer()
                    Text(model.loaded ? "왼쪽에서 프로파일을 고르세요" : "프로파일을 읽는 중입니다")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    Spacer()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 900, minHeight: 640)
        .task { await model.refresh() }
        .confirmationDialog(model.confirmRotate.map { "\($0)의 액세스 키를 지금 교체할까요?" } ?? "",
                            isPresented: Binding(get: { model.confirmRotate != nil }, set: { if !$0 { model.confirmRotate = nil } }),
                            presenting: model.confirmRotate) { name in
            Button("교체", role: .destructive) { model.rotate(name) }
            Button("취소", role: .cancel) {}
        } message: { name in
            let key = model.profiles.first { $0.profile == name }?.key_id ?? "-"
            Text("새 키를 만들고 옛 키(\(key))를 지웁니다. 이 키를 쓰는 다른 곳이 있으면 접속이 끊깁니다.")
        }
        .sheet(item: $model.sheet) { which in
            switch which {
            case .add: AddProfileSheet(model: model)
            case .edit(let name):
                if let p = model.profiles.first(where: { $0.profile == name }) { EditProfileSheet(model: model, p: p) }
            case .delete(let name):
                if let p = model.profiles.first(where: { $0.profile == name }) { DeleteProfileSheet(model: model, p: p) }
            }
        }
    }
}
