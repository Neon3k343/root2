//
//  CompositionGrid.swift
//  root2-basic
//
//  Created by Hubert  Greszta on 23/12/2026.
//

import SwiftUI

enum GridType: String, CaseIterable, Identifiable {
    case none = "Off"
    case thirds = "Rule of Thirds"
    case phi = "Phi Grid"
    case cross = "Cross"
    case diagonals = "Diagonals"
    
    var id: String { rawValue }
    
    var icon: Image {
        switch self {
        case .none:
            Image(uiImage: Self.letterImage("Ø"))
        case .thirds:
            Image(systemName: "grid")
        case .phi:
            Image(uiImage: Self.letterImage("Φ"))
        case .cross:
            Image(systemName: "plus")
        case .diagonals:
            Image(systemName: "xmark")
        }
    }
    
    func next() -> GridType {
        let all = Self.allCases
        guard let currentIndex = all.firstIndex(of: self) else { return .none }
        let nextIndex = (currentIndex + 1) % all.count
        return all[nextIndex]
    }
    
    static func letterImage(_ char: String, size: CGFloat = 18) -> UIImage {
        let baseFont = UIFont.systemFont(ofSize: size, weight: .semibold)
        let descriptor = baseFont.fontDescriptor.withDesign(.rounded) ?? baseFont.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: size)
        let str = char as NSString
        let textSize = str.size(withAttributes: [.font: font])
        return UIGraphicsImageRenderer(size: textSize).image { _ in
            str.draw(at: .zero, withAttributes: [.font: font, .foregroundColor: UIColor.white])
        }.withRenderingMode(.alwaysTemplate)
    }
}


struct CompositionGrid: Shape {
    var type: GridType
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        
        switch type {
        case .thirds:
            addGridLines(to: &path, in: rect, fractions: [1.0 / 3.0, 2.0 / 3.0])
            
        case .phi:
            // Phi ratio divides space into ~0.382 : 0.236 : 0.382
            let phi: CGFloat = (1.0 + sqrt(5.0)) / 2.0
            let first = 1.0 / (1.0 + phi) // ~0.381966
            addGridLines(to: &path, in: rect, fractions: [first, 1.0 - first])
            
        case .cross:
            addGridLines(to: &path, in: rect, fractions: [0.5])
            
        case .diagonals:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            
        case .none: break
        }
        
        return path
    }
    
    private func addGridLines(to path: inout Path, in rect: CGRect, fractions: [CGFloat]) {
        for fraction in fractions {
            let x = rect.minX + rect.width * fraction
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            
            let y = rect.minY + rect.height * fraction
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
    }
    
    private enum Corner { case topLeft, topRight, bottomLeft, bottomRight }
    
    private func drawQuarterArc(in path: inout Path, box: CGRect, quadrant: Corner) {
        // Scales a unit circle arc to fit non-square aspect ratios (e.g., 4:3 or 16:9)
        let ellipseRect: CGRect
        let startAngle: Angle
        
        switch quadrant {
        case .bottomRight:
            ellipseRect = CGRect(x: box.minX, y: box.minY, width: box.width * 2, height: box.height * 2)
            startAngle = .degrees(180)
        case .bottomLeft:
            ellipseRect = CGRect(x: box.minX - box.width, y: box.minY, width: box.width * 2, height: box.height * 2)
            startAngle = .degrees(270)
        case .topLeft:
            ellipseRect = CGRect(x: box.minX - box.width, y: box.minY - box.height, width: box.width * 2, height: box.height * 2)
            startAngle = .degrees(0)
        case .topRight:
            ellipseRect = CGRect(x: box.minX, y: box.minY - box.height, width: box.width * 2, height: box.height * 2)
            startAngle = .degrees(90)
        }
        
        let scaleTransform = CGAffineTransform(translationX: ellipseRect.midX, y: ellipseRect.midY)
            .scaledBy(x: ellipseRect.width / 2, y: ellipseRect.height / 2)
        
        var arc = Path()
        arc.addArc(center: .zero, radius: 1, startAngle: startAngle, endAngle: startAngle + .degrees(90), clockwise: false)
        path.addPath(arc.applying(scaleTransform))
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
