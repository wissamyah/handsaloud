import SwiftUI
import simd

/// What Handsaloud is doing right now. Colour always means one of these.
enum Phase: String, CaseIterable, Equatable {
    case resting, listening, thinking, acting, speaking, asking, failed

    var title: String {
        switch self {
        case .resting: "Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .acting: "Working"
        case .speaking: "Speaking"
        case .asking: "Your call"
        case .failed: "Stopped"
        }
    }

    var color: Color {
        switch self {
        case .resting: Theme.tide
        case .listening, .speaking: Theme.arc
        case .thinking: Theme.iris
        case .acting: Theme.filament
        case .asking, .failed: Theme.flare
        }
    }
}

enum Theme {
    static let arc = Color(hex: 0x54D8FF)
    static let iris = Color(hex: 0x8E7CFF)
    static let filament = Color(hex: 0xFFB454)
    static let flare = Color(hex: 0xFF5C72)
    static let tide = Color(hex: 0x5B86F7)
    static let frost = Color(hex: 0xEAF4FF)
    static let abyss = Color(hex: 0x060A1C)

    /// The wide state word is the one expressive piece of type.
    static func word(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold).width(.expanded) }

    static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
