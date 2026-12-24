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
    @Binding var selectedGrid: GridType
    @Binding var isNatural: Bool

    var body: some View {
        VStack{
            // Lens focal selection — one button per available lens.
            if !camera.lenses.isEmpty {
                FirstBarView(isNatural: $isNatural)
            }
            
            SecondBarView(aspectRatio: $aspectRatio, isNatural: $isNatural)
        }
    }
}

struct TopBarView: View {
    
    @State private var orientation = DeviceOrientationObserver()
    
    @Binding var aspectRatio: AspectRatio
    @Binding var selectedGrid: GridType
    
    var body: some View {
        HStack{
            HStack{
                Menu {
                    Picker("Format", selection: $aspectRatio) {
                        ForEach(AspectRatio.allCases) { aspectFormat in
                            withAnimation(.easeInOut) {
                                Text(aspectFormat.name)
                                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                            }
                        }
                    }
                    .foregroundColor(.accent)
                    .pickerStyle(.segmented)
                } label: {
                    Text(aspectRatio.name)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .tint(Color.white.opacity(0.75))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } primaryAction: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        aspectRatio = aspectRatio.next
                    }
                }
                .sensoryFeedback(.selection, trigger: aspectRatio)
                .frame(width: 48, height: 36)
                .rotationEffect(orientation.rotationAngle)
                .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
            }
            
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
                    .font(.body.weight(.medium))
                    .tint(Color.white.opacity(0.75))
            } primaryAction: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedGrid = selectedGrid.next()
                }
            }
            .sensoryFeedback(.selection, trigger: selectedGrid)
            .rotationEffect(orientation.rotationAngle)
            .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
        }
        .padding(16)
        .contentShape(Rectangle())
        .padding(-16)
    }
}

struct FirstBarView: View{
    
    @EnvironmentObject var camera: CameraManager
    @State private var orientation = DeviceOrientationObserver()
    
    @Binding var isNatural: Bool
    
    var body: some View{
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
    
    private func isSelected(_ index: Int) -> Bool {
        index == camera.selectedLensIndex
    }
}
 
struct SecondBarView: View {
    
    @EnvironmentObject var camera: CameraManager
    @State private var orientation = DeviceOrientationObserver()
    
    @Binding var aspectRatio: AspectRatio
    @Binding var isNatural: Bool
    @State private var isLUTSelectorPresent = false
    
    
    var body: some View {
        HStack{
            Spacer()
            
            VStack{
                if(isNatural){
                    Button{
                        
                    } label: {
                        Text("PREVIEW")
                            .font(.system(size: 10))
                            .monospaced()
                            .foregroundStyle(.clear)
                    }
                }
                
                Button{
                    withAnimation(.snappy(duration: 0.25)) {
                        isNatural.toggle()
                        camera.isNaturalProcessing = isNatural
                    }
                } label: {
                    Text("LUT")
                        .font(.title2.weight(isNatural ? .bold : .regular))
                        .monospaced()
                        .foregroundStyle(Color.white.opacity(0.75))
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(isNatural ? Color.primary.opacity(0.75) : Color.secondary.opacity(0.75))
                                .frame(height: 1.5)
                                .scaleEffect(x: !isNatural ? 1 : 0, anchor: .leading)
                        }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.6)
                        .onEnded { _ in
                            isLUTSelectorPresent = true
                        }
                )
                .sensoryFeedback(.selection, trigger: isNatural)
                
                if(isNatural){
                    Button{
                        camera.isNaturalPreview.toggle()
                    } label: {
                        Text("PREVIEW")
                            .font(.system(size: 10))
                            .monospaced()
                            .foregroundStyle(camera.isNaturalPreview ? .green : .secondary.opacity(0.75))
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(camera.isNaturalPreview ? .green : .secondary.opacity(0.75))
                                    .frame(height: 1.5)
                                    .scaleEffect(x: !camera.isNaturalPreview ? 1 : 0, anchor: .leading)
                            }
                        
                    }
                }
            }
            .frame(width: 48, height: 48)
            .rotationEffect(orientation.rotationAngle)
            .animation(.easeInOut(duration: 0.25), value: orientation.rotationAngle)
            .onAppear {
                camera.isNaturalProcessing = isNatural
            }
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
            
            Spacer()
        }
        .popover(isPresented: $isLUTSelectorPresent) {
            LUTSelectorView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: isLUTSelectorPresent) { oldValue, newValue in
            return newValue == true
        }
    }
}

struct LUTSelectorView: View{
    
    @EnvironmentObject var camera: CameraManager
    
    @State private var isPickerPresented = false
    @State private var lutNames: [String] = []
    
    var body: some View {
        List{
            Section(){
                Button{
                    isPickerPresented.toggle()
                } label: {
                    HStack(){
                        Text("Import New LUT")
                        Spacer()
                        Image(systemName: "plus")
                    }
                }
            }
            
            Section(){
                if lutNames.isEmpty {
                    Text("No LUTs available")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(lutNames, id: \.self) { name in
                        Button {
                            camera.selectedLUTName = name
                        } label: {
                            HStack {
                                Text(name)
                                Spacer()
                                Image(systemName: camera.selectedLUTName == name
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(camera.selectedLUTName == name
                                  ? AnyShapeStyle(.tint)
                                  : AnyShapeStyle(.secondary))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: deleteLUTs)
                }
            }
        }
        .navigationTitle("LUT")
        .onAppear(perform: refreshLUTs)
        .fileImporter(
            isPresented: $isPickerPresented,
            allowedContentTypes: [.cube], // Specify allowed UTTypes
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let selectedURL = urls.first else { return }
                do {
                    let savedURL = try saveImportedFile(from: selectedURL)
                    camera.selectedLUTName = savedURL.deletingPathExtension().lastPathComponent
                    refreshLUTs()
                } catch {
                    print("Failed to save file: \(error.localizedDescription)")
                }
            case .failure(let error):
                print("Picker error: \(error.localizedDescription)")
            }
        }
    }

    private func refreshLUTs() {
        let fileManager = FileManager.default
        var names = Set<String>()

        if let bundled = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) {
            names.formUnion(bundled.map { $0.deletingPathExtension().lastPathComponent })
        }
        if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first,
           let imported = try? fileManager.contentsOfDirectory(at: documents,
                                                               includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles]) {
            names.formUnion(imported.filter { $0.pathExtension.lowercased() == "cube" }
                .map { $0.deletingPathExtension().lastPathComponent })
        }
        lutNames = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func deleteLUTs(at offsets: IndexSet) {
        let fileManager = FileManager.default
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }

        for offset in offsets {
            let name = lutNames[offset]
            let url = documents.appendingPathComponent(name).appendingPathExtension("cube")

            // Bundled LUTs are read-only and cannot be deleted from this list.
            guard fileManager.fileExists(atPath: url.path) else { continue }
            do {
                try fileManager.removeItem(at: url)
                if camera.selectedLUTName == name {
                    camera.selectedLUTName = nil
                }
            } catch {
                print("Failed to delete LUT: \(error.localizedDescription)")
            }
        }

        refreshLUTs()
    }
    
}


import UniformTypeIdentifiers

// 1. Define a reusable UTType for .cube files
extension UTType {
    static var cube: UTType {
        // Creates a dynamic UTType for the "cube" extension
        UTType(filenameExtension: "cube") ?? .data
    }
}

import Foundation

func saveImportedFile(from sourceURL: URL) throws -> URL {
    // 1. Request access to the security-scoped resource
    guard sourceURL.startAccessingSecurityScopedResource() else {
        throw NSError(domain: "AppError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Permission denied to access file."])
    }
    
    // 2. Ensure access is always revoked when finished
    defer { sourceURL.stopAccessingSecurityScopedResource() }
    
    // 3. Locate your app's Documents directory
    let fileManager = FileManager.default
    let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
    
    // 4. Create the destination URL (preserving the original filename)
    let destinationURL = documentsURL.appendingPathComponent(sourceURL.lastPathComponent)
    
    // 5. Remove an existing file if overwriting is desired
    if fileManager.fileExists(atPath: destinationURL.path) {
        try fileManager.removeItem(at: destinationURL)
    }
    
    // 6. Copy the file into your app's sandbox
    try fileManager.copyItem(at: sourceURL, to: destinationURL)
    
    return destinationURL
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
