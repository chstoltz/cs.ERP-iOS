import SwiftUI
import CsKit

/// Startseite der Uhr; die andere App hat ihre eigene.
struct WatchHome: View {
    static let role = WatchSnapshot.Role.customer
    var body: some View { CustomerList() }
}

struct CustomerList: View {
    @Environment(Phone.self) private var phone

    var body: some View {
        let now = Date()
        let next = phone.snapshot.items.filter { ($0.time("end") ?? $0.time("start")).map { $0 > now } ?? false }
        List {
            if next.isEmpty { Text("Keine anstehenden Termine.").foregroundStyle(.secondary) }
            ForEach(next, id: \.rowId) { a in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.day(a.time("start") ?? now)).font(.footnote).foregroundStyle(.secondary)
                    Text(Fmt.range(a.time("start"), a.time("end"))).font(.headline.monospacedDigit())
                    if !a.str("subject").isEmpty { Text(a.str("subject")).font(.footnote).lineLimit(3) }
                }
            }
            Section { StatusFooter() }
            Section { SignOutButton() }
        }
        .navigationTitle("Termine")
        .refreshable { await phone.refresh() }
    }
}
