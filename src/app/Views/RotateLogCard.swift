import AppKit
import SwiftUI

/// "지금 교체" and "최근 기록" as two tabs of one card (rotation-app 5, 7).
struct RotateLogCard: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var lines: [String] {
        Array(model.logLines.filter { $0.dropFirst(20).hasPrefix("[\(p.profile)] ") }.suffix(60))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                tabButton(.rotate) {
                    Text("지금 교체")
                    if model.rotatingProfile == p.profile && model.tab == .log { ProgressView().controlSize(.mini) }
                }
                tabButton(.log) {
                    Text("최근 기록")
                    Text("\(lines.count)").font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(model.logAlert ? Color.red : Color.primary.opacity(0.08)))
                        .foregroundStyle(model.logAlert ? Color.white : Color.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            Divider()
            Group {
                if model.tab == .rotate { RotatePane(model: model, p: p) } else { LogPane(lines: lines, profile: p.profile) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
    func tabButton<L: View>(_ tab: DetailTab, @ViewBuilder label: () -> L) -> some View {
        let on = model.tab == tab
        return Button { model.tab = tab } label: {
            HStack(spacing: 6) { label() }
                .font(.callout.weight(on ? .semibold : .regular))
                .foregroundStyle(on ? .primary : .secondary)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(on ? Color.accentColor : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct RotatePane: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var mine: Bool { model.stepsProfile == p.profile }
    var steps: [RotationStep] { mine && !model.steps.isEmpty ? model.steps : RotationStep.template }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                Text("새 키를 만들어 접속을 확인한 뒤 옛 키를 비활성화하고 지웁니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { model.confirmRotate = p.profile } label: {
                    Label(model.rotatingProfile == p.profile ? "교체 중" : "지금 교체", systemImage: "arrow.triangle.2.circlepath")
                        .frame(minWidth: 96)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
                .disabled(!model.canRotate(p))
            }
            StepBar(steps: steps, failTitle: failTitle)
            statusLine
            if mine, case .failure = model.result {
                Button("최근 기록에서 자세히 보기 →") { model.tab = .log }.buttonStyle(.link).font(.callout)
            }
        }
    }
    var failTitle: String {
        if mine, case .failure(_, let stopped) = model.result { return stopped ? "교체 중단" : "교체 실패" }
        return "교체 실패"
    }
    /// rotation-app 5.4-5.8
    @ViewBuilder var statusLine: some View {
        let (text, tint): (String, Color?) = {
            if mine, model.rotatingProfile == p.profile, let running = model.steps.first(where: { $0.state == .running }) {
                return (running.doing, nil)
            }
            if mine, let r = model.result {
                switch r {
                case .success(let t): return (t, .green)
                case .failure(let t, _): return (t, .red)
                }
            }
            if p.problem != nil { return ("문제를 해결해야 교체할 수 있습니다.", nil) }
            let last = model.lastRotations[p.profile].map { r in
                "마지막 교체 \(r.at)" + (r.seconds.map { " · \($0)초" } ?? "")
            } ?? "교체 기록 없음"
            return ("\(last) · 교체하는 동안(약 30초) 이 프로파일을 쓰는 명령을 실행하지 마세요.", nil)
        }()
        HStack(spacing: 8) {
            if tint == .green { Image(systemName: "checkmark.circle.fill") }
            if tint == .red { Image(systemName: "xmark.octagon.fill") }
            if tint == nil, model.rotatingProfile == p.profile { ProgressView().controlSize(.small) }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill((tint ?? .primary).opacity(tint == nil ? 0.05 : 0.12)))
    }
}

/// Five numbered circles joined by lines (rotation-app 5.1).
struct StepBar: View {
    let steps: [RotationStep]
    let failTitle: String
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                VStack(spacing: 5) {
                    ZStack {
                        HStack(spacing: 0) {  // half lines to the previous and next step
                            Rectangle().fill(i > 0 ? lineColor(step) : .clear).frame(height: 2)
                            Rectangle().fill(i + 1 < steps.count ? lineColor(steps[i + 1]) : .clear).frame(height: 2)
                        }
                        node(step)
                    }
                    .frame(height: 32)
                    Text(step.id == 5 && step.state == .failed ? failTitle : step.title)
                        .font(.caption.weight(step.state == .failed || (step.id == 5 && step.state == .done) ? .semibold : .regular))
                        .foregroundStyle(titleColor(step)).lineLimit(1)
                    Text(step.seconds.map { "\($0)초" } ?? " ").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
    func node(_ step: RotationStep) -> some View {
        let size: CGFloat = step.id == 5 ? 32 : 28
        return ZStack {
            switch step.state {
            case .waiting:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 2)
                if step.id == 5 { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                else { Text("\(step.id)").font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
            case .running:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                Circle().stroke(Color.accentColor, lineWidth: 2)
                ProgressView().controlSize(.small)
            case .done:
                Circle().fill(Color.green)
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            case .failed:
                Circle().fill(Color.red)
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
    func lineColor(_ step: RotationStep) -> Color {
        step.state == .waiting ? Color.secondary.opacity(0.25) : .green
    }
    func titleColor(_ step: RotationStep) -> Color {
        switch step.state {
        case .failed: return .red
        case .done: return step.id == 5 ? .green : .primary
        case .running: return .primary
        case .waiting: return .secondary
        }
    }
}

struct LogPane: View {
    let lines: [String]
    let profile: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // defaultScrollAnchor keeps the newest line in view without scrollTo, which could move outer scroll containers
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if lines.isEmpty {
                        Text("이 프로파일의 기록이 없습니다.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).foregroundStyle(color(line))
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .id(profile)  // a new scroll position per profile
            HStack {
                Text(Config.logPath.replacingOccurrences(of: Config.home, with: "~"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("콘솔에서 열기") {
                    NSWorkspace.shared.open([URL(fileURLWithPath: Config.logPath)],
                                            withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                            configuration: NSWorkspace.OpenConfiguration())
                }
                .controlSize(.small)
            }
        }
    }
    func color(_ line: String) -> Color {
        if line.contains("실패") || line.contains("중단") || line.contains("오류") { return .red }
        if line.contains("교체 완료") { return .green }
        return .primary
    }
}
