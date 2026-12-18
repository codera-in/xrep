import SwiftUI
import XRepMacCore

/// An orange warning for each paid service that is failing (key rejected, no credit, rate limit).
/// It clears itself the next time that service answers normally.
struct ServiceIssuesBanner: View {
    @ObservedObject var store: AppStateStore

    var body: some View {
        if !store.serviceIssues.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(store.serviceIssues.values.sorted { $0.service < $1.service }) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("\(issue.service): \(issue.problem)").font(.callout.bold())
                            Text("· \(issue.at.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Fix in Keys & folders →") { NotificationCenter.default.post(name: .xrepOpenSettings, object: 2) }
                                .buttonStyle(.link).font(.caption)
                        }
                        Text(issue.fix).font(.caption).foregroundStyle(.secondary)
                        Text(issue.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
