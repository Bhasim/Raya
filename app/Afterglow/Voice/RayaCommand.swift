import Foundation

/// Raya's languages: what she listens for and speaks. Separate from the interface's language.
enum RayaLanguage: Int, CaseIterable, Sendable {
    case arabic = 0, german = 1, english = 2

    var localeID: String {
        switch self {
        case .arabic: "ar-SA"
        case .german: "de-DE"
        case .english: "en-US"
        }
    }

    var code: String {
        switch self {
        case .arabic: "ar"
        case .german: "de"
        case .english: "en"
        }
    }

    /// The language's own name, for menus.
    var name: String {
        switch self {
        case .arabic: "العربية"
        case .german: "Deutsch"
        case .english: "English"
        }
    }

    var englishName: String {
        switch self {
        case .arabic: "Arabic"
        case .german: "German"
        case .english: "English"
        }
    }
}

/// The websites with their own tiles in Home, opened as tabs in the browser.
enum RayaSite: String, CaseIterable, Sendable {
    case whatsapp, instagram, youtube, tiktok, facebook

    var url: URL {
        switch self {
        case .whatsapp: URL(string: "https://web.whatsapp.com/")!
        case .instagram: URL(string: "https://www.instagram.com/")!
        case .youtube: URL(string: "https://m.youtube.com/")!
        case .tiktok: URL(string: "https://www.tiktok.com/")!
        case .facebook: URL(string: "https://www.facebook.com/")!
        }
    }

    var name: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .instagram: "Instagram"
        case .youtube: "YouTube"
        case .tiktok: "TikTok"
        case .facebook: "Facebook"
        }
    }

    /// An SF Symbol for the tile: no company logos are drawn or shipped.
    var symbol: String {
        switch self {
        case .whatsapp: "message.fill"
        case .instagram: "camera.fill"
        case .youtube: "play.rectangle.fill"
        case .tiktok: "music.note"
        case .facebook: "person.2.fill"
        }
    }

    /// WhatsApp Web turns phones away, so its tab asks as Safari on a Mac.
    var wantsDesktop: Bool { self == .whatsapp }

    var host: String { url.host ?? "" }
}

/// What a spoken "this window" (no app named) can do, to the window the user is looking at.
enum RayaFrontAction: Equatable, Sendable {
    case close, minimize, larger, smaller, left, right
}

/// Everything Raya can do: a whitelist. Text from speech or from Gemini only ever becomes one of
/// these after validation; anything else is ignored.
enum RayaCommand: Equatable, Sendable {
    case open(WindowKind)
    case close(WindowKind)
    case minimize(WindowKind)
    case restore(WindowKind)
    case resize(WindowKind, larger: Bool)
    case move(WindowKind)
    /// A window turned round the user to the left or the right of where it hangs.
    case moveSide(WindowKind, left: Bool)
    case recentre
    case goHome
    case openURL(URL)
    case search(String)
    /// nil toggles; true or false sets.
    case passthrough(Bool?)
    case hands(Bool?)
    case surfaces(Bool?)
    case openSite(RayaSite)
    /// The window in front of the user: the one looked at, else the last opened.
    case front(RayaFrontAction)
    /// ChatGPT's or Gemini's own voice conversation, started through the user's Shortcut.
    case startAssistant(RayaAssistant)
    /// Answered by Raya herself: the time and date on the phone, the weather from Open-Meteo.
    case time
    case date
    case weather(String?)
    /// The shape of the screen in front (this fork): flat, a light or strong curve, or the cinema.
    case screen(ScreenShapeChoice)
    /// The page's video over the whole window, or back; nil toggles.
    case fullscreen(Bool?)

    /// The window kinds a command may name. The game controls belong to a running game.
    static let kinds: [WindowKind] = [.browser, .media, .files, .games, .places, .settings, .music, .home]
    static let maxQueryLength = 200
    static let maxURLLength = 2048

    /// A kind from its raw name, only from the whitelist.
    static func kind(_ value: Any?) -> WindowKind? {
        guard let name = (value as? String)?.trimmingCharacters(in: .whitespaces).lowercased(),
              let kind = WindowKind(rawValue: name), kinds.contains(kind) else { return nil }
        return kind
    }

    /// "current": the window in front of the user, when no app is named.
    static func isCurrent(_ value: Any?) -> Bool {
        (value as? String)?.trimmingCharacters(in: .whitespaces).lowercased() == "current"
    }

    /// Only https addresses with a host, no user name or password in them, of a sane length.
    static func safeURL(_ value: Any?) -> URL? {
        guard var text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.count <= maxURLLength, !text.contains(" ") else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              let host = components.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              components.user == nil, components.password == nil, let url = components.url else { return nil }
        return url
    }

    static func safeQuery(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.count <= maxQueryLength, !text.contains(where: { $0.isNewline }) else { return nil }
        return text
    }

    /// A place name: letters, spaces, dots, commas and dashes, at most 60 characters.
    static func safeCity(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 2, text.count <= 60,
              text.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" || $0 == "." || $0 == "," || $0 == "'" }) else { return nil }
        return text
    }

    static func optionalBool(_ value: Any?) -> Bool?? {
        if value == nil || value is NSNull { return .some(nil) }
        if let b = value as? Bool { return .some(b) }
        return nil   // present but not a boolean: invalid
    }

    /// A function call from Gemini, validated. nil for an unknown name or a bad argument.
    static func from(name: String, args: [String: Any]) -> RayaCommand? {
        switch name {
        case "open_window": return kind(args["kind"]).map { .open($0) }
        case "close_window":
            if isCurrent(args["kind"]) { return .front(.close) }
            return kind(args["kind"]).map { .close($0) }
        case "minimize_window":
            if isCurrent(args["kind"]) { return .front(.minimize) }
            return kind(args["kind"]).map { .minimize($0) }
        case "restore_window": return kind(args["kind"]).map { .restore($0) }
        case "resize_window":
            if isCurrent(args["kind"]), let d = args["direction"] as? String {
                switch d.lowercased() {
                case "larger": return .front(.larger)
                case "smaller": return .front(.smaller)
                default: return nil
                }
            }
            guard let k = kind(args["kind"]), let d = args["direction"] as? String else { return nil }
            switch d.lowercased() {
            case "larger": return .resize(k, larger: true)
            case "smaller": return .resize(k, larger: false)
            default: return nil
            }
        case "move_window":
            if isCurrent(args["kind"]) {
                switch (args["to"] as? String)?.lowercased() {
                case "left": return .front(.left)
                case "right": return .front(.right)
                default: return nil
                }
            }
            guard let k = kind(args["kind"]) else { return nil }
            switch (args["to"] as? String)?.lowercased() {
            case nil, "front", "here": return .move(k)
            case "left": return .moveSide(k, left: true)
            case "right": return .moveSide(k, left: false)
            default: return nil
            }
        case "recentre": return .recentre
        case "go_home": return .goHome
        case "open_url": return safeURL(args["url"]).map { .openURL($0) }
        case "search_web": return safeQuery(args["query"]).map { .search($0) }
        case "toggle_passthrough": return optionalBool(args["on"]).map { .passthrough($0) }
        case "toggle_hands": return optionalBool(args["on"]).map { .hands($0) }
        case "toggle_surfaces": return optionalBool(args["on"]).map { .surfaces($0) }
        case "open_site":
            guard let name = (args["site"] as? String)?.lowercased(), let site = RayaSite(rawValue: name) else { return nil }
            return .openSite(site)
        case "set_screen_shape":
            switch (args["shape"] as? String)?.lowercased() {
            case "flat": return .screen(.flat)
            case "light": return .screen(.light)
            case "strong": return .screen(.strong)
            case "soft": return .screen(.soft)
            case "cinema_off": return .screen(.cinemaOff)
            case "cinema":
                let degrees = (args["degrees"] as? NSNumber)?.intValue ?? ScreenShape.defaultCinema
                return .screen(.cinema(ScreenShape.clampDegrees(degrees)))
            default: return nil
            }
        case "set_fullscreen": return optionalBool(args["on"]).map { .fullscreen($0) }
        case "tell_time": return .time
        case "tell_date": return .date
        case "get_weather":
            if args["city"] == nil || args["city"] is NSNull { return .weather(nil) }
            guard let city = safeCity(args["city"]) else { return nil }
            return .weather(city)
        default: return nil
        }
    }

    /// The search address: Google's (this fork; the browser's own address bar uses DuckDuckGo).
    static func searchURL(_ query: String) -> URL? {
        // Escaped by hand: URLComponents leaves "&" and "+" in a query value as they are.
        // ASCII only: a non-ASCII letter left unescaped is not a valid percent-encoded query.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let escaped = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var c = URLComponents(string: "https://www.google.com/search")
        c?.percentEncodedQuery = "q=" + escaped
        return c?.url
    }
}
