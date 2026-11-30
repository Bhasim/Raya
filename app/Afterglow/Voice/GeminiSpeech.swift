import Foundation

/// Gemini text-to-speech over its REST Interactions API, so Raya can answer in a Gemini voice.
/// Only the words to speak are sent. The key goes in the `x-goog-api-key` header, never in the
/// URL, and is never logged. The TTS models detect the language (Arabic, German, English) by
/// themselves, so there is no language parameter.
struct GeminiSpeech: Sendable {
    enum Failure: Error, Equatable {
        case badKey, rateLimited, timeout, offline, server(Int), badAudio
    }

    struct Voice: Sendable, Equatable, Identifiable {
        let name: String
        let style: String
        var id: String { name }
    }

    /// Checked in Google's docs, 2026-11-30. Changeable in the menu.
    static let defaultModel = "gemini-3.8-flash-tts"
    static let defaultVoice = "Kore"
    static let endpoint = "https://generativelanguage.googleapis.com/v1beta/interactions"
    /// Unary replies are 24 kHz mono 16-bit; headerless PCM is assumed to be the same.
    static let sampleRate = 24000
    /// The most characters sent in one request.
    static let maxCharacters = 600

    /// Google's 30 prebuilt voices with the style the docs give them.
    static let voices: [Voice] = [
        Voice(name: "Zephyr", style: "Bright"),
        Voice(name: "Puck", style: "Upbeat"),
        Voice(name: "Charon", style: "Informative"),
        Voice(name: "Kore", style: "Firm"),
        Voice(name: "Fenrir", style: "Excitable"),
        Voice(name: "Leda", style: "Youthful"),
        Voice(name: "Orus", style: "Firm"),
        Voice(name: "Aoede", style: "Breezy"),
        Voice(name: "Callirrhoe", style: "Easy-going"),
        Voice(name: "Autonoe", style: "Bright"),
        Voice(name: "Enceladus", style: "Breathy"),
        Voice(name: "Iapetus", style: "Clear"),
        Voice(name: "Umbriel", style: "Easy-going"),
        Voice(name: "Algieba", style: "Smooth"),
        Voice(name: "Despina", style: "Smooth"),
        Voice(name: "Erinome", style: "Clear"),
        Voice(name: "Algenib", style: "Gravelly"),
        Voice(name: "Rasalgethi", style: "Informative"),
        Voice(name: "Laomedeia", style: "Upbeat"),
        Voice(name: "Achernar", style: "Soft"),
        Voice(name: "Alnilam", style: "Firm"),
        Voice(name: "Schedar", style: "Even"),
        Voice(name: "Gacrux", style: "Mature"),
        Voice(name: "Pulcherrima", style: "Forward"),
        Voice(name: "Achird", style: "Friendly"),
        Voice(name: "Zubenelgenubi", style: "Casual"),
        Voice(name: "Vindemiatrix", style: "Gentle"),
        Voice(name: "Sadachbia", style: "Lively"),
        Voice(name: "Sadaltager", style: "Knowledgeable"),
        Voice(name: "Sulafat", style: "Warm"),
    ]

    let apiKey: String
    var voice: String
    var model: String
    var timeout: TimeInterval

    init(apiKey: String, voice: String, model: String = GeminiSpeech.defaultModel, timeout: TimeInterval = 15) {
        self.apiKey = apiKey
        self.voice = voice
        self.model = model
        self.timeout = timeout
    }

    /// The name if it is one of the prebuilt voices, else the default voice.
    static func safeVoice(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return voices.contains(where: { $0.name == trimmed }) ? trimmed : defaultVoice
    }

    /// Letters, digits, dots and dashes only, at most 64 characters (as in GeminiClient).
    static func safeModel(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !trimmed.isEmpty && trimmed.count <= 64 && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        return ok ? trimmed : defaultModel
    }

    /// A complete WAV file (RIFF header, 24 kHz, mono, 16-bit) ready for AVAudioPlayer.
    func synthesize(_ text: String) async throws -> Data {
        let words = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxCharacters))
        if words.isEmpty { throw Failure.badAudio }
        guard let url = URL(string: Self.endpoint) else { throw Failure.badAudio }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try Self.body(text: words, voice: voice, model: model)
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
        let status: Int = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return try Self.parseAudio(data)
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

    static func body(text: String, voice: String, model: String) throws -> Data {
        let words = String(text.prefix(maxCharacters))
        let textPart: [String: Any] = ["type": "text", "text": words]
        let input: [String: Any] = ["type": "user_input", "content": [textPart]]
        let speech: [String: Any] = ["voice": safeVoice(voice)]
        let body: [String: Any] = [
            "model": safeModel(model),
            "input": [input],
            "response_format": ["type": "audio"],
            "generation_config": ["speech_config": [speech]],
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    // MARK: The reply

    /// The audio bytes found in a response (base64-decoded); throws .badAudio when there are none.
    /// Searches the whole tree: the last `"type": "audio"` entry with a string `data` wins; an
    /// entry whose `mime_type`/`mimeType` mentions audio is the fallback. Headerless PCM is
    /// wrapped as WAV.
    static func parseAudio(_ response: Data) throws -> Data {
        guard let root = try? JSONSerialization.jsonObject(with: response) else { throw Failure.badAudio }
        var typed: [String: Any]? = nil
        var byMime: [String: Any]? = nil
        collectAudio(root, depth: 0, typed: &typed, byMime: &byMime)
        guard let entry = typed ?? byMime,
              let encoded = entry["data"] as? String,
              let bytes = decodeBase64(encoded),
              !bytes.isEmpty else { throw Failure.badAudio }
        if isWAV(bytes) { return bytes }
        let rate: Int = pcmRate(mimeType(of: entry)) ?? sampleRate
        return wav(fromPCM: bytes, sampleRate: rate)
    }

    private static func collectAudio(_ node: Any, depth: Int, typed: inout [String: Any]?, byMime: inout [String: Any]?) {
        if depth > 64 { return }
        if let dict = node as? [String: Any] {
            if dict["data"] is String {
                if let type = dict["type"] as? String, type == "audio" {
                    typed = dict
                } else if mimeType(of: dict).lowercased().contains("audio") {
                    byMime = dict
                }
            }
            // Sorted keys, so the search order does not depend on dictionary ordering.
            for key in dict.keys.sorted() {
                if let child = dict[key] {
                    collectAudio(child, depth: depth + 1, typed: &typed, byMime: &byMime)
                }
            }
        } else if let array = node as? [Any] {
            for child in array {
                collectAudio(child, depth: depth + 1, typed: &typed, byMime: &byMime)
            }
        }
    }

    private static func mimeType(of dict: [String: Any]) -> String {
        if let m = dict["mime_type"] as? String { return m }
        if let m = dict["mimeType"] as? String { return m }
        return ""
    }

    /// The `rate=` of an `audio/l16;rate=24000` style MIME type, if it is a sensible number.
    private static func pcmRate(_ mime: String) -> Int? {
        for piece in mime.lowercased().split(separator: ";") {
            let parts = piece.split(separator: "=", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "rate",
               let value = Int(parts[1].trimmingCharacters(in: .whitespaces)), value >= 8000, value <= 192000 {
                return value
            }
        }
        return nil
    }

    /// Standard or URL-safe base64, with or without padding; nil when it is not base64.
    private static func decodeBase64(_ string: String) -> Data? {
        var s = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder: Int = s.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { s += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: s)
    }

    // MARK: WAV

    /// Starts with "RIFF" and has "WAVE" at byte 8.
    static func isWAV(_ data: Data) -> Bool {
        let head: [UInt8] = Array(data.prefix(12))
        guard head.count == 12 else { return false }
        return head[0..<4].elementsEqual(Array("RIFF".utf8)) && head[8..<12].elementsEqual(Array("WAVE".utf8))
    }

    /// 16-bit signed little-endian mono PCM -> a WAV file (44-byte header). A trailing odd byte
    /// is dropped.
    static func wav(fromPCM pcm: Data, sampleRate: Int) -> Data {
        let samples: Data = pcm.count % 2 == 0 ? pcm : pcm.prefix(pcm.count - 1)
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let rate = UInt32(clamping: max(sampleRate, 1))
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let byteRate: UInt32 = rate &* UInt32(blockAlign)
        let dataSize = UInt32(clamping: samples.count)
        var out = Data()
        out.reserveCapacity(44 + samples.count)
        out.append(contentsOf: Array("RIFF".utf8))
        appendLE32(&out, 36 &+ dataSize)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        appendLE32(&out, 16)           // fmt chunk size
        appendLE16(&out, 1)            // PCM
        appendLE16(&out, channels)
        appendLE32(&out, rate)
        appendLE32(&out, byteRate)
        appendLE16(&out, blockAlign)
        appendLE16(&out, bitsPerSample)
        out.append(contentsOf: Array("data".utf8))
        appendLE32(&out, dataSize)
        out.append(samples)
        return out
    }

    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendLE32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
