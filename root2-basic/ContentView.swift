import SwiftUI

struct ContentView: View {
    var body: some View {
        ViewfinderView()
        
        MainControlsView()
        
        Spacer()
    }
}


// MARK: .styles

extension View {
    @ViewBuilder
    func translucent() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect()
        } else {
            self.background(.ultraThinMaterial)
        }
    }
}

extension ButtonStyle where Self == ShrinkingButtonStyle {
    static var shrinking: ShrinkingButtonStyle { ShrinkingButtonStyle() }
}

/// Scales down and dims the label while the button is pressed.
struct ShrinkingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.snappy(duration: 0.1), value: configuration.isPressed)
    }
}


#Preview {
    ContentView()
}
