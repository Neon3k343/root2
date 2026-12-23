//
//  MainControlsView.swift
//  root2 basic
//
//  Created by Hubert  Greszta on 20/12/2026.
//

import SwiftUI
import AVFoundation

struct MainControlsView: View {

    @EnvironmentObject var camera: CameraManager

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
        }
    }

    private func isSelected(_ index: Int) -> Bool {
        index == camera.selectedLensIndex
    }
}

#Preview {
    MainControlsView()
        .environmentObject(CameraManager())
}
