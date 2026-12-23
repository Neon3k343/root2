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

    func makeUIView(context: Context) -> PreviewView {
        PreviewView(session: session)
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {

        private let previewLayer = AVCaptureVideoPreviewLayer()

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

    var body: some View {
        // The preview of the camera, viewfinder, matching the selected aspect ratio
        Group {
            if let session = camera.session, camera.isAuthorized, !camera.lenses.isEmpty {
                CameraPreview(session: session)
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
}

#Preview {
    ViewfinderView(aspectRatio: ._root2)
        .environmentObject(CameraManager())
}
