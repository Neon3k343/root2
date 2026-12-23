//
//  MainControlsView.swift
//  root2 basic
//
//  Created by Hubert  Greszta on 20/12/2026.
//

import SwiftUI
import AVFoundation
import Combine

struct MainControlsView: View {

    @EnvironmentObject var camera: CameraManager
    @State private var orientation = DeviceOrientationObserver()
    
    @Binding var aspectRatio: AspectRatio

    var body: some View {
        VStack{
            // Lens focal selection — one button per available lens.
            if !camera.lenses.isEmpty {
                HStack{
                    ForEach(Array(camera.lenses.enumerated()), id: \.element.id) { index, option in
                        Button{
                            camera.selectLens(at: index)
                        } label: {
                            Text("\(option.focalLength)")
                                .font(.footnote.weight(isSelected(index) ? .bold : .medium))
                                .monospaced()
                                .foregroundStyle(isSelected(index) ? Color.white : Color.gray)
                                .frame(width: 48, height: 24)
                        }
                        .buttonStyle(.shrinking)
                    }
                }
                .padding(4)
            }
            
            HStack{
                Spacer()
                
                // resolution switcher — cycles the selected lens's real tiers
                Button {
                    camera.cycleResolution()
                } label: {
                    Text("\(camera.selectedResolutionMP)MP")
                        .monospaced()
                        .bold()
                }
                .frame(width: 48, height: 48)
                .rotationEffect(orientation.rotationAngle)
                .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                
                
                // Shutter button
                Button {
                    camera.capturePhoto()
                } label: {
                    Capsule()
                        .fill(.tint)
                        .frame(width: 140, height: 68)
                }
                .buttonStyle(.shrinking)
                .padding(8)
                .translucent()
                .disabled(!camera.isReady)
                
                
                // quality switcher — drives the DNG compression on captures
                Button {
                    camera.photoQuality = camera.photoQuality.next
                } label: {
                    Text(camera.photoQuality.name)
                        .monospaced()
                        .bold()
                }
                .frame(width: 48, height: 48)
                .rotationEffect(orientation.rotationAngle)
                .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                
                Spacer()
            }
            
            
            Picker("Format", selection: $aspectRatio) {
                ForEach(AspectRatio.allCases) { aspectFormat in
                    withAnimation(.easeInOut) {
                        Text(aspectFormat.name)
                            .bold()
                            .monospaced()
                    }
                }
            }
            .foregroundColor(.accent)
            .pickerStyle(.menu)
        }
    }

    private func isSelected(_ index: Int) -> Bool {
        index == camera.selectedLensIndex
    }
}

@Observable
class DeviceOrientationObserver {
    var rotationAngle: Angle = .zero
    
    init() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        updateAngle()
        
        NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAngle()
        }
    }
    
    private func updateAngle() {
        switch UIDevice.current.orientation {
        case .landscapeLeft:
            // Device is rotated counter-clockwise, so rotate UI clockwise
            rotationAngle = .degrees(90)
        case .landscapeRight:
            // Device is rotated clockwise, so rotate UI counter-clockwise
            rotationAngle = .degrees(-90)
        case .portraitUpsideDown:
            rotationAngle = .degrees(180)
        case .portrait:
            rotationAngle = .zero
        default:
            // Ignore .faceUp, .faceDown, and .unknown to keep the last valid angle
            break
        }
    }
}

#Preview {
    MainControlsView(aspectRatio: .constant(._root2))
        .environmentObject(CameraManager())
}
