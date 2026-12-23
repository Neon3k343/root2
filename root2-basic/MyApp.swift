import SwiftUI

@main struct MyApp: App {
    @State private var appTint: Color = Color(.displayP3, red: 1.0, green: 0.6, blue: 0.0)
    
    var body: some Scene {
        WindowGroup {
            ContentView(aspectRatio: ._root2)
                .tint(appTint)
        }
    }
}
