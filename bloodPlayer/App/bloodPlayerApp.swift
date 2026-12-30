import SwiftUI

@main
struct bloodPlayerApp: App {
    @State private var store = PlayerStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
        }
    }
}
