import SwiftUI
import XRepMacCore

/// Post at: day chips and the account's post-time chips, with typed date and time fields for anything
/// else, instead of a tiny calendar and an analog clock (Dec 18 2026).
struct PostTimeChooser: View {
    @Binding var selection: Date
    /// The account's post times, "HH:mm".
    let postTimes: [String]

    private let cal = Calendar.current
    /// Today, tomorrow and the three days after.
    static let dayChips = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Day").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(0..<Self.dayChips, id: \.self) { offset in
                    let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date()))!
                    chip(dayLabel(offset, day), on: cal.isDate(selection, inSameDayAs: day)) { setDay(day) }
                }
                DatePicker("", selection: dayBinding, in: cal.startOfDay(for: Date())..., displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field).fixedSize()
            }
            Text("Time").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            HStack(spacing: 6) {
                ForEach(postTimes.compactMap(SocialAccountProfile.minutes(of:)).sorted(), id: \.self) { minutes in
                    chip(timeLabel(minutes), on: minutesOfDay(selection) == minutes) { setTime(minutes) }
                }
                DatePicker("", selection: $selection, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.stepperField).fixedSize()
            }
            if !postTimes.isEmpty {
                Text("Chips: your post times. The field takes any time.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(Capsule().fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }

    private func dayLabel(_ offset: Int, _ day: Date) -> String {
        offset == 0 ? "Today" : offset == 1 ? "Tomorrow" : day.formatted(.dateTime.weekday(.abbreviated).day())
    }

    private func timeLabel(_ minutes: Int) -> String {
        cal.date(byAdding: .minute, value: minutes, to: cal.startOfDay(for: Date()))!.formatted(date: .omitted, time: .shortened)
    }

    private func minutesOfDay(_ d: Date) -> Int { cal.component(.hour, from: d) * 60 + cal.component(.minute, from: d) }

    /// The date field changes only the day; the time stays.
    private var dayBinding: Binding<Date> {
        Binding(get: { selection }, set: { setDay($0) })
    }

    private func setDay(_ day: Date) {
        selection = cal.date(byAdding: .minute, value: minutesOfDay(selection), to: cal.startOfDay(for: day)) ?? selection
    }

    private func setTime(_ minutes: Int) {
        selection = cal.date(byAdding: .minute, value: minutes, to: cal.startOfDay(for: selection)) ?? selection
    }
}

/// "Save · Sat 19 Dec, 9:30 AM".
func saveTimeLabel(_ date: Date) -> String {
    "Save · " + date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", " + date.formatted(date: .omitted, time: .shortened)
}
