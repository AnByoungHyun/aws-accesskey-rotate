import SwiftUI

struct ProfileCard: View {
    let p: ProfileStatus
    var body: some View {
        Card(title: "프로파일", symbol: "person.crop.square", fill: true) {
            VStack(alignment: .leading, spacing: 7) {
                InfoRow(name: "계정") { Text(p.account ?? "-").textSelection(.enabled) }
                InfoRow(name: "IAM 사용자") { Text(p.account == nil ? "-" : (p.user ?? "-")) }
                InfoRow(name: "기본 리전") {
                    if let r = p.region {
                        Text(r) + Text(ProfileForm.regions.first { $0.0 == r }.map { " \($0.1)" } ?? "")
                            .font(.caption).foregroundColor(.secondary)
                    } else {
                        Text("기본값").foregroundStyle(.secondary)
                    }
                }
                InfoRow(name: "출력 형식") { Text(p.output ?? "기본값").foregroundStyle(p.output == nil ? .secondary : .primary) }
                if let refs = p.referenced_by, !refs.isEmpty {
                    InfoRow(name: "참조") {
                        Text("프로파일 \(refs.count)개").foregroundStyle(.orange)
                            .help("source_profile로 이 프로파일을 쓰는 프로파일: " + refs.prefix(10).joined(separator: ", ")
                                  + (refs.count > 10 ? " 외 \(refs.count - 10)개" : ""))
                    }
                }
            }
            .lineLimit(1)
        }
    }
}

struct KeyCard: View {
    let p: ProfileStatus
    var body: some View {
        Card(title: "현재 키", symbol: "key.horizontal", fill: true) {
            HStack(alignment: .center, spacing: 14) {
                AgeRing(age: p.age_days, period: p.period_days)
                VStack(alignment: .leading, spacing: 7) {
                    InfoRow(name: "키 ID", width: 62) { Text(p.key_id ?? "-").font(.callout.monospaced()) }
                    InfoRow(name: "상태", width: 62) {
                        if let st = p.key_status { Badge(text: st, color: st == "Active" ? .green : .orange) } else { Text("-") }
                    }
                    InfoRow(name: "만든 날", width: 62) { Text(p.createdDate.map(Fmt.date.string) ?? "-") }
                    InfoRow(name: "교체 예정", width: 62) {
                        if p.isDue {
                            Text("주기 \(p.period_days)일을 넘음").foregroundStyle(.red)
                        } else {
                            Text(p.dueDate.map(Fmt.dateTime.string) ?? "-")
                        }
                    }
                }
                .lineLimit(1)
            }
        }
    }
}

/// One row: auto rotation | period | daily check time (rotation-app 3). Two rows when the window is narrow.
struct SettingsCard: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    var body: some View {
        Card(title: "교체 설정", symbol: "slider.horizontal.3") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    auto
                    Divider().frame(height: 22)
                    period
                    Divider().frame(height: 22)
                    time
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        auto
                        Divider().frame(height: 22)
                        period
                    }
                    time
                }
            }
            .font(.callout)
            .disabled(model.busy)
        }
    }
    var auto: some View {
        HStack(spacing: 8) {
            Text("자동 교체").foregroundStyle(.secondary).fixedSize()
            Toggle("자동 교체", isOn: Binding(get: { p.auto }, set: { on in Task { await model.configure(p.profile, auto: on) } }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
    var period: some View {
        HStack(spacing: 8) {
            Text("교체 주기").foregroundStyle(.secondary).fixedSize()
            Picker("교체 주기", selection: Binding(get: { p.period_days },
                                               set: { d in Task { await model.configure(p.profile, period: d) } })) {
                ForEach(Config.periods, id: \.self) { Text("\($0)일").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }
    var time: some View {
        HStack(spacing: 8) {
            Text("확인 시간(매일)").foregroundStyle(.secondary).fixedSize()
            Picker("확인 시간", selection: Binding(get: { model.checkTime },
                                               set: { t in Task { await model.setCheckTime(t) } })) {
                ForEach(Config.checkTimes, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}
