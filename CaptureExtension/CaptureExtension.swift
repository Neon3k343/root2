//
//  CaptureExtension.swift
//  root2 basic
//
//  The locked camera capture extension. When the device is locked and the
//  user presses the Camera Control button, the system launches this
//  extension instead of the main app.
//

import ExtensionKit
import LockedCameraCapture
import SwiftUI

@main
struct CaptureExtension: LockedCameraCaptureExtension {

    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedCaptureView(session: session)
        }
    }
}