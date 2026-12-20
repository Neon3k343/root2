//
//  ViewfinderView.swift
//  MyApp
//
//  Created by Hubert  Greszta on 20/12/2026.
//

import SwiftUI

struct ViewfinderView: View {
    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(0.5))
            .aspectRatio(1/sqrt(2), contentMode: .fit)
    }
}

#Preview {
    ViewfinderView()
}
