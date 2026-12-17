import SwiftUI

@main
struct CoinWalkApp: App {
    @StateObject private var game = GameModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(game)
                .onAppear { game.start() }
        }
    }
}
