import AndroidFileTransferRevampedCore
import SwiftUI

struct DiagnosticsBanner: View {
    let diagnostic: Diagnostic
    var onRetry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(diagnostic.title).font(.headline)
                Text(diagnostic.explanation).font(.body)
                Text(diagnostic.suggestedAction).font(.subheadline).foregroundStyle(.secondary)
                if diagnostic.canRetry, let onRetry {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                }
            }
            Spacer()
        }
        .padding()
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.top, 8)
        .accessibilityLabel("\(diagnostic.title). \(diagnostic.explanation)")
    }
}
