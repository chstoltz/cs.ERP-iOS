import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents
import CsKit

/// Live-Aktivität „Einsatz“ auf Sperrbildschirm und in der Dynamic Island: vorher Zeit bis zum Beginn und „Ich verspäte mich“,
/// danach die Dauer seit dem Einchecken und „Auschecken“ (öffnet die App – dort Arbeiten und Unterschrift).
struct VisitLiveActivity: Widget {
    private static let blue = Color(red: 0.008, green: 0.604, blue: 0.91)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VisitAttributes.self) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: ctx.state.phase == "laeuft" ? "play.circle.fill" : "car.side.fill").foregroundStyle(ctx.state.phase == "laeuft" ? .green : Self.blue)
                    Text(ctx.attributes.customer.isEmpty ? ctx.attributes.subject : ctx.attributes.customer).font(.headline).lineLimit(1)
                    Spacer()
                    timer(ctx.state).font(.title3.monospacedDigit().weight(.semibold))
                }
                if !ctx.attributes.customer.isEmpty { Text(ctx.attributes.subject).font(.subheadline).lineLimit(1) }
                if !ctx.attributes.place.isEmpty { Text(ctx.attributes.place).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                buttons(ctx)
            }
            .padding()
            .activityBackgroundTint(Color(.systemBackground).opacity(0.85))
            .widgetURL(URL(string: "\(AppIds.scheme):///termine/\(ctx.attributes.id)"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(ctx.attributes.customer.isEmpty ? "Einsatz" : ctx.attributes.customer, systemImage: ctx.state.phase == "laeuft" ? "play.circle.fill" : "car.side.fill")
                        .font(.caption).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) { timer(ctx.state).font(.callout.monospacedDigit()) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ctx.attributes.subject).font(.caption).lineLimit(1)
                        buttons(ctx)
                    }
                }
            } compactLeading: {
                Image(systemName: ctx.state.phase == "laeuft" ? "play.circle.fill" : "car.side.fill").foregroundStyle(ctx.state.phase == "laeuft" ? .green : Self.blue)
            } compactTrailing: {
                timer(ctx.state).font(.caption2.monospacedDigit()).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: ctx.state.phase == "laeuft" ? "play.circle.fill" : "car.side.fill")
            }
            .widgetURL(URL(string: "\(AppIds.scheme):///termine/\(ctx.attributes.id)"))
        }
    }

    /// Läuft: Dauer seit dem Einchecken; vorher: Zeit bis Beginn (bzw. bis zur neuen Ankunft)
    @ViewBuilder private func timer(_ s: VisitAttributes.ContentState) -> some View {
        if s.phase == "laeuft", let c = s.checkin {
            Text(c, style: .timer)
        } else if let t = s.eta ?? s.start, t > Date() {
            Text(timerInterval: Date()...t, countsDown: true)
        } else if let t = s.start {
            Text(t, style: .time)
        }
    }

    @ViewBuilder private func buttons(_ ctx: ActivityViewContext<VisitAttributes>) -> some View {
        HStack {
            if ctx.state.phase == "laeuft" {
                Link(destination: URL(string: "\(AppIds.scheme):///termine/\(ctx.attributes.id)?auschecken")!) {
                    Label("Auschecken", systemImage: "stop.fill").font(.caption.weight(.semibold))
                }
                .tint(.green)
            } else {
                Button(intent: LateIntent(minutes: 15)) { Label("Ich verspäte mich", systemImage: "hourglass").font(.caption.weight(.semibold)) }
                    .tint(.orange)
                Button(intent: CheckInIntent()) { Label("Einchecken", systemImage: "play.fill").font(.caption.weight(.semibold)) }
                    .tint(Self.blue)
            }
        }
        .buttonStyle(.bordered)
    }
}

/// Kontrollzentrum, Sperrbildschirm und Action-Button (iOS 18): „Ich verspäte mich (15 Min.)“.
@available(iOS 18.0, *)
struct LateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: AppIds.bundle + ".verspaetung") {
            ControlWidgetButton(action: LateIntent(minutes: 15)) {
                Label("Ich verspäte mich", systemImage: "hourglass")
            }
        }
        .displayName("Ich verspäte mich")
        .description("Meldet der Kundenseite des nächsten Termins 15 Minuten Verspätung.")
    }
}
