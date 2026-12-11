import SwiftUI

/// Daily check problems, only when there is one (rotation-app 15).
struct AlertStrip: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let alert = model.alert {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(text(alert)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: { act(alert) }) { Text(button(alert)) }.controlSize(.small)
            }
            .foregroundStyle(Color(red: 0.55, green: 0.11, blue: 0.09))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.12)))
        }
    }
    func text(_ a: SchedulerAlert) -> String {
        switch a {
        case .register(let out): return "자동 확인 등록을 바꾸지 못했습니다: \(out)"
        case .moved: return "자동 확인이 다른 위치의 스크립트를 실행합니다(앱을 옮겼거나 예전 설치가 남음)."
        case .missing: return "자동 확인이 설정과 다릅니다(등록 안 됨 또는 다른 시각)."
        case .failed(let code): return "마지막 자동 확인이 실패했습니다(종료 코드 \(code)). 실패한 프로파일의 최근 기록을 확인하세요."
        }
    }
    func button(_ a: SchedulerAlert) -> String {
        switch a {
        case .register: return "다시 시도"
        case .moved: return "이 앱으로 맞추기"
        case .missing: return "다시 등록"
        case .failed: return "최근 기록 보기"
        }
    }
    func act(_ a: SchedulerAlert) {
        if case .failed = a { model.tab = .log; return }
        Task { await model.syncScheduler() }
    }
}

struct ProblemBanner: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    var body: some View {
        if let problem = p.problem {
            let t = Problem.text(problem)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(t.title, systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.semibold))
                    if !t.advice.isEmpty { Text(t.advice).font(.callout) }
                    if let m = p.message { Text(m).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                Spacer(minLength: 8)
                if problem == "sts" {  // rotation-app 2.6
                    Button("삭제...") { model.sheet = .delete(p.profile) }.foregroundStyle(.red).disabled(!model.canChange)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.15)))
        }
    }
}
