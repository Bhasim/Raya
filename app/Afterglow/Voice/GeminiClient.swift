import Foundation

/// Gemini over its REST API (generateContent with function calling): only the recognised TEXT
/// is sent, never audio or camera images. The key goes in the `x-goog-api-key` header, never in
/// the URL, and is never logged.
struct GeminiClient: Sendable {
    /// A fast, stable text model with function calling on the free tier (checked in Google's
    /// model list, 2026-11-30). Changeable in the menu.
    static let defaultModel = "gemini-3.5-flash-lite"
    static let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/"

    let apiKey: String
    let model: String
    var timeout: TimeInterval = 12

    enum Failure: Error, Equatable {
        case badKey, rateLimited, timeout, offline, server(Int), badResponse
    }

    enum Reply: Equatable {
        case commands([RayaCommand])
        case text(String)
        case nothing
    }

    /// Letters, digits, dots and dashes only, so a model id can't change the request's path.
    static func safeModel(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !trimmed.isEmpty && trimmed.count <= 64 && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        return ok ? trimmed : defaultModel
    }

    func interpret(_ text: String, language: RayaLanguage) async throws -> Reply {
        guard let url = URL(string: Self.endpoint + Self.safeModel(model) + ":generateContent") else { throw Failure.badResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try Self.body(text: text, language: language)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw Failure.timeout
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed: throw Failure.offline
            default: throw Failure.server(error.errorCode)
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return try Self.parse(data)
        case 401, 403: throw Failure.badKey
        case 400:
            // An invalid key is documented as 400 in places (API_KEY_INVALID), as 401 in others.
            if String(decoding: data, as: UTF8.self).contains("API_KEY") { throw Failure.badKey }
            throw Failure.server(400)
        case 429: throw Failure.rateLimited
        default: throw Failure.server(status)
        }
    }

    // MARK: The request

    static func systemPrompt(_ language: RayaLanguage) -> String {
        """
        You are Raya, the voice assistant inside the Afterglow VR app on an iPhone in a headset. \
        The user speaks \(language.englishName). Turn the request into calls of the provided functions. \
        Window kinds: browser, media (photos and videos), files, games, places (environments), settings, music, home. \
        For WhatsApp, Instagram, YouTube, TikTok or Facebook call open_site. For another website the user names, call open_url \
        with its https address. To find something on the web, call search_web (it searches Google). For the time, the date or the weather, call \
        tell_time, tell_date or get_weather (with the city when one is named). To change how the screen in front looks \
        (flat, a soft curve, curved a little or a lot, or a large curved cinema of 100 to 140 degrees, there is no 360), call set_screen_shape. To make the video on the page fill the whole window (full screen) or go back, call set_fullscreen. Several functions may be called for one \
        request, in order. If the user asks a general question that no function answers, do not call a function: answer it \
        in \(language.englishName) in at most two short spoken sentences, without lists or markdown.
        """
    }

    static func functionDeclarations() -> [[String: Any]] {
        let kind: [String: Any] = ["type": "string", "enum": RayaCommand.kinds.map(\.rawValue), "description": "Which window"]
        // For close, minimize, resize and move, "current" is the window in front of the user.
        let kindOrCurrent: [String: Any] = ["type": "string", "enum": RayaCommand.kinds.map(\.rawValue) + ["current"],
                                            "description": "Which window; \"current\" when the user names none (\"this window\", \"it\")"]
        let onOff: [String: Any] = ["type": "boolean", "description": "true to turn on, false to turn off; leave out to toggle"]
        func fn(_ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
            var d: [String: Any] = ["name": name, "description": description]
            if !properties.isEmpty {
                d["parameters"] = ["type": "object", "properties": properties, "required": required]
            }
            return d
        }
        return [
            fn("open_window", "Open an app window, or bring it back if it is open", ["kind": kind], required: ["kind"]),
            fn("close_window", "Close an app window", ["kind": kindOrCurrent], required: ["kind"]),
            fn("minimize_window", "Minimize a window to the dock", ["kind": kindOrCurrent], required: ["kind"]),
            fn("restore_window", "Restore a minimized window", ["kind": kind], required: ["kind"]),
            fn("resize_window", "Make a window larger or smaller",
               ["kind": kindOrCurrent, "direction": ["type": "string", "enum": ["larger", "smaller"]]], required: ["kind", "direction"]),
            fn("move_window", "Move a window in front of the user, or turn it to their left or right",
               ["kind": kindOrCurrent, "to": ["type": "string", "enum": ["front", "left", "right"]]], required: ["kind"]),
            fn("recentre", "Re-arrange all windows in front of the user"),
            fn("go_home", "Show the home menu with all apps"),
            fn("open_url", "Open a web page in the browser", ["url": ["type": "string", "description": "An https address"]], required: ["url"]),
            fn("search_web", "Search the web in the browser", ["query": ["type": "string"]], required: ["query"]),
            fn("toggle_passthrough", "Show the real room through the camera, or the virtual scene", ["on": onOff]),
            fn("toggle_hands", "Show or hide the tracked hands", ["on": onOff]),
            fn("toggle_surfaces", "Show or hide the scanned room surfaces", ["on": onOff]),
            fn("open_site", "Open a social or video site in the browser",
               ["site": ["type": "string", "enum": RayaSite.allCases.map(\.rawValue)]], required: ["site"]),
            fn("set_screen_shape", "Shape the screen of the window in front: flat (the default), a soft, light or strong curve, or a curved cinema round the user",
               ["shape": ["type": "string", "enum": ["flat", "soft", "light", "strong", "cinema", "cinema_off"]],
                "degrees": ["type": "integer", "description": "For the cinema: how many degrees it spans, 100 to 140 in steps of 10"]], required: ["shape"]),
            fn("set_fullscreen", "Make the video of the page in front fill the whole window (full screen), or give the window back", ["on": onOff]),
            fn("tell_time", "Say the current time"),
            fn("tell_date", "Say today's date"),
            fn("get_weather", "Say the current weather", ["city": ["type": "string", "description": "A city name; leave out for the user's own city"]]),
        ]
    }

    static func body(text: String, language: RayaLanguage) throws -> Data {
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemPrompt(language)]]],
            "contents": [["role": "user", "parts": [["text": text]]]],
            "tools": [["functionDeclarations": functionDeclarations()]],
            "toolConfig": ["functionCallingConfig": ["mode": "AUTO"]],
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    // MARK: The reply

    /// The function calls in the first candidate, validated; unknown or invalid calls are
    /// dropped. At most three, so one sentence can't run a long script.
    static func parse(_ data: Data) throws -> Reply {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badResponse }
        guard let candidates = root["candidates"] as? [[String: Any]], let first = candidates.first else { return .nothing }
        let parts = (first["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        var commands: [RayaCommand] = []
        var sawCall = false
        var text = ""
        for part in parts {
            if let call = part["functionCall"] as? [String: Any], let name = call["name"] as? String {
                sawCall = true
                if let command = RayaCommand.from(name: name, args: call["args"] as? [String: Any] ?? [:]) { commands.append(command) }
            } else if let t = part["text"] as? String, part["thought"] as? Bool != true {
                text += t
            }
        }
        if !commands.isEmpty { return .commands(Array(commands.prefix(3))) }
        if sawCall { return .nothing }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? .nothing : .text(String(answer.prefix(320)))
    }
}
