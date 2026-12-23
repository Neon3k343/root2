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
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                let location = value.location
                                camera.focus(at: location)
                                triggerFocusAnimation(at: location)
                            }
                    )

                    if showFocusIndicator, let location = focusLocation {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.accent, lineWidth: 2)
                            .frame(width: 75, height: 75)
                            .position(location)
                            .transition(.scale(scale: 1.3).combined(with: .opacity))
                            .allowsHitTesting(false)
                            .overlay(){
                                CrosshairView()
                                    .position(location)
                            }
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
        focusLocation = point
        withAnimation(.easeOut(duration: 0.2)) {
            showFocusIndicator = true
        }

        // Fade out indicator after 1.2 seconds
        hideFocusTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                showFocusIndicator = false
            }
        }
    }
}

struct CrosshairView: View {
    var lineLength: CGFloat = 12
    var gap: CGFloat = 25
    var lineWidth: CGFloat = 2
    var color: Color = .accent

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var path = Path()

            // Left segment
            path.move(to: CGPoint(x: center.x - gap - lineLength, y: center.y))
            path.addLine(to: CGPoint(x: center.x - gap, y: center.y))

            // Right segment
            path.move(to: CGPoint(x: center.x + gap, y: center.y))
            path.addLine(to: CGPoint(x: center.x + gap + lineLength, y: center.y))

            // Top segment
            path.move(to: CGPoint(x: center.x, y: center.y - gap - lineLength))
            path.addLine(to: CGPoint(x: center.x, y: center.y - gap))

            // Bottom segment
            path.move(to: CGPoint(x: center.x, y: center.y + gap))
            path.addLine(to: CGPoint(x: center.x, y: center.y + gap + lineLength))

            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
        }
    }
}

#Preview {
    ViewfinderView(aspectRatio: ._root2)
        .environmentObject(CameraManager())
}
