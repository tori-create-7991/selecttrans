import Foundation

/// Static configuration. The active model is chosen at runtime via ModelStore.
enum Config {
    /// Defaults until the user picks in Settings. Translation favors speed,
    /// proofreading favors quality.
    static let defaultModel = "gemini-2.5-flash-lite"
    static let defaultProofreadModel = "gemini-2.5-flash"

    static let geminiEndpoint = "https://generativelanguage.googleapis.com/v1beta/models"
    static let keychainService = "com.ryo.selecttrans"
    /// Pre-rename service id, kept only so `KeychainStore` can migrate items
    /// saved before the `com.ryo.nanimini` -> `com.ryo.selecttrans` rename.
    static let legacyKeychainService = "com.ryo.nanimini"
}
