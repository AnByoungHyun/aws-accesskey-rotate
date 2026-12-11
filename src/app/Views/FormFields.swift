import SwiftUI

struct FieldRow<C: View>: View {
    let name: String
    var error: String? = nil
    @ViewBuilder var content: C
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).frame(width: 110, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                content
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
    }
}

/// Region picker: a list, "지정 안 함" ("") or "직접 입력" (free text).
struct RegionField: View {
    @Binding var choice: String  // "", a region, or "custom"
    @Binding var custom: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("기본 리전", selection: $choice) {
                Text("지정 안 함").tag("")
                ForEach(ProfileForm.regions, id: \.0) { r in Text("\(r.0) (\(r.1))").tag(r.0) }
                Text("직접 입력").tag("custom")
            }
            .labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
            if choice == "custom" {
                TextField("예: eu-north-1", text: $custom).frame(width: 280)
            }
        }
    }
    var value: String { choice == "custom" ? custom.trimmingCharacters(in: .whitespaces) : choice }
    static func split(_ region: String?) -> (String, String) {
        guard let region, !region.isEmpty else { return ("", "") }
        return ProfileForm.regions.contains(where: { $0.0 == region }) ? (region, "") : ("custom", region)
    }
}

struct OutputField: View {
    @Binding var output: String
    var body: some View {
        Picker("출력 형식", selection: $output) {
            Text("지정 안 함").tag("")
            ForEach(ProfileForm.outputs, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
    }
}
