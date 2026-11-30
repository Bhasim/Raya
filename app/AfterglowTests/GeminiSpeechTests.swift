import XCTest
@testable import Afterglow

/// Gemini's voice without a network: the request body, the voice and model whitelists, finding
/// the audio in a reply, and the WAV header.
final class GeminiSpeechTests: XCTestCase {
    // MARK: Helpers

    private func bytes(_ data: Data, _ range: Range<Int>) -> [UInt8] {
        let all: [UInt8] = Array(data)
        guard range.lowerBound >= 0, range.upperBound <= all.count else { return [] }
        return Array(all[range])
    }

    private func le16(_ data: Data, _ offset: Int) -> Int {
        let b: [UInt8] = bytes(data, offset..<(offset + 2))
        guard b.count == 2 else { return -1 }
        return Int(b[0]) | (Int(b[1]) << 8)
    }

    private func le32(_ data: Data, _ offset: Int) -> Int {
        let b: [UInt8] = bytes(data, offset..<(offset + 4))
        guard b.count == 4 else { return -1 }
        return Int(b[0]) | (Int(b[1]) << 8) | (Int(b[2]) << 16) | (Int(b[3]) << 24)
    }

    private func ascii(_ data: Data, _ offset: Int) -> String {
        String(decoding: bytes(data, offset..<(offset + 4)), as: UTF8.self)
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private let samplePCM = Data([0x01, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x10, 0x20])

    // MARK: The request

    func testBodyHasTheDocumentedKeysTheTextAndVoiceAndNoKey() throws {
        let data = try GeminiSpeech.body(text: "مرحبا, hello", voice: "Puck", model: "gemini-3.8-flash-tts")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(root.keys), ["model", "input", "response_format", "generation_config"])
        XCTAssertEqual(root["model"] as? String, "gemini-3.8-flash-tts")
        let input = try XCTUnwrap(root["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input.first?["type"] as? String, "user_input")
        let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, "مرحبا, hello")
        let format = try XCTUnwrap(root["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "audio")
        let config = try XCTUnwrap(root["generation_config"] as? [String: Any])
        let speech = try XCTUnwrap(config["speech_config"] as? [[String: Any]])
        XCTAssertEqual(speech.first?["voice"] as? String, "Puck")
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(raw.contains("key"))
        XCTAssertFalse(raw.contains("language"))
    }

    func testBodyLimitsTheTextAndCleansVoiceAndModel() throws {
        let long = String(repeating: "a", count: 1000)
        let data = try GeminiSpeech.body(text: long, voice: "Nobody", model: "../x?key=1")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["model"] as? String, GeminiSpeech.defaultModel)
        let input = try XCTUnwrap(root["input"] as? [[String: Any]])
        let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
        XCTAssertEqual((content.first?["text"] as? String)?.count, 600)
        let config = try XCTUnwrap(root["generation_config"] as? [String: Any])
        let speech = try XCTUnwrap(config["speech_config"] as? [[String: Any]])
        XCTAssertEqual(speech.first?["voice"] as? String, GeminiSpeech.defaultVoice)
    }

    func testEmptyTextFailsBeforeAnyRequest() async {
        let speech = GeminiSpeech(apiKey: "test", voice: "Kore")
        do {
            _ = try await speech.synthesize("   ")
            XCTFail("expected badAudio")
        } catch let failure as GeminiSpeech.Failure {
            XCTAssertEqual(failure, .badAudio)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testInitDefaults() {
        let speech = GeminiSpeech(apiKey: "k", voice: "Zephyr")
        XCTAssertEqual(speech.model, GeminiSpeech.defaultModel)
        XCTAssertEqual(speech.voice, "Zephyr")
        XCTAssertEqual(speech.timeout, 15, accuracy: 0.001)
    }

    // MARK: Whitelists

    func testSafeVoiceKeepsKnownNamesOnly() {
        XCTAssertEqual(GeminiSpeech.safeVoice("Puck"), "Puck")
        XCTAssertEqual(GeminiSpeech.safeVoice("Sulafat"), "Sulafat")
        XCTAssertEqual(GeminiSpeech.safeVoice("puck"), GeminiSpeech.defaultVoice)
        XCTAssertEqual(GeminiSpeech.safeVoice("Nobody"), GeminiSpeech.defaultVoice)
        XCTAssertEqual(GeminiSpeech.safeVoice(""), GeminiSpeech.defaultVoice)
    }

    func testSafeModelFollowsTheClientRule() {
        XCTAssertEqual(GeminiSpeech.safeModel("gemini-3.8-flash-tts"), "gemini-3.8-flash-tts")
        XCTAssertEqual(GeminiSpeech.safeModel("../../x?key=1"), GeminiSpeech.defaultModel)
        XCTAssertEqual(GeminiSpeech.safeModel(""), GeminiSpeech.defaultModel)
        XCTAssertEqual(GeminiSpeech.safeModel(String(repeating: "a", count: 65)), GeminiSpeech.defaultModel)
        XCTAssertEqual(GeminiSpeech.safeModel("models/gemini"), GeminiSpeech.defaultModel)
    }

    func testThirtyUniqueVoicesIncludingTheDefault() {
        XCTAssertEqual(GeminiSpeech.voices.count, 30)
        XCTAssertEqual(Set(GeminiSpeech.voices.map(\.name)).count, 30)
        XCTAssertTrue(GeminiSpeech.voices.contains(where: { $0.name == GeminiSpeech.defaultVoice }))
        XCTAssertTrue(GeminiSpeech.voices.allSatisfy { !$0.style.isEmpty && $0.id == $0.name })
    }

    // MARK: WAV

    func testWavHeaderFields() {
        let wav = GeminiSpeech.wav(fromPCM: samplePCM, sampleRate: 24000)
        XCTAssertEqual(wav.count, 44 + samplePCM.count)
        XCTAssertEqual(ascii(wav, 0), "RIFF")
        XCTAssertEqual(le32(wav, 4), 36 + samplePCM.count)
        XCTAssertEqual(ascii(wav, 8), "WAVE")
        XCTAssertEqual(ascii(wav, 12), "fmt ")
        XCTAssertEqual(le32(wav, 16), 16)
        XCTAssertEqual(le16(wav, 20), 1)          // PCM
        XCTAssertEqual(le16(wav, 22), 1)          // mono
        XCTAssertEqual(le32(wav, 24), 24000)      // sample rate
        XCTAssertEqual(le32(wav, 28), 48000)      // byte rate
        XCTAssertEqual(le16(wav, 32), 2)          // block align
        XCTAssertEqual(le16(wav, 34), 16)         // bits per sample
        XCTAssertEqual(ascii(wav, 36), "data")
        XCTAssertEqual(le32(wav, 40), samplePCM.count)
        XCTAssertEqual(Array(wav.suffix(samplePCM.count)), Array(samplePCM))
    }

    func testIsWAV() {
        XCTAssertTrue(GeminiSpeech.isWAV(GeminiSpeech.wav(fromPCM: samplePCM, sampleRate: 24000)))
        XCTAssertTrue(GeminiSpeech.isWAV(GeminiSpeech.wav(fromPCM: Data(), sampleRate: 24000)))
        XCTAssertFalse(GeminiSpeech.isWAV(samplePCM))
        XCTAssertFalse(GeminiSpeech.isWAV(Data()))
        XCTAssertFalse(GeminiSpeech.isWAV(Data(Array("RIFF".utf8))))
        XCTAssertFalse(GeminiSpeech.isWAV(Data(Array("RIFF0000AVI ".utf8))))
    }

    // MARK: The reply

    func testParseAudioFindsTheWavInStepsAndContent() throws {
        let wav = GeminiSpeech.wav(fromPCM: samplePCM, sampleRate: 24000)
        let response: [String: Any] = [
            "id": "abc",
            "steps": [
                ["type": "user_input", "content": [["type": "text", "text": "hello"]]],
                ["type": "model_output", "content": [
                    ["type": "audio", "mime_type": "audio/wav", "data": wav.base64EncodedString()],
                ]],
            ],
        ]
        XCTAssertEqual(try GeminiSpeech.parseAudio(try json(response)), wav)
    }

    func testParseAudioTakesTheLastAudioEntry() throws {
        let first = GeminiSpeech.wav(fromPCM: Data([1, 0]), sampleRate: 24000)
        let last = GeminiSpeech.wav(fromPCM: samplePCM, sampleRate: 24000)
        let response: [String: Any] = [
            "steps": [
                ["type": "model_output", "content": [["type": "audio", "data": first.base64EncodedString()]]],
                ["type": "model_output", "content": [["type": "audio", "data": last.base64EncodedString()]]],
            ],
        ]
        XCTAssertEqual(try GeminiSpeech.parseAudio(try json(response)), last)
    }

    func testParseAudioWrapsRawPCM() throws {
        let response: [String: Any] = [
            "steps": [["type": "model_output", "content": [
                ["type": "audio", "mime_type": "audio/l16", "data": samplePCM.base64EncodedString()],
            ]]],
        ]
        let audio = try GeminiSpeech.parseAudio(try json(response))
        XCTAssertTrue(GeminiSpeech.isWAV(audio))
        XCTAssertEqual(le32(audio, 24), 24000)
        XCTAssertEqual(le32(audio, 40), samplePCM.count)
        XCTAssertEqual(Array(audio.suffix(samplePCM.count)), Array(samplePCM))
    }

    func testParseAudioFallsBackToAnAudioMimeType() throws {
        let wav = GeminiSpeech.wav(fromPCM: samplePCM, sampleRate: 24000)
        let response: [String: Any] = [
            "candidates": [["content": ["parts": [
                ["inlineData": ["mimeType": "audio/wav", "data": wav.base64EncodedString()]],
            ]]]],
        ]
        XCTAssertEqual(try GeminiSpeech.parseAudio(try json(response)), wav)
    }

    func testParseAudioThrowsWithoutAudio() throws {
        let noAudio: [String: Any] = [
            "steps": [["type": "model_output", "content": [["type": "text", "text": "sorry"]]]],
        ]
        XCTAssertThrowsError(try GeminiSpeech.parseAudio(try json(noAudio))) { error in
            XCTAssertEqual(error as? GeminiSpeech.Failure, .badAudio)
        }
        XCTAssertThrowsError(try GeminiSpeech.parseAudio(Data("not json".utf8))) { error in
            XCTAssertEqual(error as? GeminiSpeech.Failure, .badAudio)
        }
        XCTAssertThrowsError(try GeminiSpeech.parseAudio(Data())) { error in
            XCTAssertEqual(error as? GeminiSpeech.Failure, .badAudio)
        }
    }

    func testParseAudioThrowsOnBadBase64() throws {
        let response: [String: Any] = [
            "steps": [["type": "model_output", "content": [["type": "audio", "data": "!!!not*base64!!!"]]]],
        ]
        XCTAssertThrowsError(try GeminiSpeech.parseAudio(try json(response))) { error in
            XCTAssertEqual(error as? GeminiSpeech.Failure, .badAudio)
        }
        let empty: [String: Any] = [
            "steps": [["type": "model_output", "content": [["type": "audio", "data": ""]]]],
        ]
        XCTAssertThrowsError(try GeminiSpeech.parseAudio(try json(empty))) { error in
            XCTAssertEqual(error as? GeminiSpeech.Failure, .badAudio)
        }
    }
}
