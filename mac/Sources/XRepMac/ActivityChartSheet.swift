import Charts
import SwiftUI
import XRepMacCore

/// The last 10 days of one activity count, as bars, with a picker to switch the count.
struct ActivityChartSheet: View {
    @ObservedObject var store: AppStateStore
    @State var metric: ActivityMetric
    @Environment(\.dismiss) private var dismiss

    init(store: AppStateStore, metric: ActivityMetric) {
        self.store = store
        _metric = State(initialValue: metric)
    }

    var body: some View {
        let series = store.activitySeries(metric, days: 10)
        let total = series.reduce(0) { $0 + $1.value }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Last 10 days").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Picker("", selection: $metric) {
                ForEach(ActivityMetric.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 24) {
                stat("Total", "\(total)")
                stat("Per day", String(format: "%.1f", Double(total) / Double(max(series.count, 1))))
                stat("Best day", series.max { $0.value < $1.value }.map { "\($0.value) · \($0.date.formatted(.dateTime.weekday(.abbreviated).day()))" } ?? "–")
            }

            Chart(series, id: \.date) { point in
                BarMark(
                    x: .value("Day", point.date, unit: .day),
                    y: .value(metric.label, point.value)
                )
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(4)
                .annotation(position: .top) {
                    if point.value > 0 { Text("\(point.value)").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                }
            }
            .frame(height: 260)

            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 640)
    }

    private var note: String {
        metric == .posts
            ? "Posts XRep sent (X and LinkedIn), from its own records."
            : "Counted by the Chrome extension as it works. Days before this feature, or with Chrome closed, show 0. Nothing is read from X."
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.caption2.bold()).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
        }
    }
}
