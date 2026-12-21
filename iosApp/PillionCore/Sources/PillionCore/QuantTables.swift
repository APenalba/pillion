import Foundation

/// Natural (row-major) 8x8 JPEG quantization tables optimized for 480x240 navigation maps.
///
/// Standard Annex-K luma tables crush high spatial frequencies (fine street names & turn arrows)
/// much harder than low frequencies. Flattening the luma table (Annex-K^0.25 * mean^0.75) while
/// using a coarse chroma table cuts frame bytes by ~33-45% at equal text readability (text-SSIM).
public enum QuantTables {
    /// Flattened luma table (alpha = 0.25): preserves crisp road labels & arrows at ~4-6 KB/frame.
    public static let navLumaFlat: [UInt32] = [
        42, 38, 37, 42, 46, 53, 56, 58,
        39, 39, 40, 44, 47, 58, 58, 57,
        40, 40, 42, 46, 53, 57, 60, 57,
        40, 42, 45, 49, 56, 64, 63, 59,
        43, 45, 52, 57, 60, 68, 67, 62,
        46, 51, 57, 59, 63, 67, 68, 65,
        55, 59, 62, 64, 67, 69, 69, 66,
        61, 65, 65, 66, 68, 66, 67, 66,
    ]

    /// Coarse chroma table (IJG q15 equivalent): keeps route/map colors clean at minimal bit cost.
    public static let navChromaCoarse: [UInt32] = [
        57,  60,  80, 157, 255, 255, 255, 255,
        60,  70,  87, 220, 255, 255, 255, 255,
        80,  87, 187, 255, 255, 255, 255, 255,
        157, 220, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255,
    ]

    /// Medium chroma table (IJG q30 equivalent) used in Sharpness preset.
    public static let navChromaMedium: [UInt32] = [
        28,  30,  40,  78, 165, 165, 165, 165,
        30,  35,  43, 110, 165, 165, 165, 165,
        40,  43,  93, 165, 165, 165, 165, 165,
        78, 110, 165, 165, 165, 165, 165, 165,
        165, 165, 165, 165, 165, 165, 165, 165,
        165, 165, 165, 165, 165, 165, 165, 165,
        165, 165, 165, 165, 165, 165, 165, 165,
        165, 165, 165, 165, 165, 165, 165, 165,
    ]
}
