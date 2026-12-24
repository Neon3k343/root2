//
//  ViewfinderView.swift
//  root2 basic
//
//  Created by Hubert  Greszta on 20/12/2026.
//

import SwiftUI
import AVFoundation
import UIKit

/// Bridges the camera session's preview layer into SwiftUI.
struct CameraPreview: UIViewRepresentable {

    let session: AVCaptureSession
    var onPreviewLayerReady: ((AVCaptureVideoPreviewLayer) -> Void)?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView(session: session)
        onPreviewLayerReady?(view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        onPreviewLayerReady?(uiView.previewLayer)
    }

    final class PreviewView: UIView {

        let previewLayer = AVCaptureVideoPreviewLayer()

        init(session: AVCaptureSession) {
            super.init(frame: .zero)
            previewLayer.videoGravity = .resizeAspectFill
            previewLayer.session = session
            layer.addSublayer(previewLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            previewLayer.frame = bounds
        }
    }
}

struct ViewfinderView: View {

    @EnvironmentObject var camera: CameraManager
    let aspectRatio: AspectRatio
    
    @Binding var selectedGrid: GridType

    @State private var focusLocation: CGPoint?
    @State private var showFocusIndicator = false
    @State private var hideFocusTask: Task<Void, Never>?

    var body: some View {
        // The preview of the camera, viewfinder, matching the selected aspect ratio
        Group {
            if let session = camera.session, camera.isAuthorized, !camera.lenses.isEmpty {
                ZStack {
                    CameraPreview(session: session) { layer in
                        camera.previewLayer = layer
                    }
                    .overlay {
                        if camera.isNaturalPreview, let image = camera.livePreviewImage {
                            Image(decorative: image, scale: 1, orientation: .right)
                                .resizable()
                                .scaledToFill()
                                .clipped()
                                .allowsHitTesting(false)
                        }
                    }
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                let location = value.location
                                camera.focus(at: location)
                                triggerFocusAnimation(at: location)
                            }
                    )
                    .overlay {
                        CompositionGrid(type: selectedGrid)
                            .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                            .shadow(color: .black.opacity(0.4), radius: 1, x: 0, y: 0)
                            .allowsHitTesting(false)
                    }

                    if showFocusIndicator, let location = focusLocation {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.accent, lineWidth: 2)
                            .frame(width: 75, height: 75)
                            .position(location)
                            .animation(.easeOut(duration: 0.2), value: location)
                            .transition(.scale(scale: 1.3).combined(with: .opacity))
                            .allowsHitTesting(false)
                            .overlay(){
                                CrosshairView()
                                    .position(location)
                            }
                    }

                    // Horizon level indicator — appears within 10°, snaps at 1° (releases at 1.2°).
                    if abs(camera.levelAngleDegrees) <= 25.0 {
                        
                        ZStack{
                            HStack{
                                Capsule()
                                    .fill(camera.isLevelSnapped ? Color.accent : Color.white.opacity(0.6))
                                    .frame(width: 36, height: camera.isLevelSnapped ? 2.0 : 1.5)
                                    .allowsHitTesting(false)
                                
                                Capsule()
                                    .fill(Color.clear)
                                    .frame(width: 172, height: 1.5)
                                    .allowsHitTesting(false)
                                
                                Capsule()
                                    .fill(camera.isLevelSnapped ? Color.accent : Color.white.opacity(0.6))
                                    .frame(width: 36, height: camera.isLevelSnapped ? 2.0 : 1.5)
                                    .allowsHitTesting(false)
                            }
                            
                            Capsule()
                                .fill(camera.isLevelSnapped ? Color.accent : Color.white.opacity(0.6))
//                                .sensoryFeedback(.selection, trigger: camera.isLevelSnapped)
                                .frame(width: camera.isLevelSnapped ? 196: 172, height: camera.isLevelSnapped ? 2.0 : 1.5)
                                .rotationEffect(.degrees(camera.isLevelSnapped ? 0 : -camera.levelAngleDegrees))
                                .animation(.easeOut(duration: 0.08), value: camera.isLevelSnapped)
                                .transition(.opacity)
                                .allowsHitTesting(false)
                        }
                        .rotationEffect(.degrees(camera.levelBaseRotation))
                        .animation(.easeInOut(duration: 0.2), value: camera.levelBaseRotation)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .overlay {
                        if !camera.isAuthorized {
                            Text("Camera access is needed.\nEnable it in Settings.")
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white.opacity(0.6))
                        } else if camera.session != nil {
                            Text("No supported back camera found.")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
            }
        }
        .aspectRatio(aspectRatio.value, contentMode: .fit)
        // Shrink-and-dim pulse when a photo is taken, like .shrinking.
        .scaleEffect(camera.isCapturing ? 0.9 : 1)
        .opacity(camera.isCapturing ? 0.7 : 1)
        .animation(.easeIn(duration: 0.1), value: camera.isCapturing)
    }

    private func triggerFocusAnimation(at point: CGPoint) {
        hideFocusTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            // Update the location even when the indicator is already visible.
            focusLocation = point
            showFocusIndicator = true
        }

        // Restart the fade-out countdown for every focus point.
        hideFocusTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                showFocusIndicator = false
            }
        }
    }
}





#Preview {
}
