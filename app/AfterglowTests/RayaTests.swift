import XCTest
import simd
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

    func testMoreWaysTheNameIsWritten() {
        XCTAssertEqual(RayaMatcher.afterWake("يارا افتح المتصفح"), "افتح المتصفح")
        XCTAssertEqual(RayaMatcher.afterWake("يا ريا"), "")
    }

    func testHerNameAsThePhoneWroteIt() {
        // The second phone round's diagnostic log: "‏راية" alone (with a right-to-left mark).
        XCTAssertEqual(RayaMatcher.afterWake("\u{200F}راية"), "")
        XCTAssertEqual(RayaMatcher.afterWake("\u{200F}يا راية"), "")
        XCTAssertEqual(RayaMatcher.afterWake("راية افتح الصور"), "افتح الصور")
        // One letter off after "يا" / "hey".
        XCTAssertEqual(RayaMatcher.afterWake("يا رايع افتح المتصفح"), "افتح المتصفح")
        XCTAssertEqual(RayaMatcher.afterWake("hey rayo open music"), "open music")
        XCTAssertNil(RayaMatcher.afterWake("يا رب"))
        XCTAssertEqual(RayaMatcher.editDistance("رايع", "رايا"), 1)
    }

    func testWindowsMoveLeftAndRight() {
        XCTAssertEqual(RayaMatcher.match("حرك المتصفح يمين"), .moveSide(.browser, left: false))
        XCTAssertEqual(RayaMatcher.match("الصور على الشمال"), .moveSide(.media, left: true))
        XCTAssertEqual(RayaMatcher.match("move the browser left"), .moveSide(.browser, left: true))
        XCTAssertEqual(RayaCommand.from(name: "move_window", args: ["kind": "music", "to": "right"]), .moveSide(.music, left: false))
        XCTAssertEqual(RayaCommand.from(name: "move_window", args: ["kind": "music"]), .move(.music))
        XCTAssertNil(RayaCommand.from(name: "move_window", args: ["kind": "music", "to": "up"]))
    }

    func testOpenAndSearchIsDoneHere() {
        XCTAssertEqual(RayaMatcher.match("افتح المتصفح وابحث عن قطط"), .search("قطط"))
        XCTAssertEqual(RayaMatcher.match("open the browser and search for cats"), .search("cats"))
        XCTAssertEqual(RayaMatcher.match("öffne den Browser und suche Katzen"), .search("katzen"))
        XCTAssertEqual(RayaMatcher.match("افتح جوجل وابحث لي في جوجل عن صور القطط"), .search("صور القطط"))
        XCTAssertEqual(RayaMatcher.match("ابحث في جوجل عن قطط"), .search("قطط"))
        XCTAssertEqual(RayaMatcher.match("open google and search for cats"), .search("cats"))
        XCTAssertEqual(RayaMatcher.match("افتح جوجل"), .openURL(URL(string: "https://www.google.com")!))
    }

    func testTheAssistantsAreStartedByName() {
        XCTAssertEqual(RayaMatcher.match("شغلي شات جي بي تي"), .startAssistant(.chatgpt))
        XCTAssertEqual(RayaMatcher.match("افتح ChatGPT"), .startAssistant(.chatgpt))
        XCTAssertEqual(RayaMatcher.match("كلمي جيميني"), .startAssistant(.gemini))
        XCTAssertEqual(RayaMatcher.match("افتحي الجيميناي"), .startAssistant(.gemini))
        XCTAssertEqual(RayaMatcher.match("جيمي ناي"), .startAssistant(.gemini))
        XCTAssertEqual(RayaMatcher.match("talk to Gemini"), .startAssistant(.gemini))
        XCTAssertEqual(RayaMatcher.match("starte Gemini"), .startAssistant(.gemini))
        // A search that mentions one stays a search.
        XCTAssertEqual(RayaMatcher.match("ابحث في جوجل عن جيميني"), .search("جيميني"))
    }

    func testTheReturnPassAndTheShortcutAddress() {
        XCTAssertTrue(RayaAssistantPass.isValid(armedAt: 100, now: 150))
        XCTAssertFalse(RayaAssistantPass.isValid(armedAt: 100, now: 100 + RayaAssistantPass.validSeconds + 1))
        XCTAssertFalse(RayaAssistantPass.isValid(armedAt: 0, now: 50))
        XCTAssertFalse(RayaAssistantPass.isValid(armedAt: 200, now: 100))
        XCTAssertEqual(RayaAssistant.runURL(shortcut: "ChatGPT Voice")?.absoluteString, "shortcuts://run-shortcut?name=ChatGPT%20Voice")
        XCTAssertEqual(RayaAssistant.runURL(shortcut: "جيميني")?.scheme, "shortcuts")
        XCTAssertNil(RayaAssistant.runURL(shortcut: "  "))
    }

    func testOtherTwoActionsStillGoToGeminiWhole() {
        XCTAssertNil(RayaMatcher.match("افتح المتصفح وكبره"))
        XCTAssertNil(RayaMatcher.match("close the browser and open music"))
        XCTAssertNil(RayaMatcher.match("schließe den Browser und öffne die Musik"))
    }

    func testMoreWordsForClosingAndResizing() {
        // The owner's headset round: "أغلق النافذة" worked, "أقفل" and "سكر" did not.
        for phrase in ["اقفل", "أقفل", "سكر", "سكّر", "اغلق النافذة", "أقفل النافذة", "سكرها", "اغلقها", "اقفله", "close the window", "close it",
                       "schließe das Fenster", "شيل النافذة", "وسكر"] {
            XCTAssertEqual(RayaMatcher.match(phrase), .front(.close), phrase)
        }
        XCTAssertEqual(RayaMatcher.match("اقفل المتصفح"), .close(.browser))
        // ق as a hard g, as recognition writes it (the fifth phone round).
        XCTAssertEqual(RayaMatcher.match("اكفلي المتصفح"), .close(.browser))
        XCTAssertEqual(RayaMatcher.match("اجفل الموسيقى"), .close(.music))
        XCTAssertEqual(RayaMatcher.match("سكر الموسيقى"), .close(.music))
        XCTAssertEqual(RayaMatcher.match("كبرها"), .front(.larger))
        XCTAssertEqual(RayaMatcher.match("صغر النافذة"), .front(.smaller))
        XCTAssertEqual(RayaMatcher.match("make it bigger"), .front(.larger))
        XCTAssertEqual(RayaMatcher.match("حرك النافذة يسار"), .front(.left))
        XCTAssertEqual(RayaMatcher.match("وريني الصور"), .open(.media))
        XCTAssertEqual(RayaMatcher.match("افتحلي المتصفح"), .open(.browser))
        XCTAssertEqual(RayaMatcher.match("حط المتصفح على اليمين"), .moveSide(.browser, left: false))
    }

    func testFrontWindowCallsFromGemini() {
        XCTAssertEqual(RayaCommand.from(name: "close_window", args: ["kind": "current"]), .front(.close))
        XCTAssertEqual(RayaCommand.from(name: "resize_window", args: ["kind": "current", "direction": "smaller"]), .front(.smaller))
        XCTAssertEqual(RayaCommand.from(name: "move_window", args: ["kind": "current", "to": "left"]), .front(.left))
        XCTAssertNil(RayaCommand.from(name: "move_window", args: ["kind": "current"]))
        XCTAssertNil(RayaCommand.from(name: "open_window", args: ["kind": "current"]))
    }

    func testTimeDateWeatherAndSites() {
        XCTAssertEqual(RayaMatcher.match("كم الساعة"), .time)
        XCTAssertEqual(RayaMatcher.match("what time is it"), .time)
        XCTAssertEqual(RayaMatcher.match("ما تاريخ اليوم"), .date)
        XCTAssertEqual(RayaMatcher.match("كم درجة الحرارة"), .weather(nil))
        XCTAssertEqual(RayaMatcher.match("wie ist das Wetter"), .weather(nil))
        XCTAssertNil(RayaMatcher.match("الطقس في القاهرة"))   // a city: Gemini reads it
        XCTAssertEqual(RayaMatcher.match("افتح واتساب"), .openSite(.whatsapp))
        XCTAssertEqual(RayaMatcher.match("يوتيوب"), .openSite(.youtube))
        XCTAssertEqual(RayaMatcher.match("open instagram"), .openSite(.instagram))
        XCTAssertEqual(RayaMatcher.match("ابحث عن اخبار اليوم"), .search("اخبار اليوم"))
        XCTAssertEqual(RayaCommand.from(name: "get_weather", args: ["city": "Kairo"]), .weather("Kairo"))
        XCTAssertNil(RayaCommand.from(name: "get_weather", args: ["city": "x; drop"]))
        XCTAssertNil(RayaCommand.from(name: "open_site", args: ["site": "myspace"]))
    }

    func testWeatherRepliesAreRead() throws {
        let place = try RayaWeather.parsePlace(Data(#"{"results":[{"name":"برلين","latitude":52.52,"longitude":13.41}]}"#.utf8))
        XCTAssertEqual(place.name, "برلين")
        XCTAssertThrowsError(try RayaWeather.parsePlace(Data(#"{"generationtime_ms":0.1}"#.utf8))) { error in
            XCTAssertEqual(error as? RayaWeather.Failure, .unknownPlace)
        }
        let current = try RayaWeather.parseCurrent(Data(#"{"current":{"time":"2026-11-30T21:15","interval":900,"temperature_2m":1.9,"weather_code":3}}"#.utf8))
        XCTAssertEqual(current.0, 1.9, accuracy: 0.001)
        XCTAssertEqual(current.1, 3)
        XCTAssertTrue(RayaWeather.sentence(.init(place: "برلين", celsius: 1.9, code: 3), .arabic).contains("2"))
    }

    func testResizingWithTheHands() {
        XCTAssertEqual(ZoomGesture.width(start: 1.8, ratio: 2), 3.6, accuracy: 0.001)
        XCTAssertEqual(ZoomGesture.width(start: 1.8, ratio: 10), ZoomGesture.maxWidth)
        XCTAssertEqual(ZoomGesture.width(start: 1.8, ratio: 0.01), ZoomGesture.minWidth)
        XCTAssertEqual(ZoomGesture.width(start: 1.8, ratio: .nan), 1.8)
        XCTAssertEqual(ZoomGesture.textScale(start: 220, ratio: 1.5), 300)
        XCTAssertEqual(ZoomGesture.textScale(start: 200, ratio: 0.52), 100)
        XCTAssertTrue(ZoomGesture.isCorner(SIMD2(0.95, 0.9)))
        XCTAssertFalse(ZoomGesture.isCorner(SIMD2(0.5, 0.9)))
        let hit = ZoomGesture.planeHit(origin: .zero, direction: SIMD3(0, 0, -1), point: SIMD3(0, 0, -2), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(hit?.z ?? 0, -2, accuracy: 0.001)
        XCTAssertNil(ZoomGesture.planeHit(origin: .zero, direction: SIMD3(0, 0, 1), point: SIMD3(0, 0, -2), normal: SIMD3(0, 0, 1)))
        XCTAssertEqual(ZoomGesture.cornerWidth(hit: SIMD3(1, 0, -2), centre: SIMD3(0, 0, -2), right: SIMD3(1, 0, 0)), 2, accuracy: 0.001)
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
        XCTAssertEqual(url?.host, "www.google.com")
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
                               "recentre", "go_home", "open_url", "search_web", "toggle_passthrough", "toggle_hands", "toggle_surfaces",
                               "open_site", "set_screen_shape", "set_fullscreen", "tell_time", "tell_date", "get_weather"])
        // Every declared function is one the validator accepts.
        let args: [String: [String: Any]] = ["open_url": ["url": "https://a.com"], "search_web": ["query": "x"],
                                             "resize_window": ["kind": "browser", "direction": "larger"], "open_site": ["site": "youtube"], "set_screen_shape": ["shape": "light"], "set_fullscreen": ["on": true]]
        for name in names {
            XCTAssertNotNil(RayaCommand.from(name: name, args: args[name] ?? ["kind": "browser"]), name)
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
                                       .passthrough(nil), .hands(false), .surfaces(true), .openSite(.tiktok), .moveSide(.games, left: true),
                                       .front(.close), .front(.minimize), .front(.larger), .front(.smaller), .front(.left), .front(.right),
                                       .startAssistant(.chatgpt), .startAssistant(.gemini)]
        for language in RayaLanguage.allCases {
            for command in commands { XCTAssertFalse(RayaPhrases.done(command, language).isEmpty) }
            XCTAssertFalse(RayaPhrases.sample(language).isEmpty)
            XCTAssertFalse(RayaPhrases.time(Date(), language).isEmpty)
            XCTAssertFalse(RayaPhrases.date(Date(), language).isEmpty)
        }
    }

    func testClosingASiteClosesTheBrowser() {
        XCTAssertEqual(RayaMatcher.match("أقفل ال YouTube"), .close(.browser))
        XCTAssertEqual(RayaMatcher.match("اقفلي اليوتيوب"), .close(.browser))
        XCTAssertEqual(RayaMatcher.match("أغلق ال YouTube"), .close(.browser))
        XCTAssertEqual(RayaMatcher.match("افتح ال YouTube"), .openSite(.youtube))
    }

    // MARK: The screen's shape (this fork)

    func testScreenShapeCommandsInArabic() {
        XCTAssertEqual(RayaMatcher.match("مسطح"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("اجعل الفيديو مسطح"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("اجعل العرض مسطح"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("رجع الشاشة عادي"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("الغي الانحناء"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("اجعل الشاشة منحنية"), .screen(.light))
        XCTAssertEqual(RayaMatcher.match("انحناء خفيف"), .screen(.light))
        XCTAssertEqual(RayaMatcher.match("خفيف"), .screen(.light))
        XCTAssertEqual(RayaMatcher.match("انحناء قوي"), .screen(.strong))
        XCTAssertEqual(RayaMatcher.match("ناعم"), .screen(.soft))
        XCTAssertEqual(RayaMatcher.match("انحناء ناعم"), .screen(.soft))
        XCTAssertEqual(RayaMatcher.match("اجعل الشاشة ناعمة"), .screen(.soft))
        XCTAssertEqual(RayaMatcher.match("soft curve"), .screen(.soft))
        XCTAssertEqual(RayaMatcher.match("خلي العرض منحني بقوة"), .screen(.strong))
        XCTAssertEqual(RayaMatcher.match("سينما"), .screen(.cinema(120)))
        XCTAssertEqual(RayaMatcher.match("شغل وضع السينما"), .screen(.cinema(120)))
        XCTAssertEqual(RayaMatcher.match("سينما 110"), .screen(.cinema(110)))
        XCTAssertEqual(RayaMatcher.match("110"), .screen(.cinema(110)))
        XCTAssertEqual(RayaMatcher.match("١٣٠ درجة"), .screen(.cinema(130)))
        XCTAssertEqual(RayaMatcher.match("اجعل العرض مية واربعين درجة"), .screen(.cinema(140)))
        XCTAssertEqual(RayaMatcher.match("سينما مية وعشرين"), .screen(.cinema(120)))
        XCTAssertEqual(RayaMatcher.match("اجعل الفيديو 360"), .screen(.cinema(140)))
        XCTAssertEqual(RayaMatcher.match("بانوراما"), .screen(.cinema(120)))
        XCTAssertEqual(RayaMatcher.match("اقفل السينما"), .screen(.cinemaOff))
        XCTAssertEqual(RayaMatcher.match("اطفي وضع السينما"), .screen(.cinemaOff))
    }

    func testScreenShapeCommandsInEnglishAndGerman() {
        XCTAssertEqual(RayaMatcher.match("make the screen flat"), .screen(.flat))
        XCTAssertEqual(RayaMatcher.match("curved screen"), .screen(.light))
        XCTAssertEqual(RayaMatcher.match("curve it more"), .screen(.strong))
        XCTAssertEqual(RayaMatcher.match("cinema one hundred thirty"), .screen(.cinema(130)))
        XCTAssertEqual(RayaMatcher.match("cinema off"), .screen(.cinemaOff))
        XCTAssertEqual(RayaMatcher.match("Kino hundertzwanzig Grad"), .screen(.cinema(120)))
        XCTAssertEqual(RayaMatcher.match("Bildschirm flach"), .screen(.flat))
    }

    func testFullScreenCommands() {
        XCTAssertEqual(RayaMatcher.match("ملء الشاشة"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("املا الشاشة"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("اجعل الفيديو ملء الشاشة"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("خلي الشاشة كاملة"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("full screen"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("make it fullscreen"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("Vollbild"), .fullscreen(true))
        XCTAssertEqual(RayaMatcher.match("اخرج من ملء الشاشة"), .fullscreen(false))
        XCTAssertEqual(RayaMatcher.match("الغي ملء الشاشة"), .fullscreen(false))
        XCTAssertEqual(RayaMatcher.match("ارجع من ملء الشاشة"), .fullscreen(false))
        XCTAssertEqual(RayaMatcher.match("exit full screen"), .fullscreen(false))
        XCTAssertEqual(RayaMatcher.match("Vollbild beenden"), .fullscreen(false))
        XCTAssertEqual(RayaCommand.from(name: "set_fullscreen", args: ["on": false]), .fullscreen(false))
        XCTAssertEqual(RayaCommand.from(name: "set_fullscreen", args: [:]), .fullscreen(nil))
        XCTAssertNil(RayaCommand.from(name: "set_fullscreen", args: ["on": "yes"]))
    }

    func testOtherCommandsAreNotTakenForTheScreen() {
        XCTAssertEqual(RayaMatcher.match("افتح الفيديو"), .open(.media))
        XCTAssertEqual(RayaMatcher.match("كبر الشاشة"), .front(.larger))
        XCTAssertEqual(RayaMatcher.match("اقفل النافذة"), .front(.close))
        XCTAssertEqual(RayaMatcher.match("كم الساعة"), .time)
    }

    func testTheScreenShapeFunctionCallIsValidated() {
        XCTAssertEqual(RayaCommand.from(name: "set_screen_shape", args: ["shape": "flat"]), .screen(.flat))
        XCTAssertEqual(RayaCommand.from(name: "set_screen_shape", args: ["shape": "soft"]), .screen(.soft))
        XCTAssertEqual(RayaCommand.from(name: "set_screen_shape", args: ["shape": "cinema", "degrees": 115]), .screen(.cinema(120)))
        XCTAssertEqual(RayaCommand.from(name: "set_screen_shape", args: ["shape": "cinema", "degrees": 360]), .screen(.cinema(140)))
        XCTAssertEqual(RayaCommand.from(name: "set_screen_shape", args: ["shape": "cinema"]), .screen(.cinema(120)))
        XCTAssertNil(RayaCommand.from(name: "set_screen_shape", args: ["shape": "sphere"]))
    }

    func testABentPaneIsHitWhereItIsDrawn() {
        var pane = BrowserWindow()
        pane.centre = SIMD3(0, 0, -3)
        pane.widthMeters = 4
        pane.bend = 1.0 / 3
        // Straight ahead: the middle of the pane, where it hangs.
        let ahead = pane.hit(origin: .zero, direction: SIMD3(0, 0, -1))
        XCTAssertEqual(ahead?.uv.x ?? -1, 0.5, accuracy: 1e-4)
        XCTAssertEqual(ahead?.point.z ?? 0, -3, accuracy: 1e-4)
        // Round the head the pane is 3 m away everywhere, and a point drawn is hit at its place.
        let p = pane.point(u: 0.8, v: 0.3)
        XCTAssertEqual(simd_length(SIMD3(p.x, 0, p.z)), 3, accuracy: 1e-4)
        let hit = pane.hit(origin: .zero, direction: simd_normalize(p))
        XCTAssertEqual(hit?.uv.x ?? -1, 0.8, accuracy: 1e-3)
        XCTAssertEqual(hit?.uv.y ?? -1, 0.3, accuracy: 1e-3)
        XCTAssertEqual(pane.surface.count, 32 * 6)
        pane.bend = 0
        XCTAssertEqual(pane.surface.count, 6)
    }

    func testTheCinemaIsClampedAndGivesTheWidthBack() {
        XCTAssertEqual(ScreenShape.clampDegrees(360), 140)
        XCTAssertEqual(ScreenShape.clampDegrees(90), 100)
        XCTAssertEqual(ScreenShape.clampDegrees(124), 120)
        var shape = ScreenShape()
        shape.apply(.strong)
        shape.apply(.cinema(130))
        XCTAssertEqual(shape.cinemaWidth(distance: 3), 130 * .pi / 180 * 3, accuracy: 1e-4)
        shape.apply(.cinemaOff)
        XCTAssertEqual(shape, ScreenShape(curve: 2, cinema: 0))
    }
}
