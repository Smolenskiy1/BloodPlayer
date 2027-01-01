import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - App Theme (System / Dark / Light)

enum AppTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Адаптивная"
        case .dark: return "Тёмная"
        case .light: return "Светлая"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

// MARK: - Blood Obsidian / Warm Porcelain Color Palette

enum Palette {
    private static func adaptive(dark: UInt32, darkAlpha: CGFloat = 1.0, light: UInt32, lightAlpha: CGFloat = 1.0) -> Color {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .light {
                return UIColor(hex: light, alpha: lightAlpha)
            }
            return UIColor(hex: dark, alpha: darkAlpha)
        })
        #else
        return Color(hex: dark, alpha: Double(darkAlpha))
        #endif
    }

    // Backgrounds (matched to macOS/Windows kit.blood BACK = #0A0708, SIDE_BG = #070505, BAR_BG = #0E0A0B, RAISED = #171213)
    static let background = adaptive(dark: 0x0A0708, light: 0xF7F4F5)
    static let sidebarBackground = adaptive(dark: 0x070505, light: 0xEFEAEC)
    static let barBackground = adaptive(dark: 0x0E0A0B, light: 0xFBF9FA)
    static let backgroundAlt = adaptive(dark: 0x110D0E, light: 0xF0EBED)
    static let secondaryBackground = adaptive(dark: 0x1A1012, light: 0xEFE8EA)
    static let raisedSurface = adaptive(dark: 0x171213, light: 0xFFFFFF)
    static let coverPlaceholder = adaptive(dark: 0x1D1617, light: 0xE9E2E4)

    // Surfaces
    static let surface = adaptive(dark: 0xFFFFFF, darkAlpha: 0.06, light: 0x000000, lightAlpha: 0.05)
    static let surfaceSubtle = adaptive(dark: 0xFFFFFF, darkAlpha: 0.05, light: 0x000000, lightAlpha: 0.03)
    static let surfaceElevated = adaptive(dark: 0xFFFFFF, darkAlpha: 0.09, light: 0x000000, lightAlpha: 0.07)
    static let surfaceActive = adaptive(dark: 0xFFFFFF, darkAlpha: 0.16, light: 0x000000, lightAlpha: 0.12)
    static let surfaceBorder = adaptive(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0x000000, lightAlpha: 0.09)

    // Text
    static let text = adaptive(dark: 0xF6F0F0, light: 0x181214)
    static let dim = adaptive(dark: 0xB5AAAC, light: 0x5E5356)
    static let faint = adaptive(dark: 0x8B7F81, light: 0x8C8083)

    // Brand Accents
    static let blood = Color(hex: 0xE0122F)
    static let bright = Color(hex: 0xFF3550)
    static let pressed = Color(hex: 0xB80D24)
    static let deepWine = Color(hex: 0x4A0612)

    // Semantic Status & Badges (unified with desktop kit.blood)
    static let success = Color(hex: 0x22C55E)
    static let flacBg = Color(hex: 0x16A34A)
    static let flacFg = Color(hex: 0xD8FFE6)
    static let explicitBg = adaptive(dark: 0xFFFFFF, darkAlpha: 0.24, light: 0x000000, lightAlpha: 0.14)

    // Special Accents
    static let waveLinkTop = Color(hex: 0x2A6BFF)
    static let waveLinkBottom = Color(hex: 0x16123A)

    static let waveYMTop = Color(hex: 0xFF3B1F)
    static let waveYMBottom = Color(hex: 0xFFB800)

    static let ymLikedTop = Color(hex: 0xFFD426)
    static let ymLikedBottom = Color(hex: 0x6E4700)
    static let ymLikedIcon = Color(hex: 0x16120C)

    // Gradients
    static let likedGradient = LinearGradient(
        colors: [bright, deepWine],
        startPoint: .top,
        endPoint: .bottom
    )

    static let waveLinkGradient = LinearGradient(
        colors: [waveLinkTop, waveLinkBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static let waveYMGradient = LinearGradient(
        colors: [waveYMTop, waveYMBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static let ymLikedGradient = LinearGradient(
        colors: [ymLikedTop, ymLikedBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static func pageHeaderGradient(tint: Color) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(0.46), location: 0.0),
                .init(color: tint.opacity(0.28), location: 0.35),
                .init(color: tint.opacity(0.10), location: 0.72),
                .init(color: background, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func waveHeaderTint(for mode: WaveMode) -> Color {
        switch mode {
        case .link: return Color(hex: 0x1E40AF)        // Matches macOS page.blood WAVE blue
        case .yandexMusic: return Color(hex: 0xD9480F) // Matches macOS page.blood YM wave orange-red
        }
    }

    static let likedHeaderTint = Color(hex: 0x8A0A1E)
    static let homeHeaderTint = Color(hex: 0x4A0D18)

    // MARK: - Unified Geometry Tokens
    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let xl: CGFloat = 20
    }

    // MARK: - Unified Typography (Native SF Pro UI + Expressive Display)
    enum Typography {
        static func heroTitle(_ size: CGFloat = 34) -> Font {
            .system(size: size, weight: .bold, design: .serif)
        }
        static let sectionTitle = Font.system(size: 22, weight: .semibold)
        static let rowTitle = Font.system(size: 16, weight: .regular)
        static let rowSubtitle = Font.system(size: 14, weight: .regular)
        static let caption = Font.system(size: 12, weight: .medium)
        static let timer = Font.system(size: 13, weight: .regular).monospacedDigit()
    }
}

// MARK: - Hex Initializers

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

#if canImport(UIKit)
extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }

    /// Computes a saturated dominant tint color suitable for playlist headers.
    func dominantAccentColor() -> Color {
        guard let cgImage = Self.makeSinglePixelImage(from: self) else {
            return Palette.blood
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Palette.blood
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private static func makeSinglePixelImage(from color: UIColor) -> CGImage? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        let img = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return img.cgImage
    }
}

extension UIImage {
    /// Extracts a balanced dominant color from a small downsampled copy of the image.
    func extractDominantColor() -> Color {
        guard let cgImage = self.cgImage else { return Palette.blood }
        let width = 16
        let height = 16
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Palette.blood
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rSum = 0.0
        var gSum = 0.0
        var bSum = 0.0
        var weightSum = 0.0

        for i in stride(from: 0, to: raw.count, by: 4) {
            let r = Double(raw[i]) / 255.0
            let g = Double(raw[i + 1]) / 255.0
            let b = Double(raw[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
            // Favor vibrant pixels over pure black/white
            let weight = 0.25 + sat * 1.5
            rSum += r * weight
            gSum += g * weight
            bSum += b * weight
            weightSum += weight
        }

        guard weightSum > 0 else { return Palette.blood }
        return Color(
            red: min(1, max(0, rSum / weightSum)),
            green: min(1, max(0, gSum / weightSum)),
            blue: min(1, max(0, bSum / weightSum))
        )
    }
}
#endif

// MARK: - Formatting Helpers

enum Formatters {
    static func duration(_ ms: Int) -> String {
        let totalSeconds = max(0, ms / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    static func timeSeconds(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func totalDuration(_ ms: Int) -> String {
        let totalMinutes = max(0, ms / 60_000)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours) ч \(minutes) мин"
        }
        return "\(minutes) мин"
    }

    static func tracksCount(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 {
            return "\(count) трек"
        } else if (2...4).contains(mod10) && !(12...14).contains(mod100) {
            return "\(count) трека"
        }
        return "\(count) треков"
    }

    static func byteSize(_ bytes: Int64) -> String {
        let kb: Double = 1024
        let mb: Double = 1024 * 1024
        let gb: Double = 1024 * 1024 * 1024
        let b = Double(max(0, bytes))
        if b < mb {
            return String(format: "%.0f КБ", b / kb)
        } else if b < gb {
            return String(format: "%.1f МБ", b / mb)
        } else {
            return String(format: "%.2f ГБ", b / gb)
        }
    }
}
