import AVFoundation
import SwiftUI

enum FrameGuide: String, CaseIterable, Identifiable {
    case none = "None"
    case scope = "2.39:1"
    case flat = "1.85:1"
    case academy = "4:3"
    case square = "1:1"
    case portrait = "4:5"
    case vertical = "9:16"

    var id: String { rawValue }

    var aspect: CGFloat? {
        switch self {
        case .none: return nil
        case .scope: return 2.39
        case .flat: return 1.85
        case .academy: return 4.0 / 3.0
        case .square: return 1
        case .portrait: return 4.0 / 5.0
        case .vertical: return 9.0 / 16.0
        }
    }
}

/// Framing guides drawn on top of the picture. Everything is positioned relative to where
/// the video sits on screen, and the grid, safe areas and centre mark follow the frame guide
/// when one is set (so a 9:16 guide gets its own thirds).
struct GuidesOverlay: View {
    let videoSize: CGSize
    let frameGuide: FrameGuide
    let maskOpacity: Double
    let thirds: Bool
    let safeAreas: Bool
    let centerMark: Bool

    var body: some View {
        Canvas { context, size in
            let image = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: size))
            let frame = frameGuide.aspect.map {
                AVMakeRect(aspectRatio: CGSize(width: $0, height: 1), insideRect: image)
            } ?? image

            if frameGuide != .none {
                var mask = Path(image)
                mask.addRect(frame)
                context.fill(mask, with: .color(.black.opacity(maskOpacity)), style: FillStyle(eoFill: true))
                stroke(Path(frame), in: context)
            }

            if thirds {
                var grid = Path()
                for i in 1...2 {
                    let x = frame.minX + frame.width * CGFloat(i) / 3
                    let y = frame.minY + frame.height * CGFloat(i) / 3
                    grid.move(to: CGPoint(x: x, y: frame.minY))
                    grid.addLine(to: CGPoint(x: x, y: frame.maxY))
                    grid.move(to: CGPoint(x: frame.minX, y: y))
                    grid.addLine(to: CGPoint(x: frame.maxX, y: y))
                }
                stroke(grid, in: context)
            }

            if safeAreas {
                // Action safe 93%, title safe 90% (SMPTE ST 2046-1).
                for fraction in [0.93, 0.90] {
                    let inset = frame.insetBy(dx: frame.width * (1 - fraction) / 2,
                                              dy: frame.height * (1 - fraction) / 2)
                    stroke(Path(inset), in: context, dash: [6, 4])
                }
            }

            if centerMark {
                let c = CGPoint(x: frame.midX, y: frame.midY)
                let arm: CGFloat = 14
                var cross = Path()
                cross.move(to: CGPoint(x: c.x - arm, y: c.y))
                cross.addLine(to: CGPoint(x: c.x + arm, y: c.y))
                cross.move(to: CGPoint(x: c.x, y: c.y - arm))
                cross.addLine(to: CGPoint(x: c.x, y: c.y + arm))
                stroke(cross, in: context)
            }
        }
        .allowsHitTesting(false)
    }

    /// White line with a faint dark outline so it shows on both bright and dark footage.
    private func stroke(_ path: Path, in context: GraphicsContext, dash: [CGFloat] = []) {
        context.stroke(path, with: .color(.black.opacity(0.4)), style: StrokeStyle(lineWidth: 2.5, dash: dash))
        context.stroke(path, with: .color(.white.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: dash))
    }
}
