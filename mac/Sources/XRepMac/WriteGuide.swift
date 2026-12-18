import SwiftUI
import XRepMacCore

/// Plain-words guide for Write's two pickers: what each choice does and when to use it.
struct ChoiceGuide {
    let emoji: String
    let name: String
    let what: String
    let useWhen: String
    let extra: String
}

extension AngleSource {
    var guide: ChoiceGuide {
        switch self {
        case .hookLab:
            return ChoiceGuide(emoji: "🪝", name: label, what: "Angles that each start from a scroll-stopping first line.",
                               useWhen: "your topic is good but posts get scrolled past.",
                               extra: "e.g. “DPDP” → “Your clinic is a data business now.”")
        case .researcher:
            return ChoiceGuide(emoji: "🔬", name: label, what: "Angles that explain your topic with current tech and AI trends.",
                               useWhen: "you want people to learn something and save the post.",
                               extra: "e.g. “DPDP” → “What the consent rule means for a 5-person agency.”")
        case .newsRadar:
            return ChoiceGuide(emoji: "📰", name: label, what: "Timely angles from your stack and your field.",
                               useWhen: "a law, launch or update just happened.",
                               extra: "e.g. “DPDP” → “The new Rules are out: the three dates that matter.”")
        case .postMortem:
            return ChoiceGuide(emoji: "🩺", name: label, what: "Lessons from what didn't work, and the fix.",
                               useWhen: "you fixed a mistake and want to share the lesson.",
                               extra: "e.g. “DPDP” → “We collected data we never used. Here's what we cut.”")
        case .analyticsCoach:
            return ChoiceGuide(emoji: "📈", name: label, what: "Angles shaped like your recent wins, avoiding your flops.",
                               useWhen: "you want more of what already got replies.",
                               extra: "e.g. repeats the shape of your best post on a new topic.")
        case .mix:
            return ChoiceGuide(emoji: "🎲", name: label, what: "A spread across Hook Lab, Researcher, News Radar and Analytics Coach.",
                               useWhen: "you plan 7–30 days and want variety.",
                               extra: "Each day gets a different kind of angle.")
        }
    }
}

extension PostFormat {
    var guide: ChoiceGuide {
        switch self {
        case .breakdown:
            return ChoiceGuide(emoji: "📋", name: label, what: "Explains one topic step by step, in 4–6 short paragraphs.",
                               useWhen: "the idea needs a few steps to land.", extra: "Gets bookmarks and follows · best with Researcher, News Radar")
        case .buildInPublic:
            return ChoiceGuide(emoji: "🛠", name: label, what: "What you built or learned, first-hand.",
                               useWhen: "you shipped or learned something real.", extra: "Gets follows and replies · best with Post-Mortem, Interview me")
        case .tutorial:
            return ChoiceGuide(emoji: "✅", name: label, what: "3–7 numbered steps or checks.",
                               useWhen: "people can act on it today.", extra: "Gets bookmarks · best with Researcher")
        case .hotTake:
            return ChoiceGuide(emoji: "🔥", name: label, what: "One clear opinion, backed by 2–3 reasons.",
                               useWhen: "you disagree with a common belief.", extra: "Gets replies · best with News Radar, Hook Lab")
        case .oneLiner:
            return ChoiceGuide(emoji: "💬", name: label, what: "One short, quotable line.",
                               useWhen: "the idea fits in one sentence.", extra: "Gets reposts · best with Hook Lab")
        case .question:
            return ChoiceGuide(emoji: "❓", name: label, what: "One specific question for your readers, with a little context.",
                               useWhen: "you want answers from people like your readers.", extra: "Gets replies")
        }
    }

    static let mixedGuide = ChoiceGuide(emoji: "🔀", name: "Mixed", what: "Each angle picks the shape that suits it.",
                                        useWhen: "you don't mind which shape.", extra: "Gives variety across the plan")
    static let articleGuide = ChoiceGuide(emoji: "📄", name: "Article", what: "A long, formatted article with references, plus a teaser post.",
                                          useWhen: "the topic needs 800+ words and sources.", extra: "Builds authority and gets saves · about 5–10¢")
}

/// A large picker: the choice in big type, a menu that shows "use it when" for each choice,
/// and the guide for the current choice underneath.
struct GuidedPicker: View {
    let title: String
    let current: ChoiceGuide
    let options: [(id: String, guide: ChoiceGuide)]
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.bold()).foregroundStyle(.secondary)
            Menu {
                ForEach(options, id: \.id) { option in
                    Button("\(option.guide.emoji) \(option.guide.name) — use when \(option.guide.useWhen)") { pick(option.id) }
                }
            } label: {
                Text("\(current.emoji) \(current.name)").font(.title3.bold())
            }
            .menuStyle(.button)
            .fixedSize()
            // No .fixedSize on this wrapping text: inside Write's scrolling row it sent
            // SwiftUI into a layout loop that left the whole window blank (Dec 18 2026).
            // Each line reserves room for two lines: wraps without .fixedSize, so no layout loop.
            Group {
                Text("**What it does:** \(current.what)")
                Text("**Use it when** \(current.useWhen)")
                Text("*\(current.extra)*").foregroundStyle(.secondary)
            }
            .font(.caption)
            .lineLimit(2, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2)))
    }
}

/// "Which should I pick?": both pickers as tables.
struct WriteGuideSheet: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section("Where ideas come from", AngleSource.allCases.map(\.guide))
                section("How the post is shaped", [PostFormat.mixedGuide] + PostFormat.allCases.map(\.guide) + [PostFormat.articleGuide])
            }
            .padding(16)
        }
        .frame(width: 720, height: 560)
    }

    private func section(_ title: String, _ rows: [ChoiceGuide]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Choice").bold()
                    Text("What you get").bold()
                    Text("Use it when").bold()
                    Text("Notes").bold()
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(rows, id: \.name) { g in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text("\(g.emoji) \(g.name)").bold().frame(width: 150, alignment: .leading)
                        Text(g.what).frame(maxWidth: .infinity, alignment: .leading)
                        Text(g.useWhen).frame(maxWidth: .infinity, alignment: .leading)
                        Text(g.extra).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
