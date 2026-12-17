import Foundation
@testable import SesYazCore

/// Ровный тон — «речь» для тестов.
func tone(_ seconds: Double, amplitude: Float = 0.3) -> [Float] {
    (0..<PCM.sampleCount(seconds: seconds)).map { Float(sin(Double($0) * 0.05)) * amplitude }
}

func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: PCM.sampleCount(seconds: seconds))
}
