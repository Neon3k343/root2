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
    @Binding var isNatural: Bool
    @Binding var selectedGrid: GridType

    var body: some View {
        VStack{
            // Lens focal selection — one button per available lens.
            if !camera.lenses.isEmpty {
                HStack{
                    
                    Spacer()
                    
                    // resolution switcher — cycles the selected lens's real tiers
                    Button {
                        camera.cycleResolution()
                    } label: {
                        Text("\(camera.selectedResolutionMP)MP")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                    }
                    .frame(width: 32, height: 32)
                    .rotationEffect(orientation.rotationAngle)
                    .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                    .safeAreaPadding(.horizontal, 16)
                    
                    Spacer()
                    
                    ForEach(Array(camera.lenses.enumerated()), id: \.element.id) { index, option in
                        let isDisabled = isNatural && option.isVirtual
                        Button{
                            camera.selectLens(at: index)
                        } label: {
                            Text("\(option.focalLength)")
                                .font(.footnote.weight(isSelected(index) ? .bold : .medium))
                                .monospaced()
                                .foregroundStyle(isDisabled ? Color.gray.opacity(0.3) : (isSelected(index) ? Color.white : Color.gray))
                                .frame(width: 32, height: 24)
                                .rotationEffect(orientation.rotationAngle)
                                .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                        }
                        .buttonStyle(.shrinking)
                        .disabled(isDisabled)
                    }
                    
                    Spacer()
                    
                    // quality switcher — drives the DNG compression on captures
                    Button {
                        camera.photoQuality = camera.photoQuality.next
                    } label: {
                        Text(camera.photoQuality.name)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                    }
                    .frame(width: 32, height: 32)
                    .rotationEffect(orientation.rotationAngle)
                    .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                    .safeAreaPadding(.horizontal, 16)
                    
                    Spacer()
                }
                .padding(4)
            }
            
            HStack{
                Spacer()
                            
                Menu {
                    Picker("Grid", selection: $selectedGrid) {
                        ForEach(GridType.allCases) { type in
                            type.icon
                                .tag(type)
                                .tint(Color.primary)
                        }
                    }
                    .pickerStyle(.segmented)
                } label: {
                    selectedGrid.icon
                        .font(.title.weight(.medium))
                        .tint(Color.primary)
                } primaryAction: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedGrid = selectedGrid.next()
                    }
                }
                .sensoryFeedback(.selection, trigger: selectedGrid)
                .frame(width: 36, height: 36)
                .rotationEffect(orientation.rotationAngle)
                .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                
                Spacer()
                
                // Shutter button
                Button {
                    camera.capturePhoto(aspectRatio: aspectRatio)
                } label: {
                    Capsule()
                        .fill(.tint)
                        .frame(width: 140, height: 68)
                }
                .buttonStyle(.shrinking)
                .padding(8)
                .translucent()
                .disabled(!camera.isReady)
                
                Spacer()
                
                
                // ACTUAL Natural Processing toggle button
                VStack{
                    Button{
                        withAnimation(.snappy(duration: 0.25)){
                            isNatural.toggle()
                            camera.isNaturalProcessing = isNatural
                        }
                    } label: {
                        Image(systemName: isNatural ? "leaf.fill" : "leaf")
                            .foregroundColor(isNatural ? .green : .primary)
                            .font(.title)
                    }
                    .frame(width: 36, height: 36)
                    .rotationEffect(orientation.rotationAngle)
                    .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
                    .onAppear {
                        camera.isNaturalProcessing = isNatural
                    }
                }
                
                Spacer()
            }
            
            HStack{
                
                Picker("Format", selection: $aspectRatio) {
                    ForEach(AspectRatio.allCases) { aspectFormat in
                        withAnimation(.easeInOut) {
                            Text(aspectFormat.name)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                .rotationEffect(.degrees(90))
                        }
                    }
                }
                .foregroundColor(.accent)
                .pickerStyle(.wheel)
                .frame(width: 96, height: 96)
                .rotationEffect(.degrees(-90))
                .frame(width: 96, height: 48)
                .safeAreaPadding(.horizontal)
            }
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
}
