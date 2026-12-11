import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import QuartzCore

/// Draws camera frames into a CAMetalLayer, applying the selected LUT on the GPU.
///
/// Colour management is switched off (null working/output colour space) so the LUT sees the
/// camera's encoded signal values (e.g. S-Log3 code values), the way a hardware monitor or
/// Resolve applies a LUT. Frames are drawn on the capture queue as they arrive, which keeps
/// latency to one frame.
final class FrameRenderer {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?

    // Settings shared with the UI, guarded by `lock`.
    private let lock = NSLock()
    private weak var layer: CAMetalLayer?
    private var lut: CubeLUT?
    private var lutVersion = 0
    private var intensity: Float = 1
    private var lutEnabled = true
    private var falseColor = false
    private var zebra = false
    private var zebraThreshold: Float = 0.95
    private var peaking = false
    private var peakingThreshold: Float = 0.4

    // Only touched while holding `renderLock`.
    private let renderLock = NSLock()
    private var cubeFilter: (CIFilter & CIColorCube)?
    private var builtVersion = -1
    private var intermediate: MTLTexture?

    private let exposurePipeline: MTLRenderPipelineState?

    init() {
        device = MTLCreateSystemDefaultDevice()
        commandQueue = device?.makeCommandQueue()
        if let device {
            context = CIContext(mtlDevice: device, options: [
                .workingColorSpace: NSNull(),
                .outputColorSpace: NSNull(),
                .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
                .cacheIntermediates: false,
            ])
        } else {
            context = nil
        }
        exposurePipeline = device.flatMap { ExposureOverlay.makePipeline(device: $0, pixelFormat: .bgra8Unorm) }
    }

    func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.isOpaque = true
        lock.lock()
        self.layer = layer
        lock.unlock()
    }

    func setLUT(_ lut: CubeLUT?) {
        lock.lock()
        self.lut = lut
        lutVersion += 1
        lock.unlock()
    }

    func setIntensity(_ value: Double) {
        lock.lock()
        intensity = Float(min(max(value, 0), 1))
        lock.unlock()
    }

    func setLUTEnabled(_ enabled: Bool) {
        lock.lock()
        lutEnabled = enabled
        lock.unlock()
    }

    func setExposureTools(falseColor: Bool, zebra: Bool, zebraThreshold: Double,
                          peaking: Bool, peakingThreshold: Double) {
        lock.lock()
        self.peaking = peaking
        self.peakingThreshold = Float(peakingThreshold)
        self.falseColor = falseColor
        self.zebra = zebra
        self.zebraThreshold = Float(zebraThreshold)
        lock.unlock()
    }

    func render(_ pixelBuffer: CVPixelBuffer) {
        draw(CIImage(cvPixelBuffer: pixelBuffer))
    }

    /// Fills the screen with black, e.g. after the capture card is unplugged.
    func clear() {
        draw(nil)
    }

    private func draw(_ source: CIImage?) {
        renderLock.lock()
        defer { renderLock.unlock() }

        lock.lock()
        let layer = self.layer
        let lut = self.lut
        let version = lutVersion
        let intensity = self.intensity
        let enabled = lutEnabled
        let falseColor = self.falseColor
        let zebra = self.zebra
        let zebraThreshold = self.zebraThreshold
        let peaking = self.peaking
        let peakingThreshold = self.peakingThreshold
        lock.unlock()

        guard let layer, let context, let commandQueue,
              layer.drawableSize.width > 0, layer.drawableSize.height > 0,
              let drawable = layer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else { return }

        let texture = drawable.texture
        let target = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        var output = CIImage(color: .black).cropped(to: target)
        var imageRect = CGRect.zero

        if var image = source {
            if enabled, let lut, intensity > 0 {
                image = graded(image, lut: lut, version: version, intensity: intensity)
            }
            let fitted = fit(image, in: target)
            imageRect = fitted.extent
            output = fitted.composited(over: output)
        }

        // With exposure tools on, Core Image renders into an intermediate texture and the
        // exposure shader draws that into the screen. Otherwise Core Image draws straight to it.
        let useExposure = (falseColor || zebra || peaking) && source != nil
        let ciTarget: MTLTexture
        if useExposure, let pipeline = exposurePipeline,
           let scratch = intermediateTexture(width: texture.width, height: texture.height) {
            ciTarget = scratch
            renderCI(output, into: scratch, rect: target, context: context, commandBuffer: commandBuffer)

            // Core Image's origin is bottom-left; Metal's fragment coordinates are top-left.
            var params = ExposureParams(
                imageRect: SIMD4(Float(imageRect.minX),
                                 Float(target.height - imageRect.maxY),
                                 Float(imageRect.width),
                                 Float(imageRect.height)),
                zebraThreshold: zebraThreshold,
                time: Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)),
                falseColor: falseColor ? 1 : 0,
                zebra: zebra ? 1 : 0,
                peaking: peaking ? 1 : 0,
                peakingThreshold: peakingThreshold
            )
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentTexture(ciTarget, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<ExposureParams>.stride, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }
        } else {
            renderCI(output, into: texture, rect: target, context: context, commandBuffer: commandBuffer)
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func renderCI(_ image: CIImage, into texture: MTLTexture, rect: CGRect,
                          context: CIContext, commandBuffer: MTLCommandBuffer) {
        let destination = CIRenderDestination(
            width: texture.width,
            height: texture.height,
            pixelFormat: texture.pixelFormat,
            commandBuffer: commandBuffer,
            mtlTextureProvider: { texture }
        )
        destination.colorSpace = nil // no colour matching: keep graded values as-is
        _ = try? context.startTask(toRender: image, from: rect, to: destination, at: .zero)
    }

    /// Half-float scratch texture matching the drawable, recreated when the size changes.
    private func intermediateTexture(width: Int, height: Int) -> MTLTexture? {
        if let existing = intermediate, existing.width == width, existing.height == height {
            return existing
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        intermediate = device?.makeTexture(descriptor: descriptor)
        return intermediate
    }

    private func graded(_ image: CIImage, lut: CubeLUT, version: Int, intensity: Float) -> CIImage {
        if builtVersion != version || cubeFilter == nil {
            let filter = CIFilter.colorCube()
            filter.cubeDimension = Float(lut.dimension)
            filter.cubeData = lut.data
            cubeFilter = filter
            builtVersion = version
        }
        guard let cubeFilter else { return image }

        var input = image
        if lut.hasCustomDomain {
            // Map the LUT's input domain onto 0...1, which is what CIColorCube samples.
            let scale = 1 / (lut.domainMax - lut.domainMin)
            let bias = -lut.domainMin * scale
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = input
            matrix.rVector = CIVector(x: CGFloat(scale.x), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(scale.y), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(scale.z), w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            matrix.biasVector = CIVector(x: CGFloat(bias.x), y: CGFloat(bias.y), z: CGFloat(bias.z), w: 0)
            input = matrix.outputImage ?? input
        }

        cubeFilter.inputImage = input
        guard let result = cubeFilter.outputImage else { return image }
        if intensity >= 1 { return result }

        let mix = CIFilter.dissolveTransition()
        mix.inputImage = image
        mix.targetImage = result
        mix.time = intensity
        return mix.outputImage ?? result
    }

    /// Aspect-fits the image inside `target`, centred.
    private func fit(_ image: CIImage, in target: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scale = min(target.width / extent.width, target.height / extent.height)
        let width = extent.width * scale
        let height = extent.height * scale
        let transform = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (target.width - width) / 2, y: (target.height - height) / 2))
        return image.transformed(by: transform)
    }
}
