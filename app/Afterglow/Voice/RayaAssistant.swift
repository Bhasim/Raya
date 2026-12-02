import AppIntents
import Foundation

/// The phone's own voice assistants Raya can start (this fork): ChatGPT's voice conversation and
/// Gemini Live, through the user's own Shortcuts (no API, no key). Starting one brings its app to
/// the front; the user's Shortcuts automation "When ChatGPT/Gemini is opened" then runs
/// ReturnToRayaIntent, which brings Raya back while the conversation goes on in the background.
enum RayaAssistant: String, CaseIterable, Sendable {
    case chatgpt, gemini

    var name: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .gemini: "Gemini"
        }
    }

    /// The Shortcut the user makes once, with the assistant's own voice action in it.
    var defaultShortcut: String {
        switch self {
        case .chatgpt: "ChatGPT Voice"
        case .gemini: "Gemini Live"
        }
    }

    var symbol: String {
        switch self {
        case .chatgpt: "bubble.left.and.bubble.right.fill"
        case .gemini: "sparkles"
        }
    }

    var settingsKey: String { "raya.shortcut." + rawValue }

    /// The user's name for the Shortcut (gear menu), else the default.
    var shortcutName: String {
        let saved = UserDefaults.standard.string(forKey: settingsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultShortcut : saved
    }

    /// shortcuts://run-shortcut?name=…, Apple's documented way to run a Shortcut from an app.
    static func runURL(shortcut: String) -> URL? {
        let name = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else { return nil }
        var c = URLComponents()
        c.scheme = "shortcuts"
        c.host = "run-shortcut"
        c.queryItems = [URLQueryItem(name: "name", value: name)]
        return c.url
    }

    var runURL: URL? { Self.runURL(shortcut: shortcutName) }
}

/// The permission for the next "Return to Raya": set by Raya just before she starts an assistant,
/// taken by the intent. Without a fresh pass the intent does nothing, so opening ChatGPT by hand
/// on any other day is left alone (the "launch pass" of One Sec–style apps).
enum RayaAssistantPass {
    static let key = "raya.assistantPass"
    /// A pass older than this is stale.
    static let validSeconds: Double = 90
    /// How long the assistant gets to start its voice conversation before Raya comes back.
    static let settleSeconds: Double = 3

    static func arm(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
    }

    /// Takes the pass: true when there was a fresh one.
    static func consume(now: Date = Date()) -> Bool {
        let armedAt = UserDefaults.standard.double(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        return isValid(armedAt: armedAt, now: now.timeIntervalSince1970)
    }

    static func isValid(armedAt: Double, now: Double) -> Bool {
        armedAt > 0 && now >= armedAt && now - armedAt <= validSeconds
    }
}

/// The action the user's Shortcuts automation runs when ChatGPT or Gemini opens. It runs in the
/// background (iOS 26 IntentModes) and, only with a fresh pass, waits for the voice conversation
/// to start and brings Raya to the front, the pattern Apple documents with continueInForeground.
struct ReturnToRayaIntent: AppIntent {
    static var title: LocalizedStringResource { "Return to Raya" }
    static var description: IntentDescription { IntentDescription("Brings Raya back after it started a voice assistant.") }
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard RayaAssistantPass.consume() else { return .result() }
        try await Task.sleep(for: .seconds(RayaAssistantPass.settleSeconds))
        if systemContext.currentMode.canContinueInForeground {
            try await continueInForeground(alwaysConfirm: false)
        }
        return .result()
    }
}
