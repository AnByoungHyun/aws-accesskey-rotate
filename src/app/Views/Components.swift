import AppKit
import SwiftUI

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var fill = false  // stretch to the space offered (equal-height row, log panel)
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
}

struct InfoRow<V: View>: View {
    let name: String
    var width: CGFloat = 78
    @ViewBuilder var value: V
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary).frame(width: width, alignment: .leading)
            value
            Spacer(minLength: 0)
        }
        .font(.callout)
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}

struct AgeRing: View {
    let age: Int?
    let period: Int
    var body: some View {
        let color = age.map { Fmt.ageColor($0, period) } ?? .gray
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 9)
            if let age {
                Circle().trim(from: 0, to: max(0.001, min(1, Double(age) / Double(period))))
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 1) {
                Text(age.map(String.init) ?? "-").font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(color)
                Text(age == nil ? "확인 불가" : "일 지남 / \(period)일").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 90, height: 90)
    }
}

/// AWS icon: the official file when bundled (rotation-app 8.7), else a drawn badge of the same size.
struct AwsIcon: View {
    let size: CGFloat
    var body: some View {
        if let path = Config.awsIconPath, let image = NSImage(contentsOfFile: path) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.23).fill(Color(red: 0.137, green: 0.184, blue: 0.243))
                VStack(spacing: size * 0.02) {
                    Text("aws").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.white)
                    Circle().trim(from: 0.08, to: 0.42).stroke(Color(red: 1, green: 0.6, blue: 0), lineWidth: max(1.5, size * 0.07))
                        .frame(width: size * 0.5, height: size * 0.5).frame(height: size * 0.12, alignment: .bottom).clipped()
                        .offset(y: -size * 0.05)
                }
            }
            .frame(width: size, height: size)
        }
    }
}
