import CoreGraphics
import Foundation
import UIKit

enum CaptureMode: String, CaseIterable, Identifiable, Sendable {
    case photo
    case cinematicVideo
    case proVideo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "FOTO"
        case .cinematicVideo: return "CINEMA"
        case .proVideo: return "PRO"
        }
    }

    var isVideoMode: Bool {
        self != .photo
    }
}

enum CinemaFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }

    var label: String { "\(rawValue) FPS" }

    /// Standard 180-degree cinema shutter speed (1 / (2 * fps))
    var standard180ShutterSeconds: Double {
        1.0 / Double(rawValue * 2)
    }

    var shutterLabel: String {
        "1/\(rawValue * 2)s"
    }
}

enum VideoResolution: String, CaseIterable, Identifiable, Sendable {
    case hd1080
    case uhd4K

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hd1080: return "1080p"
        case .uhd4K: return "4K"
        }
    }

    var targetWidth: Int32 {
        switch self {
        case .hd1080: return 1920
        case .uhd4K: return 3840
        }
    }
}

enum AspectRatioPreset: String, CaseIterable, Identifiable, Sendable {
    case full
    case widescreen16x9
    case anamorphic239
    case vertical9x16

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: return "FULL"
        case .widescreen16x9: return "16:9"
        case .anamorphic239: return "2.39:1"
        case .vertical9x16: return "9:16"
        }
    }

    /// Target width/height ratio when framed in landscape (or inverted in portrait if desired).
    var landscapeRatio: CGFloat? {
        switch self {
        case .full: return nil
        case .widescreen16x9: return 16.0 / 9.0
        case .anamorphic239: return 2.39
        case .vertical9x16: return 9.0 / 16.0
        }
    }
}

enum FilmLUTPreset: String, CaseIterable, Identifiable, Sendable {
    case natural
    case tealOrange
    case kodak2383
    case noir35mm
    case goldenHour
    case flatLog

    var id: String { rawValue }

    var title: String {
        switch self {
        case .natural: return "Natural"
        case .tealOrange: return "Teal & Orange"
        case .kodak2383: return "Kodak 2383"
        case .noir35mm: return "Noir 35mm"
        case .goldenHour: return "Golden Hour"
        case .flatLog: return "Cine Log"
        }
    }

    var badgeColorHex: UInt32 {
        switch self {
        case .natural: return 0xCBD5E1
        case .tealOrange: return 0x2DD4BF
        case .kodak2383: return 0xF59E0B
        case .noir35mm: return 0x94A3B8
        case .goldenHour: return 0xFB923C
        case .flatLog: return 0xA8A29E
        }
    }
}

enum FocusTrackingMode: String, CaseIterable, Identifiable, Sendable {
    case rackManual
    case autoSubject

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rackManual: return "RACK MF"
        case .autoSubject: return "TRACK AF"
        }
    }
}

enum DepthSourceMode: String, Sendable {
    case hardwareDepth = "LiDAR / Dual Depth"
    case neuralPerson = "Neural Subject Depth"
    case opticalFallback = "Optical Focus Plane"
}

enum GridOverlayType: String, CaseIterable, Identifiable, Sendable {
    case none
    case thirds
    case goldenRatio
    case crosshair

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Off"
        case .thirds: return "3x3"
        case .goldenRatio: return "Phi"
        case .crosshair: return "Cross"
        }
    }
}

enum CameraLensOption: String, CaseIterable, Identifiable, Sendable {
    case ultraWide
    case wide
    case telephoto
    case front

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ultraWide: return "0.5x"
        case .wide: return "1x"
        case .telephoto: return "2x"
        case .front: return "Front"
        }
    }
}

enum WhiteBalancePreset: String, CaseIterable, Identifiable, Sendable {
    case auto
    case tungsten
    case fluorescent
    case daylight
    case cloudy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "AWB"
        case .tungsten: return "3200K"
        case .fluorescent: return "4400K"
        case .daylight: return "5600K"
        case .cloudy: return "6500K"
        }
    }

    var kelvin: Float? {
        switch self {
        case .auto: return nil
        case .tungsten: return 3200
        case .fluorescent: return 4400
        case .daylight: return 5600
        case .cloudy: return 6500
        }
    }
}

struct FocusMark: Equatable, Sendable {
    let normalizedPoint: CGPoint
    let disparity: Float
    let label: String
}

struct RenderParameters: Sendable {
    var captureMode: CaptureMode = .cinematicVideo
    var bokehEnabled: Bool = true
    var aperture: Float = 1.8
    var lutPreset: FilmLUTPreset = .tealOrange
    var lutIntensity: Float = 0.85
    var halationAmount: Float = 0.0
    var vignetteAmount: Float = 0.22
    var aspectRatio: AspectRatioPreset = .anamorphic239
    var burnAspectMask: Bool = true
    var focusTrackingMode: FocusTrackingMode = .rackManual
    var focusPeakingEnabled: Bool = false
    var zebraEnabled: Bool = false
    var showHistogram: Bool = true
    var rackDuration: Double = 1.2

    /// Maps aperture f-stop (f/1.4 ... f/16.0) to a Core Image variable blur radius.
    var effectiveBlurRadius: Double {
        guard bokehEnabled else { return 0.0 }
        let clamped = max(1.4, min(16.0, aperture))
        if clamped >= 14.0 { return 0.0 }
        // Inverse square-root curve feels natural like real iris blades.
        let t = (1.0 / clamped - 1.0 / 16.0) / (1.0 / 1.4 - 1.0 / 16.0)
        return Double(pow(t, 0.85) * 24.0)
    }
}

struct CapturedMediaItem: Identifiable, Hashable {
    enum MediaType: String, Hashable {
        case photo
        case video
    }

    let id: UUID
    let type: MediaType
    let localURL: URL
    let thumbnail: UIImage?
    let createdAt: Date
    let metadataSummary: String

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: CapturedMediaItem, rhs: CapturedMediaItem) -> Bool {
        lhs.id == rhs.id
    }
}
