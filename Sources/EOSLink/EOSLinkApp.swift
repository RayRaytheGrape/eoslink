import SwiftUI

@main
struct EOSLinkApp: App {
    var body: some Scene {
        WindowGroup {
            ConnectView()
                .preferredColorScheme(.dark)
        }
    }
}

enum Theme {
    static let accent = Color(red: 1.0, green: 0.78, blue: 0.16)   // focus-point yellow
    static let ready = Color(red: 0.24, green: 0.86, blue: 0.52)
    static let dim = Color.white.opacity(0.6)
    static let panel = Color.white.opacity(0.1)
}
