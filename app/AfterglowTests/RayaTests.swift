import XCTest
@testable import Afterglow

/// Raya's understanding without a microphone or a network: the wake phrase, the commands matched
/// on the phone, the whitelist and validation of Gemini's function calls, and the request and
/// reply formats.
final class RayaTests: XCTestCase {
    // MARK: Normalising and the wake phrase

    func testNormalizingUnifiesArabicLettersAndDropsPunctuation() {
        XCTAssertEqual(RayaMatcher.normalize("أفتحْ  المتصفحَ!"), "افتح المتصفح")
        XCTAssertEqual(RayaMatcher.normalize("القائمة"), "القايمه")
        XCTAssertEqual(RayaMatcher.normalize("Öffne den Browser."), "offne den browser")
        XCTAssertEqual(RayaMatcher.normalize("Schließe die Musik"), "schliesse die musik")
        XCTAssertEqual(RayaMatcher.normalize("open youtube.com."), "open youtube.com")
    }

    func testTheWakePhraseIsFoundAndWhatFollowsIsTheCommand() {
        XCTAssertEqual(RayaMatcher.afterWake("يا رايا افتح المتصفح"), "افتح المتصفح")
        XCTAssertEqual(RayaMatcher.afterWake("يا رايه"), "")
        XCTAssertEqual(RayaMatcher.afterWake("Hey Raya, open the browser"), "open the browser")
        XCTAssertEqual(RayaMatcher.afterWake("hallo Raya öffne die Musik"), "offne die musik")
        // The last mention counts: what came before was not for Raya.
        XCTAssertEqual(RayaMatcher.afterWake("raya is nice hey raya close music"), "close music")
    }

    func testOrdinarySpeechDoesNotWakeRaya() {
        XCTAssertNil(RayaMatcher.afterWake("open the browser"))
        XCTAssertNil(RayaMatcher.afterWake("رفعنا الراية عاليا"))   // "flag", without "يا"
        XCTAssertNil(RayaMatcher.afterWake(""))
        XCTAssertNil(RayaMatcher.afterWake("Rayan, open it"))
    }

    // MARK: Commands on the phone

    func testArabicCommands() {
        XCTAssertEqual(RayaMatcher.match("افتح المتصفح"), .open(.browser))
        XCTAssertEqual(RayaMatcher.match("أغلق الموسيقى"), .close(.music))
        XCTAssertEqual(RayaMatcher.match("كبر المتصفح"), .resize(.browser, larger: true))
        XCTAssertEqual(RayaMatcher.match("صغر الصور"), .resize(.media, larger: false))
        XCTAssertEqual(RayaMatcher.match("ابحث عن قطط لطيفة"), .search("قطط لطيفه"))
        XCTAssertEqual(RayaMatcher.match("الإعدادات"), .open(.settings))
        XCTAssertEqual(RayaMatcher.match("الشاشة الرئيسية"), .goHome)
        XCTAssertEqual(RayaMatcher.match("أطفئ الكاميرا"), .passthrough(false))
        XCTAssertEqual(RayaMatcher.match("اظهر اليدين"), .hands(true))
    }

    func testGermanAndEnglishCommands() {
        XCTAssertEqual(RayaMatcher.match("Öffne den Browser"), .open(.browser))
        XCTAssertEqual(RayaMatcher.match("Schließe die Einstellungen"), .close(.settings))
        XCTAssertEqual(RayaMatcher.match("mach den Browser größer"), .resize(.browser, larger: true))
        XCTAssertEqual(RayaMatcher.match("suche nach Wetter Berlin"), .search("wetter berlin"))
        XCTAssertEqual(RayaMatcher.match("open music"), .open(.music))
        XCTAssertEqual(RayaMatcher.match("minimize the browser"), .minimize(.browser))
        XCTAssertEqual(RayaMatcher.match("bring the browser here"), .move(.browser))
        XCTAssertEqual(RayaMatcher.match("recenter"), .recentre)
        XCTAssertEqual(RayaMatcher.match("hide hands"), .hands(false))
        XCTAssertEqual(RayaMatcher.match("surfaces"), .surfaces(nil))
        XCTAssertEqual(RayaMatcher.match("open youtube.com"), .openURL(URL(string: "https://youtube.com")!))
    }

    func testUnclearSpeechGoesToGemini() {
        XCTAssertNil(RayaMatcher.match(""))
        XCTAssertNil(RayaMatcher.match("what's the weather like tomorrow"))
        XCTAssertNil(RayaMatcher.match("open the browser and the music"))   // two windows: Gemini decides
        XCTAssertNil(RayaMatcher.match("شغل لي فيلم مضحك على يوتيوب"))
    }

    // MARK: Gemini's calls, validated

    func testValidCallsBecomeCommands() {
        XCTAssertEqual(RayaCommand.from(name: "open_window", args: ["kind": "browser"]), .open(.browser))
        XCTAssertEqual(RayaCommand.from(name: "resize_window", args: ["kind": "media", "direction": "smaller"]), .resize(.media, larger: false))
        XCTAssertEqual(RayaCommand.from(name: "go_home", args: [:]), .goHome)
        XCTAssertEqual(RayaCommand.from(name: "open_url", args: ["url": "https://example.com/a?b=1"]), .openURL(URL(string: "https://example.com/a?b=1")!))
        XCTAssertEqual(RayaCommand.from(name: "open_url", args: ["url": "wikipedia.org"]), .openURL(URL(string: "https://wikipedia.org")!))
        XCTAssertEqual(RayaCommand.from(name: "search_web", args: ["query": "  cats  "]), .search("cats"))
        XCTAssertEqual(RayaCommand.from(name: "toggle_passthrough", args: [:]), .passthrough(nil))
        XCTAssertEqual(RayaCommand.from(name: "toggle_hands", args: ["on": false]), .hands(false))
    }

    func testAnythingOffTheWhitelistIsRefused() {
        XCTAssertNil(RayaCommand.from(name: "delete_everything", args: [:]))
        XCTAssertNil(RayaCommand.from(name: "open_window", args: [:]))
        XCTAssertNil(RayaCommand.from(name: "open_window", args: ["kind": "gameControls"]))
        XCTAssertNil(RayaCommand.from(name: "open_window", args: ["kind": "terminal"]))
        XCTAssertNil(RayaCommand.from(name: "open_window", args: ["kind": 3]))
        XCTAssertNil(RayaCommand.from(name: "resize_window", args: ["kind": "browser", "direction": "huge"]))
        XCTAssertNil(RayaCommand.from(name: "toggle_hands", args: ["on": "yes"]))
    }

    func testOnlySafeHttpsAddressesOpen() {
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "http://example.com"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "javascript:alert(1)"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "file:///etc/passwd"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "https://user:pw@example.com"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "https://localhost"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "https://exa mple.com"]))
        XCTAssertNil(RayaCommand.from(name: "open_url", args: ["url": "https://" + String(repeating: "a", count: 3000) + ".com"]))
        XCTAssertNil(RayaCommand.from(name: "search_web", args: ["query": ""]))
        XCTAssertNil(RayaCommand.from(name: "search_web", args: ["query": String(repeating: "x", count: 201)]))
    }

    func testTheSearchAddressIsEscaped() {
        let url = RayaCommand.searchURL("cats & dogs")
        XCTAssertEqual(url?.host, "duckduckgo.com")
        XCTAssertEqual(URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "cats & dogs")
    }

    // MARK: The request and the reply

    func testTheRequestCarriesTheTextAndTheFunctionsButNoKey() throws {
        let data = try GeminiClient.body(text: "open the browser", language: .arabic)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        let declarations = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        let names = Set(declarations.compactMap { $0["name"] as? String })
        XCTAssertEqual(names, ["open_window", "close_window", "minimize_window", "restore_window", "resize_window", "move_window",
                               "recentre", "go_home", "open_url", "search_web", "toggle_passthrough", "toggle_hands", "toggle_surfaces"])
        // Every declared function is one the validator accepts.
        for name in names where name != "open_url" && name != "search_web" && name != "resize_window" {
            XCTAssertNotNil(RayaCommand.from(name: name, args: ["kind": "browser"]), name)
        }
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("open the browser"))
        XCTAssertTrue(text.contains("Arabic"))
        XCTAssertFalse(text.lowercased().contains("api-key"))
    }

    func testAModelIdCannotChangeThePath() {
        XCTAssertEqual(GeminiClient.safeModel("gemini-3.6-flash"), "gemini-3.6-flash")
        XCTAssertEqual(GeminiClient.safeModel("../../x?key=1"), GeminiClient.defaultModel)
        XCTAssertEqual(GeminiClient.safeModel(""), GeminiClient.defaultModel)
    }

    func testRepliesAreParsedAndFiltered() throws {
        let calls = #"""
        {"candidates":[{"content":{"role":"model","parts":[
          {"functionCall":{"id":"a1","name":"open_window","args":{"kind":"music"}}},
          {"functionCall":{"id":"a2","name":"format_disk","args":{}}},
          {"functionCall":{"id":"a3","name":"search_web","args":{"query":"weather"}}}]}}]}
        """#
        XCTAssertEqual(try GeminiClient.parse(Data(calls.utf8)), .commands([.open(.music), .search("weather")]))

        let onlyBad = #"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"open_window","args":{"kind":"x"}}}]}}]}"#
        XCTAssertEqual(try GeminiClient.parse(Data(onlyBad.utf8)), .nothing)

        let text = #"{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"It is noon."}]}}]}"#
        XCTAssertEqual(try GeminiClient.parse(Data(text.utf8)), .text("It is noon."))

        XCTAssertEqual(try GeminiClient.parse(Data(#"{"candidates":[]}"#.utf8)), .nothing)
        XCTAssertThrowsError(try GeminiClient.parse(Data("not json".utf8)))
    }

    func testAtMostThreeCommandsRun() throws {
        let part = #"{"functionCall":{"name":"go_home","args":{}}}"#
        let json = #"{"candidates":[{"content":{"parts":["# + Array(repeating: part, count: 5).joined(separator: ",") + "]}}]}"
        guard case .commands(let commands) = try GeminiClient.parse(Data(json.utf8)) else { return XCTFail("no commands") }
        XCTAssertEqual(commands.count, 3)
    }

    func testTheKeyIsCleanedBeforeItIsStored() {
        XCTAssertEqual(RayaKeyStore.clean("  AIzaSyExample123 \n"), "AIzaSyExample123")
        XCTAssertNil(RayaKeyStore.clean("   "))
        XCTAssertNil(RayaKeyStore.clean("two words"))
    }

    func testEveryCommandHasASpokenConfirmationInEveryLanguage() {
        let commands: [RayaCommand] = [.open(.browser), .close(.music), .minimize(.media), .restore(.files), .resize(.games, larger: true),
                                       .move(.places), .recentre, .goHome, .openURL(URL(string: "https://a.com")!), .search("x"),
                                       .passthrough(nil), .hands(false), .surfaces(true)]
        for language in RayaLanguage.allCases {
            for command in commands { XCTAssertFalse(RayaPhrases.done(command, language).isEmpty) }
        }
    }
}
