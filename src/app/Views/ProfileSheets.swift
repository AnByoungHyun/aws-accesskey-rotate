import SwiftUI

struct AddProfileSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var keyId = ""
    @State private var secret = ""
    @State private var regionChoice = "ap-northeast-2"
    @State private var regionCustom = ""
    @State private var output = "json"
    @State private var period = 30
    @State private var auto = true
    @State private var rotateNow = true
    @State private var busy = false
    @State private var failure: String?

    var region: String { RegionField(choice: $regionChoice, custom: $regionCustom).value }
    var nameError: String? { name.isEmpty ? nil : ProfileForm.nameError(name, taken: model.profiles.map(\.profile)) }
    var keyError: String? { keyId.isEmpty ? nil : ProfileForm.keyIdError(keyId) }
    var secretError: String? { secret.isEmpty ? nil : ProfileForm.secretError(secret) }
    var regionError: String? { regionChoice == "custom" ? ProfileForm.regionError(region) : nil }
    var ready: Bool {
        !name.isEmpty && !keyId.isEmpty && !secret.isEmpty
            && nameError == nil && keyError == nil && secretError == nil && regionError == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("새 프로파일 등록").font(.title3.weight(.semibold))
            Text("IAM 콘솔 등에서 받은 액세스 키를 등록하면 접속을 확인한 뒤 credentials·config에 넣고 교체 관리 대상으로 삼습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FieldRow(name: "프로파일 이름", error: nameError) { TextField("예: my-admin", text: $name).frame(width: 280) }
            FieldRow(name: "액세스 키 ID", error: keyError) {
                TextField("AKIA...", text: $keyId).font(.body.monospaced()).frame(width: 280)
            }
            FieldRow(name: "비밀 액세스 키", error: secretError) { SecureField("40자", text: $secret).frame(width: 280) }
            FieldRow(name: "기본 리전", error: regionError) { RegionField(choice: $regionChoice, custom: $regionCustom) }
            FieldRow(name: "출력 형식") { OutputField(output: $output) }
            FieldRow(name: "교체 주기") {
                Picker("교체 주기", selection: $period) {
                    ForEach(Config.periods, id: \.self) { Text("\($0)일").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
            }
            FieldRow(name: "자동 교체") { Toggle("켜기", isOn: $auto).toggleStyle(.switch) }
            FieldRow(name: "") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("등록 후 바로 한 번 교체", isOn: $rotateNow)
                    Text("붙여넣은 키는 콘솔·클립보드·CSV에 노출돼 있을 수 있어 바로 교체를 권합니다. 이 키를 다른 PC나 CI에서도 쓰면 끄세요.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(width: 380, alignment: .leading)
                }
            }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("접속을 확인하는 중입니다").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("취소") { secret = ""; dismiss() }.keyboardShortcut(.cancelAction)
                Button("등록") { Task { await submit() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!ready || busy)
            }
        }
        .padding(24)
        .frame(width: 560)
        .disabled(busy)
    }

    func submit() async {
        busy = true
        failure = nil
        let error = await model.addProfile(name: name, keyId: keyId, secret: secret, region: region.isEmpty ? nil : region,
                                           output: output.isEmpty ? nil : output, period: period, auto: auto,
                                           rotateNow: rotateNow)
        secret = ""  // the secret leaves this window whatever happened (rotation-app 11.6)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}

struct EditProfileSheet: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var regionChoice = ""
    @State private var regionCustom = ""
    @State private var output = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var confirming = false

    var region: String { RegionField(choice: $regionChoice, custom: $regionCustom).value }
    var refs: Int { p.referenced_by?.count ?? 0 }
    var renamed: Bool { name != p.profile }
    var nameError: String? {
        renamed ? ProfileForm.nameError(name, taken: model.profiles.map(\.profile)) : nil
    }
    var regionError: String? { regionChoice == "custom" ? ProfileForm.regionError(region) : nil }
    var changed: Bool { renamed || region != (p.region ?? "") || output != (p.output ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("프로파일 편집: \(p.profile)").font(.title3.weight(.semibold))
            FieldRow(name: "프로파일 이름", error: nameError) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("", text: $name).frame(width: 280)
                    if renamed && refs > 0 {
                        Label("이 이름을 source_profile로 쓰는 프로파일 \(refs)개도 함께 바뀝니다", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            FieldRow(name: "기본 리전", error: regionError) { RegionField(choice: $regionChoice, custom: $regionCustom) }
            FieldRow(name: "출력 형식") { OutputField(output: $output) }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") { if renamed { confirming = true } else { Task { await save() } } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!changed || nameError != nil || regionError != nil || busy)
            }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(busy)
        .onAppear {
            name = p.profile
            (regionChoice, regionCustom) = RegionField.split(p.region)
            output = p.output ?? ""
        }
        .confirmationDialog("\(p.profile)의 이름을 \(name)(으)로 바꿀까요?", isPresented: $confirming) {
            Button("바꾸기", role: .destructive) { Task { await save() } }
            Button("취소", role: .cancel) {}
        } message: {
            Text("source_profile \(refs)곳도 함께 바뀝니다. Terraform이나 스크립트처럼 이 이름을 쓰는 외부 도구는 직접 고쳐야 합니다.")
        }
    }

    func save() async {
        busy = true
        failure = nil
        let error = await model.editProfile(p.profile, rename: renamed ? name : nil,
                                            region: region != (p.region ?? "") ? region : nil,
                                            output: output != (p.output ?? "") ? output : nil)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}

struct DeleteProfileSheet: View {
    @ObservedObject var model: AppModel
    let p: ProfileStatus
    @Environment(\.dismiss) private var dismiss
    @State private var deleteKey = false
    @State private var typed = ""
    @State private var busy = false
    @State private var failure: String?

    var refs: Int { p.referenced_by?.count ?? 0 }
    /// The key itself must reach AWS to delete itself (key-rotation 11.5).
    var keyUsable: Bool { !["sts", "not_user", "iam"].contains(p.problem ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("프로파일 삭제: \(p.profile)").font(.title3.weight(.semibold))
            Text("이 Mac의 credentials·config·앱 설정에서 \(p.profile)를 지웁니다. 지운 비밀 키는 되돌릴 수 없습니다.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("AWS의 IAM 액세스 키(\(p.key_id ?? "-"))도 삭제", isOn: $deleteKey)
                    .toggleStyle(.checkbox).disabled(!keyUsable)
                Group {
                    if !keyUsable {
                        Text("키로 AWS에 접속할 수 없어 AWS 키는 지울 수 없습니다.")
                    } else if deleteKey {
                        Text("이 키를 쓰는 모든 곳의 접속이 끊깁니다.").foregroundStyle(.orange)
                    } else {
                        Text("키는 AWS에 남습니다. 쓰지 않는 키라면 IAM 콘솔에서 지우세요.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            }
            if p.problem == "shared" {
                Label("같은 키를 쓰는 다른 프로파일이 있습니다. AWS 키를 지우면 그 프로파일도 접속할 수 없게 됩니다.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            if refs > 0 {
                Label("다른 프로파일 \(refs)개가 이 프로파일을 source_profile로 써서 지울 수 없습니다.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("확인을 위해 프로파일 이름을 입력하세요").font(.callout)
                TextField(p.profile, text: $typed).frame(width: 280).disabled(refs > 0)
            }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("삭제", role: .destructive) { Task { await delete() } }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(refs > 0 || typed != p.profile || busy)
            }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(busy)
    }

    func delete() async {
        busy = true
        failure = nil
        let error = await model.deleteProfile(p.profile, deleteKey: deleteKey && keyUsable)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}
