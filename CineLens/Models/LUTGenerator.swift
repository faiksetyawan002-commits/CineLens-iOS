import CoreImage
import Foundation

/// Generates and caches 3D Color Cube LUT data for real-time CoreImage film looks
/// and optionally parses standard `.cube` LUT files.
final class LUTGenerator: @unchecked Sendable {
    static let shared = LUTGenerator()

    static let cubeDimension: Int = 24

    private let lock = NSLock()
    private var cache: [FilmLUTPreset: Data] = [:]
    private let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private init() {}

    func prewarm(preset: FilmLUTPreset) {
        guard preset != .natural else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.cubeData(for: preset)
        }
    }

    func cubeData(for preset: FilmLUTPreset) -> Data? {
        guard preset != .natural else { return nil }

        lock.lock()
        if let cached = cache[preset] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let data = buildCubeData(dimension: Self.cubeDimension, preset: preset)

        lock.lock()
        cache[preset] = data
        lock.unlock()

        return data
    }

    func makeColorCubeFilter(for preset: FilmLUTPreset) -> CIFilter? {
        guard let data = cubeData(for: preset),
              let filter = CIFilter(name: "CIColorCubeWithColorSpace") else {
            return nil
        }
        filter.setValue(Self.cubeDimension, forKey: "inputCubeDimension")
        filter.setValue(data, forKey: "inputCubeData")
        filter.setValue(sRGBColorSpace, forKey: "inputColorSpace")
        return filter
    }

    /// Parses an external `.cube` 3D LUT file if the user imports custom cinema LUTs.
    func parseCubeFile(at url: URL) throws -> (dimension: Int, data: Data)? {
        let content = try String(contentsOf: url, encoding: .utf8)
        var size = 0
        var values: [Float] = []

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let parsed = Int(parts[1]) {
                    size = parsed
                    values.reserveCapacity(size * size * size * 4)
                }
                continue
            }

            if line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") || line.hasPrefix("LUT_1D_SIZE") {
                continue
            }

            let components = line.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
            if components.count >= 3 {
                values.append(clamp01(components[0]))
                values.append(clamp01(components[1]))
                values.append(clamp01(components[2]))
                values.append(1.0)
            }
        }

        guard size > 1, values.count == size * size * size * 4 else {
            return nil
        }

        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return (size, data)
    }

    // MARK: - Procedural Cinema Color Science

    private func buildCubeData(dimension n: Int, preset: FilmLUTPreset) -> Data {
        var cube = [Float]()
        cube.reserveCapacity(n * n * n * 4)

        let denom = Float(n - 1)
        for bIndex in 0..<n {
            let b = Float(bIndex) / denom
            for gIndex in 0..<n {
                let g = Float(gIndex) / denom
                for rIndex in 0..<n {
                    let r = Float(rIndex) / denom
                    let (outR, outG, outB) = transformRGB(r: r, g: g, b: b, preset: preset)
                    cube.append(clamp01(outR))
                    cube.append(clamp01(outG))
                    cube.append(clamp01(outB))
                    cube.append(1.0)
                }
            }
        }

        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func transformRGB(r: Float, g: Float, b: Float, preset: FilmLUTPreset) -> (Float, Float, Float) {
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

        switch preset {
        case .natural:
            return (r, g, b)

        case .tealOrange:
            // Classic cinema split-tone: teal shadows, warm skin/highlights, crisp S-curve.
            let cr = sCurve(r, strength: 0.24)
            let cg = sCurve(g, strength: 0.20)
            let cb = sCurve(b, strength: 0.22)

            let shadowWeight = max(0, 1.0 - luma * 1.9)
            let highlightWeight = max(0, (luma - 0.35) * 1.55)

            var outR = cr - 0.08 * shadowWeight + 0.11 * highlightWeight
            var outG = cg + 0.03 * shadowWeight + 0.03 * highlightWeight
            var outB = cb + 0.10 * shadowWeight - 0.11 * highlightWeight

            // Preserve skin & boost saturation slightly in midtones
            let mid = max(0, 1.0 - abs(luma - 0.5) * 2.0)
            let newLuma = 0.2126 * outR + 0.7152 * outG + 0.0722 * outB
            let sat: Float = 1.0 + 0.14 * mid
            outR = newLuma + (outR - newLuma) * sat
            outG = newLuma + (outG - newLuma) * sat
            outB = newLuma + (outB - newLuma) * sat
            return (outR, outG, outB)

        case .kodak2383:
            // Print film curve: rich blacks, warm golden highlights, slightly cool shadows.
            let toeR = filmCurve(r, contrast: 1.18, blackLift: 0.015)
            let toeG = filmCurve(g, contrast: 1.16, blackLift: 0.015)
            let toeB = filmCurve(b, contrast: 1.14, blackLift: 0.020)

            let shadow = max(0, 1.0 - luma * 2.0)
            let high = max(0, luma - 0.45)

            let outR = toeR - 0.03 * shadow + 0.10 * high
            let outG = toeG + 0.01 * shadow + 0.05 * high
            let outB = toeB + 0.05 * shadow - 0.07 * high
            return (outR, outG, outB)

        case .noir35mm:
            // High-contrast monochrome with red-filter sky drama and silver tone.
            let mono = 0.30 * r + 0.58 * g + 0.12 * b
            let contrasted = filmCurve(mono, contrast: 1.42, blackLift: 0.02)
            let shadow = max(0, 1.0 - contrasted * 1.8)
            return (
                contrasted - 0.015 * shadow,
                contrasted,
                contrasted + 0.025 * shadow
            )

        case .goldenHour:
            // Soft amber wash, creamy shadow lift, gentle contrast.
            let cr = sCurve(r, strength: 0.12)
            let cg = sCurve(g, strength: 0.10)
            let cb = sCurve(b, strength: 0.10)

            let outR = cr * 1.06 + 0.045
            let outG = cg * 1.01 + 0.020
            let outB = cb * 0.87 + 0.010
            return (outR, outG, outB)

        case .flatLog:
            // Low-contrast cinema log look for flexible post color grading.
            let lift: Float = 0.08
            let scale: Float = 0.82
            let logR = lift + pow(clamp01(r), 0.78) * scale
            let logG = lift + pow(clamp01(g), 0.78) * scale
            let logB = lift + pow(clamp01(b), 0.78) * scale
            let newLuma = 0.2126 * logR + 0.7152 * logG + 0.0722 * logB
            let sat: Float = 0.72
            return (
                newLuma + (logR - newLuma) * sat,
                newLuma + (logG - newLuma) * sat,
                newLuma + (logB - newLuma) * sat
            )
        }
    }

    private func sCurve(_ x: Float, strength: Float) -> Float {
        let clamped = clamp01(x)
        let smooth = clamped * clamped * (3.0 - 2.0 * clamped)
        return clamped * (1.0 - strength) + smooth * strength
    }

    private func filmCurve(_ x: Float, contrast: Float, blackLift: Float) -> Float {
        let centered = (clamp01(x) - 0.5) * contrast + 0.5
        let clamped = clamp01(centered)
        return blackLift + clamped * (1.0 - blackLift * 1.2)
    }

    private func clamp01(_ x: Float) -> Float {
        max(0.0, min(1.0, x))
    }
}
