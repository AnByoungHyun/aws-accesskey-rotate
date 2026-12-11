import SwiftUI

// Sidebar: one row per key profile.
struct ProfileRow: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 9) {
            AwsIcon(size: 28)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(p.ageColor).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .offset(x: 3, y: 3).help(p.dotHelp)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.profile).font(.body.weight(.medium)).lineLimit(1)
                sub.font(.caption).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {  // the (⋯) takes the place of the period while hovered, so the name keeps its width
                MoreMenu(model: model, p: p)
            } else if p.auto {  // secondary style turns white on a selected row
                Label("\(p.period_days)일", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
    }
    /// rotation-app 1.4: rotating, problem, due, D-n, or the age.
    @ViewBuilder var sub: some View {
        if model.rotatingProfile == p.profile {
            Text("교체 중").foregroundStyle(.secondary)
        } else if let problem = p.problem {
            Text(Problem.text(problem).label).foregroundStyle(.secondary)
        } else if p.auto, p.isDue {
            Text("교체 대상").foregroundStyle(.red).fontWeight(.semibold)
        } else if p.auto, let days = p.daysToDue {
            Text(days <= 0 ? "D-day" : "D-\(days)").fontWeight(.semibold)
                .foregroundStyle(days <= 2 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
        } else {
            Text("\(p.age_days ?? 0)일 지남").foregroundStyle(.secondary)
        }
    }
}

struct Sidebar: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List(selection: $model.selected) {
            Section {
                ForEach(model.profiles) { p in
                    ProfileRow(model: model, p: p).tag(p.profile)
                        .contextMenu { ProfileMenuItems(model: model, p: p) }
                }
            } header: {
                HStack {
                    Text("키 프로파일")
                    Spacer()
                    Button { model.sheet = .add } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).help("새 프로파일 등록")
                        .disabled(!model.canChange)
                }
            }
        }
        .overlay {
            if let r = model.readiness, !r.ready {
                Text("처음 설정이 필요합니다").foregroundStyle(.secondary)
            } else if model.loaded && model.profiles.isEmpty {
                Text("액세스 키가 있는\n프로파일이 없습니다").multilineTextAlignment(.center).foregroundStyle(.secondary)
            } else if !model.loaded {
                ProgressView()
            }
        }
        .frame(width: 250)
    }
}
