import SwiftUI
import CsKit

struct CustomerMore: View {
    @Environment(Repo.self) private var repo

    var body: some View {
        Page("Mehr") {
            NavLink(Screen.portalDocuments) {
                Label {
                    Text("Belege")
                    Text("Angebote und Rechnungen")
                } icon: { Image(systemName: "doc.text") }
            }
            Section { AppEntries() }
            if let c = repo.session?.company {
                Section {
                    Text(c.str("name")).font(.headline)
                    // Bei Urlaub des Technikers gibt es bewusst nur Anfragen, deshalb hier keine Rufnummer
                    Value("E-Mail", c.str("email")) { Open.mail(c.str("email")) }
                }
            }
        }
    }
}
