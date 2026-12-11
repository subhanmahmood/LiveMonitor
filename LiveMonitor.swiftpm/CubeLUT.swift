import Foundation

/// A parsed Adobe/Resolve `.cube` LUT, converted to the RGBA float layout `CIColorCube` expects.
/// 1D LUTs are expanded into an equivalent 33³ 3D cube so both kinds go through one code path.
struct CubeLUT {
    let title: String?
    /// Edge length of the 3D cube.
    let dimension: Int
    /// dimension³ RGBA Float32 entries, red varying fastest (same order as the .cube file).
    let data: Data
    let domainMin: SIMD3<Float>
    let domainMax: SIMD3<Float>

    var hasCustomDomain: Bool {
        domainMin != SIMD3<Float>(0, 0, 0) || domainMax != SIMD3<Float>(1, 1, 1)
    }

    enum ParseError: LocalizedError {
        case unreadable
        case missingSize
        case unsupportedSize(Int)
        case wrongEntryCount(expected: Int, found: Int)
        case invalidLine(String)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "The file isn't readable text."
            case .missingSize:
                return "No LUT_3D_SIZE or LUT_1D_SIZE line found. Is this a .cube file?"
            case .unsupportedSize(let n):
                return "LUT size \(n) isn't supported (3D LUTs must be 2–128)."
            case .wrongEntryCount(let expected, let found):
                return "Expected \(expected) colour entries but found \(found)."
            case .invalidLine(let line):
                return "Couldn't read the line \"\(line.prefix(60))\"."
            }
        }
    }

    static func load(from url: URL) throws -> CubeLUT {
        let raw = try Data(contentsOf: url)
        guard let text = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else {
            throw ParseError.unreadable
        }
        return try parse(text)
    }

    static func parse(_ text: String) throws -> CubeLUT {
        var title: String?
        var size3D: Int?
        var size1D: Int?
        var domainMin = SIMD3<Float>(0, 0, 0)
        var domainMax = SIMD3<Float>(1, 1, 1)
        var values: [Float] = []
        values.reserveCapacity(65 * 65 * 65 * 3)

        func triple(_ parts: [Substring], _ line: String) throws -> SIMD3<Float> {
            guard parts.count >= 4, let a = Float(parts[1]), let b = Float(parts[2]), let c = Float(parts[3]) else {
                throw ParseError.invalidLine(line)
            }
            return SIMD3(a, b, c)
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let first = line.first, first != "#" else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })

            if first.isNumber || first == "-" || first == "+" || first == "." {
                guard parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) else {
                    throw ParseError.invalidLine(line)
                }
                values.append(r)
                values.append(g)
                values.append(b)
                continue
            }

            switch parts[0].uppercased() {
            case "TITLE":
                title = line.dropFirst(5)
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            case "LUT_3D_SIZE":
                guard parts.count > 1, let n = Int(parts[1]) else { throw ParseError.invalidLine(line) }
                size3D = n
            case "LUT_1D_SIZE":
                guard parts.count > 1, let n = Int(parts[1]) else { throw ParseError.invalidLine(line) }
                size1D = n
            case "DOMAIN_MIN":
                domainMin = try triple(parts, line)
            case "DOMAIN_MAX":
                domainMax = try triple(parts, line)
            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                guard parts.count >= 3, let lo = Float(parts[1]), let hi = Float(parts[2]) else {
                    throw ParseError.invalidLine(line)
                }
                domainMin = SIMD3(repeating: lo)
                domainMax = SIMD3(repeating: hi)
            default:
                continue // The spec says to ignore unknown keywords.
            }
        }

        let dimension: Int
        let rgba: [Float]
        if let n = size3D {
            guard (2...128).contains(n) else { throw ParseError.unsupportedSize(n) }
            let count = n * n * n
            guard values.count == count * 3 else {
                throw ParseError.wrongEntryCount(expected: count, found: values.count / 3)
            }
            var out = [Float](repeating: 1, count: count * 4)
            for i in 0..<count {
                out[i * 4] = values[i * 3]
                out[i * 4 + 1] = values[i * 3 + 1]
                out[i * 4 + 2] = values[i * 3 + 2]
            }
            dimension = n
            rgba = out
        } else if let n = size1D {
            guard n >= 2 else { throw ParseError.unsupportedSize(n) }
            guard values.count == n * 3 else {
                throw ParseError.wrongEntryCount(expected: n, found: values.count / 3)
            }
            dimension = 33
            rgba = expand1D(values, size: n, to: dimension)
        } else {
            throw ParseError.missingSize
        }

        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUT(title: title, dimension: dimension, data: data, domainMin: domainMin, domainMax: domainMax)
    }

    /// Builds a 3D cube that applies a per-channel 1D curve.
    private static func expand1D(_ v: [Float], size n: Int, to d: Int) -> [Float] {
        func sample(_ channel: Int, _ t: Float) -> Float {
            let pos = t * Float(n - 1)
            let i = min(Int(pos), n - 2)
            let f = pos - Float(i)
            return v[i * 3 + channel] * (1 - f) + v[(i + 1) * 3 + channel] * f
        }
        let step = Float(d - 1)
        var out: [Float] = []
        out.reserveCapacity(d * d * d * 4)
        for b in 0..<d {
            for g in 0..<d {
                for r in 0..<d {
                    out.append(sample(0, Float(r) / step))
                    out.append(sample(1, Float(g) / step))
                    out.append(sample(2, Float(b) / step))
                    out.append(1)
                }
            }
        }
        return out
    }
}
