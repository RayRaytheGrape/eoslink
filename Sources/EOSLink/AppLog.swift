import SwiftUI
import UIKit

/// One log for Wi-Fi and Bluetooth, to copy when something doesn't work.
/// Can be called from anywhere.
final class AppLog: ObservableObject, @unchecked Sendable {
    static let shared = AppLog()

    @Published private(set) var lines: [String] = []
    private let started = Date()

    var text: String { lines.joined(separator: "\n") }

    func add(_ line: String) {
        let seconds = String(format: "%7.2f", Date().timeIntervalSince(started))
        DispatchQueue.main.async { [self] in
            lines.append("[\(seconds)] \(line)")
            if lines.count > 5000 { lines.removeFirst(1000) }
        }
    }
}

struct LogView: View {
    @ObservedObject private var log = AppLog.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                // Only the end is shown, to stay quick. Copy takes everything.
                Text(log.lines.isEmpty
                    ? "Nothing yet. Connect first."
                    : log.lines.suffix(300).joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy") { UIPasteboard.general.string = log.text }
                        .disabled(log.lines.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }
}
