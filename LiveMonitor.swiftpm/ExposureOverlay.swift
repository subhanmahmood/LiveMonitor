import Metal

/// Uniforms for the exposure shader. Layout must match `Params` in `ExposureOverlay.source`.
struct ExposureParams {
    /// Where the picture sits in the drawable, in pixels, top-left origin: x, y, width, height.
    var imageRect: SIMD4<Float>
    var zebraThreshold: Float
    var time: Float
    var falseColor: UInt32
    var zebra: UInt32
    var peaking: UInt32
    /// Sobel edge strength (in luma units) above which a pixel is marked as in focus.
    var peakingThreshold: Float
}

/// False colour, zebras and focus peaking, drawn as a full-screen pass over the graded picture.
///
/// Brightness is measured as Rec.709 luma of the displayed signal, where 0% is video black
/// and 100% is video white. The shader is compiled from source at launch so the app needs
/// no Metal build step.
enum ExposureOverlay {
    static func makePipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "exposure_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "exposure_fragment")
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("Exposure shader failed to build: \(error)")
            return nil
        }
    }

    /// The false-colour scale, shared by the shader and the on-screen legend.
    /// Each band is (lower %, upper %, RGB colour, label).
    static let bands: [(lower: Double, upper: Double, color: SIMD3<Float>, label: String)] = [
        (-100, 2.5, SIMD3(0.55, 0.0, 0.85), "Crushed"), // below video black counts too
        (2.5, 4, SIMD3(0.0, 0.35, 1.0), "Black"),
        (38, 42, SIMD3(0.15, 0.8, 0.25), "18% grey"),
        (52, 56, SIMD3(1.0, 0.45, 0.75), "Skin"),
        (97, 99, SIMD3(1.0, 0.9, 0.0), "Near clip"),
        (99, 200, SIMD3(1.0, 0.05, 0.05), "Clipped"),
    ]

    private static var bandCode: String {
        bands.map { band in
            let c = band.color
            return "    if (y >= \(band.lower / 100) && y < \(band.upper / 100)) return float3(\(c.x), \(c.y), \(c.z));"
        }.joined(separator: "\n")
    }

    static var source: String {
        """
        #include <metal_stdlib>
        using namespace metal;

        struct VOut { float4 position [[position]]; };

        struct Params {
            float4 imageRect;
            float zebraThreshold;
            float time;
            uint falseColor;
            uint zebra;
            uint peaking;
            float peakingThreshold;
        };

        static float lumaAt(texture2d<float, access::read> t, int2 p) {
            int2 size = int2(t.get_width(), t.get_height());
            p = clamp(p, int2(0), size - 1);
            return dot(t.read(uint2(p)).rgb, float3(0.2126, 0.7152, 0.0722));
        }

        vertex VOut exposure_vertex(uint vid [[vertex_id]]) {
            float2 p = float2((vid << 1) & 2, vid & 2);
            VOut out;
            out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
            return out;
        }

        static float3 falseColor(float y) {
        \(bandCode)
            return float3(clamp(y, 0.0, 1.0));
        }

        fragment float4 exposure_fragment(VOut in [[stage_in]],
                                          texture2d<float, access::read> src [[texture(0)]],
                                          constant Params &p [[buffer(0)]]) {
            float2 fp = in.position.xy;
            bool inside = fp.x >= p.imageRect.x && fp.y >= p.imageRect.y &&
                          fp.x < p.imageRect.x + p.imageRect.z && fp.y < p.imageRect.y + p.imageRect.w;
            if (!inside) return float4(0.0, 0.0, 0.0, 1.0);

            float3 rgb = src.read(uint2(fp)).rgb;
            float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
            rgb = clamp(rgb, 0.0, 1.0);

            if (p.falseColor != 0) rgb = falseColor(y);

            if (p.zebra != 0 && y >= p.zebraThreshold) {
                // Diagonal stripes that crawl slowly so they read as zebras, not image detail.
                float s = fmod(fp.x + fp.y + p.time * 60.0, 24.0);
                if (s < 10.0) rgb = float3(0.0);
            }

            if (p.peaking != 0) {
                // Skip the picture's border so the edge against the black bars isn't marked.
                bool awayFromEdge = fp.x > p.imageRect.x + 2.0 && fp.y > p.imageRect.y + 2.0 &&
                                    fp.x < p.imageRect.x + p.imageRect.z - 2.0 &&
                                    fp.y < p.imageRect.y + p.imageRect.w - 2.0;
                if (awayFromEdge) {
                    int2 c = int2(fp);
                    float tl = lumaAt(src, c + int2(-1, -1)), t = lumaAt(src, c + int2(0, -1)), tr = lumaAt(src, c + int2(1, -1));
                    float l  = lumaAt(src, c + int2(-1,  0)),                                    r  = lumaAt(src, c + int2(1,  0));
                    float bl = lumaAt(src, c + int2(-1,  1)), b = lumaAt(src, c + int2(0,  1)), br = lumaAt(src, c + int2(1,  1));
                    float gx = (tr + 2.0 * r + br) - (tl + 2.0 * l + bl);
                    float gy = (bl + 2.0 * b + br) - (tl + 2.0 * t + tr);
                    if (sqrt(gx * gx + gy * gy) > p.peakingThreshold) rgb = float3(1.0, 0.1, 0.1);
                }
            }
            return float4(rgb, 1.0);
        }
        """
    }
}
