import SwiftUI

enum Fmt {
    static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = format; return f
    }
    static let date = make("yyyy-MM-dd")
    static let dateTime = make("yyyy-MM-dd HH:mm")
    static func ageColor(_ age: Int, _ period: Int) -> Color {
        age >= period ? .red : Double(age) >= Double(period) * 0.8 ? .orange : .green
    }
}

enum Problem {
    /// Short label for the list, title and advice for the banner (key-rotation requirements 2.1-2.6).
    static func text(_ problem: String) -> (label: String, title: String, advice: String) {
        switch problem {
        case "sts": return ("접속 불가", "키로 접속할 수 없습니다",
                            "이미 지웠거나 비활성화된 키일 수 있습니다. 쓰지 않는 키라면 credentials 파일에서 이 프로파일을 지우세요.")
        case "not_user": return ("IAM 사용자 아님", "IAM 사용자 키가 아닙니다", "루트나 역할의 키는 교체하지 않습니다.")
        case "iam": return ("권한 확인 필요", "키 목록을 읽지 못했습니다",
                            "이 사용자에게 자기 키를 조회·생성·비활성·삭제할 권한이 있는지 확인하세요.")
        case "keys": return ("키 2개", "키가 2개이거나 credentials 파일의 키와 다릅니다",
                             "IAM 콘솔에서 쓰지 않는 키를 지운 뒤 새로 고치세요.")
        case "credentials": return ("비밀 키 줄 없음", "credentials 파일에 비밀 키 줄이 없습니다", "파일을 확인하세요.")
        case "shared": return ("공유된 키", "다른 프로파일도 같은 키를 씁니다", "한 프로파일만 남긴 뒤 교체하세요.")
        default: return ("확인 필요", "키 상태를 확인하세요", "")
        }
    }
}
