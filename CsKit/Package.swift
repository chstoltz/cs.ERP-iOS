// swift-tools-version:5.9
import PackageDescription

/// CsKit: alles ohne Oberfläche (Schnittstelle, Formate, Erinnerungen, Ortsprüfung, Karte), gemeinsam für iPhone, iPad und Watch.
/// Läuft auch unter Linux – die Logiktests brauchen keinen Mac.
let package = Package(
    name: "CsKit",
    defaultLocalization: "de",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [.library(name: "CsKit", targets: ["CsKit"])],
    targets: [
        // Netzzugriffe der Tools (Ping, Ports); resolv nennt den eingestellten DNS-Server
        .target(name: "CNet", linkerSettings: [.linkedLibrary("resolv")]),
        .target(name: "CsKit", dependencies: ["CNet"]),
        .testTarget(name: "CsKitTests", dependencies: ["CsKit"]),
    ]
)
