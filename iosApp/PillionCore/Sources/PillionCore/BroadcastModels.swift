import Foundation

/// User-selectable streaming priority preset for iOS NaviLite.
public enum StreamPreset: String, Codable, CaseIterable, Sendable {
    /// Maximizes FPS on Bluetooth Classic iAP2 (targets ~3.2-5.5 KB/frame, higher FPS ceiling).
    case performance
    /// Crisp map text + smooth panning (targets ~4.5-7.5 KB/frame, readability floor preserved).
    case balanced
    /// Prioritizes maximum street-name sharpness; drops FPS before lowering quality below sharp floor.
    case sharpness

    /// Minimum allowed JPEG budget (bytes) before throttling FPS instead of blurring text.
    /// Tuned against real Yamaha MT-07 (2025) rate-distortion logs so road labels stay legible
    /// while Performance trims busy 6.5-8.4 KB frames into the ~4.5-5.0 KB sweet spot.
    public var minFrameBudget: Int {
        switch self {
        case .performance: return 3_400
        case .balanced: return 4_400
        case .sharpness: return 5_400
        }
    }

    /// Maximum luma quantization scale percentage (higher = smaller/softer, 100 = baseline flat table).
    /// 190% ~ text-SSIM 0.83-0.86 (~4.7 KB dense map); 165% ~ 0.86-0.88; 135% ~ 0.89-0.92.
    public var maxLumaScalePct: Int {
        switch self {
        case .performance: return 190
        case .balanced: return 165
        case .sharpness: return 135
        }
    }

    /// Minimum IJG quality floor when running standard IJG / Apple ImageIO fallback.
    public var minStandardQuality: Int {
        switch self {
        case .performance: return 22
        case .balanced: return 30
        case .sharpness: return 42
        }
    }

    /// Link utilization target fraction (leaves headroom so iAP2 buffers stay shallow & low-latency).
    public var linkUtilization: Double {
        switch self {
        case .performance: return 0.92
        case .balanced: return 0.88
        case .sharpness: return 0.85
        }
    }
}

/// How the phone display is mapped onto the 480x240 (or 480x234) TFT panel.
public enum ScaleLayout: String, Codable, CaseIterable, Sendable {
    /// Landscape: center-crop 19.5:9 -> exact 2:1 (zero bars, +8.7% bigger text).
    /// Portrait: centered 2:1 horizontal map band (2.5x downscale instead of unreadable 10.9x).
    case fill
    /// Whole screen aspect-fit with 16-row MCU-aligned black bar (-7% bytes vs fractional bars).
    case fitMCU
    /// Always crop a centered 2:1 horizontal band (great for portrait-mounted phones).
    case portraitBand
}

/// JPEG codec selection with automatic hardware fallback.
public enum CodecPreference: String, Codable, CaseIterable, Sendable {
    /// Starts with Compact Turbo (flat luma DQT + optimized DHT), auto-falls back to Standard -> Apple on ACK timeout.
    case auto
    /// Standard IJG DQT + standard Annex-K DHT via libjpeg-turbo (matches Android Bitmap.compress structure).
    case standard
    /// Apple ImageIO CGImageDestination + metadata stripping.
    case apple
}

/// Active codec tier currently emitting frames.
public enum ActiveCodecTier: String, Codable, CaseIterable, Sendable {
    case compactTurbo
    case standardTurbo
    case appleImageIO

    public var shortLabel: String {
        switch self {
        case .compactTurbo: return "Turbo"
        case .standardTurbo: return "Std"
        case .appleImageIO: return "Apple"
        }
    }

    public func nextFallback() -> ActiveCodecTier? {
        switch self {
        case .compactTurbo: return .standardTurbo
        case .standardTurbo: return .appleImageIO
        case .appleImageIO: return nil
        }
    }
}

/// Live settings shared atomically between the iOS container app and `PillionBroadcast` extension.
public struct BroadcastSettingsSnapshot: Codable, Equatable, Sendable {
    public var maxFps: Int
    public var quality: Int // 10...80 (upper quality ceiling)
    public var preset: StreamPreset
    public var layout: ScaleLayout
    public var codec: CodecPreference
    public var disconnectAlertEnabled: Bool
    public var disconnectAlertSound: Bool

    public init(
        maxFps: Int = 20,
        quality: Int = 55,
        preset: StreamPreset = .balanced,
        layout: ScaleLayout = .fill,
        codec: CodecPreference = .auto,
        disconnectAlertEnabled: Bool = true,
        disconnectAlertSound: Bool = true
    ) {
        self.maxFps = min(max(maxFps, 1), 30)
        self.quality = min(max(quality, 10), 80)
        self.preset = preset
        self.layout = layout
        self.codec = codec
        self.disconnectAlertEnabled = disconnectAlertEnabled
        self.disconnectAlertSound = disconnectAlertSound
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawFps = try c.decodeIfPresent(Int.self, forKey: .maxFps) ?? 20
        let rawQ = try c.decodeIfPresent(Int.self, forKey: .quality) ?? 55
        self.maxFps = min(max(rawFps, 1), 30)
        self.quality = min(max(rawQ, 10), 80)
        self.preset = try c.decodeIfPresent(StreamPreset.self, forKey: .preset) ?? .balanced
        self.layout = try c.decodeIfPresent(ScaleLayout.self, forKey: .layout) ?? .fill
        self.codec = try c.decodeIfPresent(CodecPreference.self, forKey: .codec) ?? .auto
        self.disconnectAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .disconnectAlertEnabled) ?? true
        self.disconnectAlertSound = try c.decodeIfPresent(Bool.self, forKey: .disconnectAlertSound) ?? true
    }

    public static let fileName = "pillion-settings.json"

    public func write(to container: URL?) {
        guard let url = container?.appendingPathComponent(Self.fileName),
              let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func read(from container: URL?) -> BroadcastSettingsSnapshot? {
        guard let url = container?.appendingPathComponent(Self.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BroadcastSettingsSnapshot.self, from: data)
    }
}

/// Live telemetry snapshot written 1 Hz by the extension and read by the container app's HomeScreen.
public struct BroadcastStatsSnapshot: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case idle
        case waiting
        case connecting
        case streaming
        case paused
        case reconnecting
        case error
    }

    public var ts: Double
    public var phase: Phase
    public var fps: Double
    public var kbPerFrame: Double
    public var linkKBps: Double
    public var ackMs: Int
    public var encodeMs: Double
    public var effectiveQuality: Int
    public var codec: String
    public var transport: String
    public var dash: String
    public var availableMemMB: Int?
    public var error: String?

    public init(
        ts: Double = Date().timeIntervalSince1970,
        phase: Phase,
        fps: Double = 0,
        kbPerFrame: Double = 0,
        linkKBps: Double = 0,
        ackMs: Int = 0,
        encodeMs: Double = 0,
        effectiveQuality: Int = 40,
        codec: String = "Turbo",
        transport: String = "bike",
        dash: String = "480x240",
        availableMemMB: Int? = nil,
        error: String? = nil
    ) {
        self.ts = ts
        self.phase = phase
        self.fps = fps
        self.kbPerFrame = kbPerFrame
        self.linkKBps = linkKBps
        self.ackMs = ackMs
        self.encodeMs = encodeMs
        self.effectiveQuality = effectiveQuality
        self.codec = codec
        self.transport = transport
        self.dash = dash
        self.availableMemMB = availableMemMB
        self.error = error
    }

    public static let fileName = "pillion-stats.json"

    public func write(to container: URL?) {
        guard let url = container?.appendingPathComponent(Self.fileName),
              let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func read(from container: URL?) -> BroadcastStatsSnapshot? {
        guard let url = container?.appendingPathComponent(Self.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BroadcastStatsSnapshot.self, from: data)
    }
}
