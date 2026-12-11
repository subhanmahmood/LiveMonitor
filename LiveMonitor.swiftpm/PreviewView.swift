import SwiftUI
import UIKit

final class MetalPreviewUIView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }
}

struct PreviewView: UIViewRepresentable {
    let renderer: FrameRenderer

    func makeUIView(context: Context) -> MetalPreviewUIView {
        let view = MetalPreviewUIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        renderer.attach(view.metalLayer)
        return view
    }

    func updateUIView(_ uiView: MetalPreviewUIView, context: Context) {}
}
