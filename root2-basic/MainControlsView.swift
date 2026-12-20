//
//  MainControlsView.swift
//  MyApp
//
//  Created by Hubert  Greszta on 20/12/2026.
//

import SwiftUI

struct MainControlsView: View {
    var body: some View {
        HStack {
            Spacer()
            
            Button {
                
            } label: {
                Color.clear
                    .frame(width: 144, height: 72)
                    .background(.tint, in: Capsule())
            }
            .buttonStyle(.shrinking)
            .padding(8)
            .translucent()
            
            Spacer()
        }
    }
}

#Preview {
    MainControlsView()
}
