import AppKit
import SwiftUI

// Shown instead of the detail until this Mac has what the script needs (rotation-app 9).
struct SetupCard: View {
    @ObservedObject var model: AppModel
    let r: Readiness
    var body: some View {
        Card(title: "처음 설정", symbol: "wrench.and.screwdriver") {
            Text("이 앱은 Python 3과 AWS CLI로 교체 스크립트를 실행합니다. 아래에서 빠진 것을 설치한 뒤 [다시 확인]을 누르세요.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            item(ok: r.clt && r.python != nil, title: "Xcode Command Line Tools (Python 3 포함)",
                 found: r.python.map { "Python \($0)" },
                 howTo: r.clt ? "Python 3.9 이상이 필요합니다. Command Line Tools를 다시 설치하세요." :
                    "설치 창이 뜨면 [설치]를 누르세요. 몇 분 걸립니다.") {
                Button("설치 시작") { model.installCommandLineTools() }
            }
            item(ok: r.aws != nil, title: "AWS CLI v2", found: r.aws,
                 howTo: "안내 페이지에서 macOS용 설치 파일(pkg)을 받아 설치하세요.") {
                Button("설치 안내 열기") { NSWorkspace.shared.open(Config.awsInstallGuide) }
            }
            item(ok: r.credentials, title: "AWS 자격 증명 파일 (~/.aws/credentials)", found: r.credentials ? "있음" : nil,
                 howTo: "터미널에서 aws configure --profile <이름>으로 액세스 키를 넣으세요.") { EmptyView() }
            HStack {
                Spacer()
                Button {
                    Task { await model.refresh() }
                } label: { Label("다시 확인", systemImage: "arrow.clockwise") }
                .buttonStyle(.borderedProminent).disabled(model.loading)
            }
        }
    }

    func item<B: View>(ok: Bool, title: String, found: String?, howTo: String, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .red).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                if ok {
                    Text(found ?? "있음").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text(howTo).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    button().controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}
