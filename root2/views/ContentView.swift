import SwiftUI
import AVKit

struct ContentView: View {

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    
    @StateObject var camera = CameraManager()
    @State var aspectRatio: AspectRatio
    @State var isNatural: Bool = false
    @State private var selectedGrid: GridType = .thirds
    @State private var orientation = DeviceOrientationObserver()

    var body: some View {
        ZStack {
            
            VStack {
                Spacer()
                HStack {
                    
                    if aspectRatio.value < 0.6{
                        if orientation.rotationAngle == .degrees(90) {
                            Spacer()
                        }
                    }
                    
                    ViewfinderView(aspectRatio: aspectRatio, selectedGrid: $selectedGrid)
                        .padding(4)
                    
                    if aspectRatio.value < 0.6{
                        if orientation.rotationAngle == .degrees(-90) {
                            Spacer()
                        }
                    }
                }
                .animation(.snappy(duration: 0.2), value: orientation.rotationAngle)
                
                MainControlsView(aspectRatio: $aspectRatio, selectedGrid: $selectedGrid, isNatural: $isNatural)
                
                Spacer()
                
            }
            .environmentObject(camera)
            .onAppear {
                camera.prepare()
            }
            // Fire the shutter from hardware buttons (Camera Control, volume keys,
            // AirPods stem click). Capture on release, matching the Camera app.
            .modifier(HardwareShutter(isEnabled: camera.isReady) {
                camera.capturePhoto(aspectRatio: aspectRatio)
            })
            .onDisappear {
                camera.stopSession()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    camera.prepare()
                case .inactive, .background:
                    camera.stopSession()
                @unknown default:
                    break
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    // Brief confirmation after a DNG is saved.
                    if camera.didSave {
                        Button{
                            if let url = URL(string: "photos-redirect://") {
                                openURL(url)
                            }
                        } label: {
                            Text("Saved to Photos")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .translucent()
                        .sensoryFeedback(.increase, trigger: camera.didSave)
                        .transition(.opacity)
                        .task {
                            try? await Task.sleep(for: .seconds(2))
                            camera.didSave = false
                        }
                    }
                    
                    if let message = camera.statusMessage {
                        Text(message)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .translucent()
                            .transition(.opacity)
                            .task(id: message) {
                                try? await Task.sleep(for: .seconds(4))
                                camera.clearStatusMessage(message)
                            }
                    }
                }
                .padding(.bottom, 24)
            }
            .animation(.snappy, value: camera.didSave)
            .animation(.snappy, value: camera.statusMessage)
            .background(colorScheme == .dark ? Color.black : Color(.displayP3, red: 0.025, green: 0.025, blue: 0.025))
            
            
            GeometryReader { geo in
                let topInset = geo.safeAreaInsets.top
                
                VStack(spacing: 0) {
                    HStack {
                        TopBarView(aspectRatio: $aspectRatio, selectedGrid: $selectedGrid)
                        Spacer()
                        
                    }
                    .frame(height: topInset)
                    .padding(.horizontal, 64)
                    
                    Spacer()
                }
                .ignoresSafeArea(edges: .top)
            }
            .statusBarHidden(true)
        }
        .preferredColorScheme(.dark)
    }
}


// MARK: - Hardware shutter

/// Routes Camera Control / volume-button presses to the shutter.
/// `onCameraCaptureEvent` needs iOS 18, so on older systems it is a no-op.
private struct HardwareShutter: ViewModifier {
    let isEnabled: Bool
    let onCapture: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(isEnabled: isEnabled) { event in
                if event.phase == .ended {
                    onCapture()
                }
            }
        } else {
            content
        }
    }
}

enum PhotoQuality {
    case lossless
    case high
    case mid
    case low
    
    var name: String {
        switch self {
        case .lossless: return "Lossless"
        case .high: return "High"
        case .mid: return "Med"
        case .low: return "Low"
        }
    }

    var value: Double {
        switch self {
        case .lossless: return 1.0
        case .high: return 0.999
        case .mid: return 0.993
        case .low: return 0.991
        }
    }

    var next: PhotoQuality {
        switch self {
        case .lossless: return .high
        case .high: return .mid
        case .mid: return .low
        case .low: return .lossless
        }
    }
}

enum AspectRatio: CaseIterable, Identifiable {
    case _24x65
    case _1x2
    case _9x16
    case _2x3
    case _root2
    case _3x4
    case _1x1
    
    var id: Self { self }
    
    var value: Double {
        switch self {
        case ._24x65: return 24.0 / 65.0
        case ._1x2: return 1.0 / 2.0
        case ._9x16: return 9.0 / 16.0
        case ._2x3: return 2.0 / 3.0
        case ._root2: return 1.0 / sqrt(2.0)
        case ._3x4: return 3.0 / 4.0
        case ._1x1: return 1.0
        }
    }
    
    var name: String {
        switch self {
        case ._24x65: return "24:65"
        case ._1x2: return "1:2"
        case ._9x16: return "9:16"
        case ._2x3: return "2:3"
        case ._root2: return "1:√2"
        case ._3x4: return "3:4"
        case ._1x1: return "1:1"
        }
    }
    
    var next: AspectRatio {
        switch self {
        case ._24x65: return ._1x2
        case ._1x2: return ._9x16
        case ._9x16: return ._2x3
        case ._2x3: return ._root2
        case ._root2: return ._3x4
        case ._3x4: return ._1x1
        case ._1x1: return ._24x65
        }
    }
    
    static var allCases: [AspectRatio] {
        [._1x2, ._9x16, ._2x3, ._root2, ._3x4]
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
    ContentView(aspectRatio: ._root2)
}
