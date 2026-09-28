import SwiftUI
import SwiftData

@main
struct ChaiNetApp: App {
    var body: some Scene {
        WindowGroup { HomeView() }
            .modelContainer(for: SessionRecord.self)
    }
}
