import UIKit

/// Aspecto de los subtítulos. Se guarda para todos los vídeos.
struct SubtitleStyle: Codable, Equatable {
    enum Size: String, Codable, CaseIterable {
        case tiny = "Muy pequeño", small = "Pequeño", normal = "Normal", large = "Grande", huge = "Muy grande"

        var points: CGFloat {
            switch self {
            case .tiny: 32
            case .small: 42
            case .normal: 52
            case .large: 64
            case .huge: 78
            }
        }

        /// Lo que entiende VLC: cuántas letras de este tamaño caben en el alto del vídeo.
        /// La pantalla del Apple TV mide 1080 puntos de alto.
        var vlcRelative: Int { Int((1080 / points).rounded()) }
    }

    enum Color: String, Codable, CaseIterable {
        case white = "Blanco", yellow = "Amarillo", gray = "Gris"

        var value: UIColor {
            switch self {
            case .white: .white
            case .yellow: UIColor(red: 1, green: 0.88, blue: 0.3, alpha: 1)
            // El blanco puro molesta a oscuras.
            case .gray: UIColor(white: 0.75, alpha: 1)
            }
        }
    }

    var size = Size.normal
    var color = Color.white

    private static let key = "subtitle-style"

    static func load(_ defaults: UserDefaults = .standard) -> SubtitleStyle {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SubtitleStyle.self, from: $0) } ?? SubtitleStyle()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

enum SubtitleDelay {
    static let step = 0.5
    static let limit = 60.0

    /// Positivo: los subtítulos salen más tarde.
    static func text(_ seconds: Double) -> String {
        if seconds == 0 { return "sin retraso" }
        let amount = abs(seconds).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "es")))
        return seconds > 0 ? "\(amount) s más tarde" : "\(amount) s antes"
    }
}
