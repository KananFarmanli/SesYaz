import Foundation

/// Ошибка с готовым текстом для пользователя.
struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
