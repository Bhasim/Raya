import Foundation

/// The local side of Raya: the wake phrase, and the simple commands understood on the phone with
/// no network and no key. Anything this does not recognise with confidence goes to Gemini.
enum RayaMatcher {
    // MARK: Normalising

    /// Lowercased, without diacritics or punctuation, Arabic letters unified (أ إ آ → ا, ة → ه,
    /// ى → ي, no tatweel or harakat), ß → ss, single spaces.
    static func normalize(_ text: String) -> String {
        var s = text.lowercased()
        s = s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // Harakat, shadda, sukun, the dagger alif and tatweel go scalar by scalar: Swift counts a
        // letter and its marks as one Character, so they can't be dropped character by character.
        var bare = String.UnicodeScalarView()
        for scalar in s.unicodeScalars where !((0x064B...0x065F).contains(scalar.value) || scalar.value == 0x0640 || scalar.value == 0x0670) {
            bare.append(scalar)
        }
        s = String(bare)
        let map: [Character: Character] = ["أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا", "ة": "ه", "ى": "ي", "ؤ": "و", "ئ": "ي"]
        var out = ""
        for ch in s {
            if let m = map[ch] { out.append(m); continue }
            if ch == "ß" { out += "ss"; continue }
            if ch.isLetter || ch.isNumber || ch == "." || ch == "/" || ch == ":" || ch == "-" { out.append(ch) } else { out.append(" ") }
        }
        // A full stop or colon is kept only inside a word (an address), not at its ends.
        return out.split(separator: " ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".:/-")) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: Wake phrase

    /// The wake phrases as speech recognition writes them, normalised. "Raya" alone counts only
    /// where it is not also an everyday word (Arabic "راية", a flag, needs "يا" before it).
    static let wakePhrases: [String] = [
        // Arabic
        "يا رايا", "يارايا", "يا رايه", "يارايه", "يا ريا", "يا ريه", "يا راية", "رايا",
        // How on-device recognition also writes it (the first phone round, 2026-11-30, heard her
        // name twice in seven minutes): run together, or as the name Yara.
        "يارا", "يا را", "يا رايه", "يا رية", "يا ريّا", "يا رايع", "يا ريا يا", "ياريا", "ياريه",
        // "راية" alone: how the phone wrote her name most of the time (second round, 2026-11-30).
        // It is also the word for a flag, which rarely comes up in the headset.
        "راية",
        // English and German
        "hey raya", "hey raja", "hey raia", "hey rya", "hey ryah", "hey rayah", "hey rhaya",
        "hi raya", "hallo raya", "hey raya", "ok raya", "okay raya", "raya",
    ]

    /// Words handed to speech recognition so it expects her name.
    static let contextualStrings = ["رايا", "راية", "يا رايا", "يا راية", "Raya", "Hey Raya",
                                     "اقفلي", "سكري", "جيميني", "شات جي بي تي", "Gemini", "ChatGPT"]

    /// Her name as recognition may near-miss it after "يا" / "hey": one letter off "رايا".
    private static let nameForms = ["رايا", "رايه", "ريا", "raya"]

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let temp = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = temp
            }
        }
        return row[b.count]
    }

    /// "يا" or "hey" followed by a word one letter away from her name (at least three letters),
    /// for spellings no list foresaw. Returns where the command starts.
    static func fuzzyWakeEnd(_ words: [String]) -> Int? {
        var end: Int?
        for i in words.indices.dropLast() where ["يا", "hey", "hi", "hallo"].contains(words[i]) {
            let w = words[i + 1]
            if w.count >= 3, nameForms.contains(where: { editDistance(w, $0) <= 1 }) { end = i + 2 }
        }
        return end
    }

    /// When the text holds the wake phrase: what was said after it (possibly empty). nil when not.
    static func afterWake(_ text: String) -> String? {
        let words = normalize(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        let phrases = wakePhrases.map { normalize($0).split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }
        // The last mention wins: a sentence before it was not for Raya.
        var best: Int?
        for start in words.indices {
            for p in phrases where start + p.count <= words.count && Array(words[start..<start + p.count]) == p {
                best = start + p.count
                break
            }
        }
        if let fuzzy = fuzzyWakeEnd(words), fuzzy > (best ?? -1) { best = fuzzy }
        guard let end = best else { return nil }
        return words[end...].joined(separator: " ")
    }

    // MARK: Words

    private static let kindWords: [WindowKind: [String]] = [
        .browser: ["المتصفح", "متصفح", "براوزر", "البراوزر", "الانترنت", "انترنت", "سفاري",
                   "browser", "webbrowser", "internet", "web", "safari"],
        .media: ["الوسائط", "وسائط", "الصور", "صور", "الفيديو", "فيديو", "الفيديوهات", "الميديا", "ميديا", "المعرض",
                 "media", "medien", "photos", "pictures", "videos", "gallery", "fotos", "bilder"],
        .files: ["الملفات", "ملفات", "files", "dateien"],
        .games: ["الالعاب", "العاب", "اللعبه", "لعبه", "games", "game", "spiele", "spiel"],
        .places: ["الاماكن", "اماكن", "البيئات", "البيئه", "بيئه", "places", "environments", "environment", "orte", "umgebung", "umgebungen"],
        .settings: ["الاعدادات", "اعدادات", "settings", "einstellungen"],
        .music: ["الموسيقي", "موسيقي", "الاغاني", "اغاني", "music", "musik"],
        .home: ["الرئيسيه", "القائمه", "home", "menu", "startseite", "hauptmenu", "menu"],
    ]

    private static let openWords = ["افتح", "افتحي", "افتحلي", "شغل", "شغلي", "اعرض", "اعرضي", "وريني", "ورني", "ورينا", "ابدا", "ابدأ", "روح", "اذهب", "وديني", "خذني", "اطلع", "طلع", "open", "launch", "start", "show", "go", "offne", "oeffne", "offnen", "starte", "zeige", "zeig", "gehe", "geh"]
    private static let closeWords = ["اغلق", "اغلقي", "اقفل", "اقفلي", "سكر", "سكري", "اسكر", "قفل", "قفلي",
                                            // ق said as a hard g (Sudan, the Gulf) and written with ك, ج or غ (the fifth phone round, 2026-12-02)
                                            "اكفل", "اكفلي", "كفل", "كفلي", "اجفل", "اجفلي", "اغفل", "اغفلي", "اقفلو", "اكفلو", "انهي", "انه", "اخرج", "شيل", "شيلي", "close", "shut", "quit", "exit", "kill", "dismiss", "schliesse", "schliess", "schliessen", "beende", "beenden", "zumachen"]
    private static let minimizeWords = ["اخف", "اخفي", "خبي", "خبئ", "نزل", "نزلي", "minimize", "minimise", "hide", "minimiere", "minimieren", "verstecke", "ausblenden", "einklappen"]
    private static let restoreWords = ["ارجع", "رجع", "رجعي", "استعد", "استعيدي", "استرجع", "restore", "unhide", "reopen", "wiederherstellen", "zuruck"]
    private static let largerWords = ["كبر", "كبري", "اكبر", "وسع", "وسعي", "زود", "زيد", "ضخم", "bigger", "larger", "enlarge", "increase", "grow", "expand", "grosser", "vergrossere", "vergrossern", "erweitere"]
    private static let smallerWords = ["صغر", "صغري", "اصغر", "قلل", "قللي", "ضيق", "نقص", "smaller", "shrink", "reduce", "decrease", "kleiner", "verkleinere", "verkleinern", "verringere"]
    private static let moveWords = ["جيب", "جيبي", "هات", "هاتي", "حرك", "حركي", "قرب", "قربي", "انقل", "انقلي", "حط", "حطي", "ضع", "ضعي", "move", "bring", "put", "place", "shift", "slide", "hol", "hole", "bewege", "verschiebe", "schiebe", "setze", "stelle", "lege"]
    private static let recentreWords = ["وسط", "وسطي", "رتب", "رتبي", "recenter", "recentre", "center", "centre", "zentriere", "zentrieren", "ausrichten"]
    private static let onWords = ["شغل", "شغلي", "اظهر", "اظهري", "فعل", "فعلي", "on", "show", "enable", "an", "ein", "einschalten", "zeige", "zeig", "aktiviere"]
    private static let offWords = ["اطفي", "اطفئ", "اطفئي", "وقف", "وقفي", "اخف", "اخفي", "عطل", "عطلي", "off", "hide", "disable", "aus", "ausschalten", "verstecke", "deaktiviere"]
    private static let passthroughWords = ["الغرفه", "الكاميرا", "المحيط", "الواقع", "passthrough", "camera", "kamera", "raumansicht"]
    private static let handsWords = ["الايدي", "اليدين", "ايدي", "يدي", "hands", "hande"]
    private static let surfacesWords = ["الاسطح", "اسطح", "surfaces", "oberflachen", "flachen"]
    private static let homeAlone = ["الرئيسيه", "الشاشه الرئيسيه", "home", "go home", "startseite"]
    private static let leftWords = ["يسار", "اليسار", "شمال", "الشمال", "left", "links"]
    private static let rightWords = ["يمين", "اليمين", "right", "rechts"]
    private static let timeWords = ["الساعه", "الوقت", "time", "uhr", "spat", "uhrzeit"]
    private static let dateWords = ["التاريخ", "اليوم", "date", "datum", "today", "heute"]
    private static let weatherWords = ["الطقس", "طقس", "الجو", "جو", "الحراره", "حراره", "weather", "temperature", "wetter", "temperatur"]
    /// Words that name a place: a weather question with one goes to Gemini, which reads the city.
    private static let placeMarkers = ["في", "ب", "in", "at", "fur"]
    private static let andWords = ["و", "ثم", "بعدين", "and", "then", "und", "dann"]
    private static let siteWords: [RayaSite: [String]] = [
        .whatsapp: ["واتساب", "واتس", "الواتساب", "الواتس", "وتساب", "whatsapp"],
        .instagram: ["انستغرام", "انستجرام", "الانستغرام", "الانستا", "انستا", "instagram", "insta"],
        .youtube: ["يوتيوب", "اليوتيوب", "youtube"],
        .tiktok: ["تيك توك", "تيكتوك", "التيك توك", "tiktok", "tik tok"],
        .facebook: ["فيسبوك", "فيس بوك", "الفيسبوك", "الفيس", "facebook"],
    ]

    /// The lists are written as people spell them and compared as the speech is: normalised.
    private static func has(_ words: [String], _ list: [String]) -> Bool {
        let normalized = Set(list.map(normalize))
        return words.contains { normalized.contains($0) }
    }

    /// A verb as Arabic speakers join it: with "و" (and) before it, or an object ending after it
    /// ("اغلقها", "اقفله", "وابحث", "افتحلي"). The plain word and those forms are all tried.
    private static func verbForms(_ word: String) -> [String] {
        var forms = [word]
        var base = word
        if base.hasPrefix("و"), base.count > 3 {
            base = String(base.dropFirst())
            forms.append(base)
        }
        for suffix in ["ها", "هم", "لي", "لنا", "ني", "ه", "ك"] where base.count >= suffix.count + 3 && base.hasSuffix(suffix) {
            forms.append(String(base.dropLast(suffix.count)))
        }
        return forms
    }

    private static func hasVerb(_ words: [String], _ list: [String]) -> Bool {
        let set = Set(list.map(normalize))
        return words.contains { word in verbForms(word).contains { set.contains($0) } }
    }

    /// How speech recognition writes the two assistants' names (normalised when compared).
    private static let assistantNames: [RayaAssistant: [String]] = [
        .chatgpt: ["شات جي بي تي", "تشات جي بي تي", "شات جيبيتي", "شات جي بي", "جي بي تي", "شات جبتي", "chatgpt", "chat gpt", "gpt"],
        .gemini: ["جيميني", "الجيميني", "جيمناي", "جمناي", "جميناي", "جيمني", "جمني", "جيمنيا", "جيميناي", "الجيميناي", "الجمناي", "جميني", "الجميني", "جيمي ناي", "جيمي ني", "gemini"],
    ]

    /// The assistant a sentence names, if one.
    static func assistant(in normalizedText: String) -> RayaAssistant? {
        let padded = " " + normalizedText + " "
        for assistant in RayaAssistant.allCases {
            for name in assistantNames[assistant] ?? [] where padded.contains(" " + normalize(name) + " ") {
                return assistant
            }
        }
        return nil
    }

    /// Words that mean "the window in front of me" when no app is named.
    private static let frontWords = ["النافذه", "نافذه", "الشباك", "الاطار", "اطار", "الصفحه", "هذه", "هذي", "هذا", "window", "fenster", "this", "it", "diese", "dieses", "das"]
    private static let googleWords = ["جوجل", "الجوجل", "قوقل", "غوغل", "جوغل", "google"]
    private static let searchVerbs = ["ابحث", "ابحثي", "دور", "دوري", "فتش", "فتشي", "بحث", "search", "find", "suche", "such", "suchen", "finde"]
    /// Words that may stand before the search verb in "open the browser and search for …".
    private static let searchPreface = ["و", "ثم", "في", "على", "ال", "لي", "لو", "سمحت", "please", "bitte", "the", "den", "die", "das", "der", "and", "und", "then", "dann", "a", "an", "to", "zu"]
    private static let searchFillers = ["لي", "لنا", "عن", "عنا", "على", "about", "for", "up", "nach", "uber", "fur", "the"]
    private static let searchPrepositions = ["في", "على", "ب", "عبر", "in", "on", "at", "bei", "auf", "with", "using", "via", "mit", "using"]

    /// "Search for …", also after "open Google and": the query, and Google's name taken out of it.
    /// nil when the sentence holds something else (Gemini decides), .openURL for "open Google".
    private static func searchCommand(_ words: [String]) -> RayaCommand? {
        guard let i = words.firstIndex(where: { w in verbForms(w).contains { searchVerbs.map(normalize).contains($0) } || (w == "look") }) else { return nil }
        let preface = Array(words[..<i])
        let allowed = Set((searchPreface + openWords + googleWords + kindWords[.browser]!).map(normalize))
        guard preface.allSatisfy({ w in allowed.contains(w) || verbForms(w).contains { allowed.contains($0) } }) else { return nil }
        var rest = Array(words[(i + 1)...])
        let mentionsGoogle = preface.contains { googleWords.map(normalize).contains($0) } || rest.contains { googleWords.map(normalize).contains($0) } || words[i] == "google"
        // Google's name, and the little word before it ("في جوجل"), are not part of the query.
        var cleaned: [String] = []
        for w in rest {
            if googleWords.map(normalize).contains(w) {
                if let last = cleaned.last, searchPrepositions.contains(last) { cleaned.removeLast() }
                continue
            }
            cleaned.append(w)
        }
        rest = cleaned
        while let first = rest.first, searchFillers.contains(first) { rest.removeFirst() }
        if rest.last == "في" || rest.last == "in" { rest.removeLast() }
        let query = rest.joined(separator: " ")
        if query.isEmpty { return mentionsGoogle ? RayaCommand.safeURL("https://www.google.com").map { .openURL($0) } : nil }
        return RayaCommand.safeQuery(query).map { .search($0) }
    }

    // MARK: The screen's shape (this fork, owner, 2026-12-07)

    private static let flatWords = ["مسطح", "مسطحه", "مسطحا", "المسطح", "مستوي", "مستويه", "flat", "flach", "eben"]
    /// "Normal" means flat only beside a word for the screen or the curve.
    private static let normalWords = ["عادي", "عاديه", "العادي", "طبيعي", "الطبيعي", "normal", "standard", "default"]
    private static let curveWords = ["منحني", "منحنيه", "منحنيا", "المنحني", "انحناء", "الانحناء", "انحناءه", "انحني", "حني", "احني", "مقوس", "مقوسه", "تقوس", "التقوس", "قوس",
                                     "curved", "curve", "curvy", "bend", "bent", "gebogen", "krumm", "kurve", "wolbung", "biegen"]
    private static let lightWords = ["خفيف", "خفيفه", "قليل", "قليلا", "بسيط", "بسيطه", "شوي", "شويه", "شويا", "حبه", "خفيفا",
                                     "slight", "slightly", "light", "little", "bit", "leicht", "wenig", "etwas"]
    private static let strongWords = ["قوي", "قويه", "قويا", "بقوه", "كثير", "كتير", "جامد", "زياده", "اكثر", "شديد", "عالي",
                                      "strong", "strongly", "more", "much", "lot", "stark", "starker", "mehr", "viel"]
    private static let softWords = ["ناعم", "ناعمه", "بنعومه", "نعومه", "رقيق", "soft", "softly", "gentle", "subtle", "sanft", "weich"]
    private static let cinemaWords = ["سينما", "السينما", "سنيما", "السنيما", "سينمائي", "بانوراما", "البانوراما",
                                      "cinema", "theater", "theatre", "panorama", "kino"]
    private static let screenWords = ["الشاشه", "شاشه", "العرض", "عرض", "الفيديو", "فيديو", "النافذه", "نافذه", "الشكل", "شكل", "الصوره",
                                      "screen", "display", "view", "video", "window", "bildschirm", "ansicht", "anzeige", "fenster"]
    private static let degreeWords = ["درجه", "درجات", "degree", "degrees", "grad"]
    private static let stopWords = closeWords + offWords + ["الغي", "الغاء", "بدون", "بلا", "بلاش", "اخرج", "اطلع", "طلع", "شيل", "ازل", "stop", "no", "without", "ohne", "beenden"]

    /// A number said in digits (also Arabic-Indic ones) or, from 100 to 160, in words: "مية وعشرين",
    /// "one hundred twenty", "hundertzwanzig". nil when the sentence holds none.
    static func spokenNumber(_ words: [String]) -> Int? {
        let indic: [Character: Character] = ["٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4", "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
                                             "۰": "0", "۱": "1", "۲": "2", "۳": "3", "۴": "4", "۵": "5", "۶": "6", "۷": "7", "۸": "8", "۹": "9"]
        for w in words {
            let ascii = String(w.map { indic[$0] ?? $0 }).trimmingCharacters(in: CharacterSet(charactersIn: "°"))
            if let n = Int(ascii.filter(\.isNumber)), !ascii.filter(\.isNumber).isEmpty, ascii.filter(\.isNumber).count <= 3 { return n }
        }
        let hundreds = Set(["ميه", "مايه", "ميت", "مئه", "ماه", "hundred", "hundert", "einhundert"].map(normalize))
        let tens: [(String, Int)] = [("عشره", 10), ("عشر", 10), ("عشرين", 20), ("عشرون", 20), ("ثلاثين", 30), ("تلاتين", 30), ("ثلثين", 30), ("ثلاثون", 30),
                                     ("اربعين", 40), ("اربعون", 40), ("خمسين", 50), ("ستين", 60),
                                     ("ten", 10), ("twenty", 20), ("thirty", 30), ("forty", 40), ("fifty", 50), ("sixty", 60),
                                     ("zehn", 10), ("zwanzig", 20), ("dreissig", 30), ("vierzig", 40), ("funfzig", 50), ("sechzig", 60)]
        func ten(_ w: String) -> Int? {
            var w = w
            if w.hasPrefix("و"), w.count > 3 { w = String(w.dropFirst()) }
            return tens.first { normalize($0.0) == w }?.1
        }
        for (i, w) in words.enumerated() {
            // German runs them together: "hundertzwanzig".
            if w.hasPrefix("hundert"), w.count > 7, let t = tens.first(where: { "hundert" + $0.0 == w }) { return 100 + t.1 }
            guard hundreds.contains(w) else { continue }
            for next in words.dropFirst(i + 1).prefix(2) {
                if let t = ten(next) { return 100 + t }
            }
            return 100
        }
        return nil
    }

    /// A shape for the screen when the sentence asks for one; nil when it is about something else.
    static func screenShape(_ words: [String]) -> ScreenShapeChoice? {
        let cinema = has(words, cinemaWords)
        let curve = has(words, curveWords)
        let screen = has(words, screenWords)
        let stop = hasVerb(words, stopWords)
        let number = spokenNumber(words)
        // Larger and smaller are the window's size, never its curve.
        if !cinema && number == nil && (hasVerb(words, largerWords) || hasVerb(words, smallerWords)) { return nil }
        if cinema && stop && number == nil { return .cinemaOff }
        if let number, number >= 90, number <= 400,
           cinema || curve || screen || has(words, degreeWords) || words.count <= 2 {
            return .cinema(ScreenShape.clampDegrees(number))
        }
        if cinema { return .cinema(ScreenShape.defaultCinema) }
        if has(words, flatWords) { return .flat }
        if has(words, normalWords) && (screen || curve) { return .flat }
        if curve && stop { return .flat }
        if curve || screen || words.count <= 2 {
            if has(words, softWords) { return .soft }
        }
        if curve || words.count <= 2 {
            if has(words, lightWords) { return .light }
            if has(words, strongWords) { return .strong }
        }
        if curve { return .light }
        return nil
    }

    // MARK: Full screen (this fork, owner, 2026-12-07)

    private static let fullscreenWords = ["ملء", "ملا", "املا", "املي", "املاها", "املاه", "ملاها", "فلسكرين", "فولسكرين", "fullscreen", "vollbild", "vollbildmodus"]
    private static let fullWords = ["full", "فل", "فول", "voll"]
    private static let screenWord2 = ["screen", "سكرين", "سكرن", "schirm", "bildschirm"]
    private static let wholeWords = ["كامل", "كامله", "كاملا", "كلها", "كله", "بالكامل", "complete", "whole", "entire", "ganz", "ganze"]
    private static let leaveWords = ["اخرج", "اخرجي", "اطلع", "طلع", "الغي", "الغاء", "ارجع", "رجع", "رجعي", "رجعها", "صغر", "صغري", "وقف", "وقفي", "بدون",
                                     "exit", "leave", "stop", "off", "cancel", "back", "normal", "restore", "shrink", "verlasse", "verlassen", "beenden", "aus", "zuruck"]

    /// "املا الشاشة", "ملء الشاشة", "full screen", "Vollbild" are true; with a word to leave, false;
    /// nil when the sentence asks for no full screen.
    static func fullscreenIntent(_ words: [String]) -> Bool? {
        guard words.count <= 8 else { return nil }
        var asked = has(words, fullscreenWords)
        // "full screen" as two words, and "the whole screen".
        for i in words.indices.dropLast() where has([words[i]], fullWords) && has([words[i + 1]], screenWord2) { asked = true }
        if !asked, has(words, wholeWords), has(words, screenWords) { asked = true }
        guard asked else { return nil }
        return hasVerb(words, leaveWords) || has(words, leaveWords) ? false : true
    }

    // MARK: Matching

    /// A command when the words leave no doubt; nil sends the text to Gemini.
    static func match(_ text: String) -> RayaCommand? {
        let n = normalize(text)
        guard !n.isEmpty else { return nil }
        let words = n.split(separator: " ").map(String.init)

        // "Search for …", alone or after "open the browser and" / "open Google and": here, at once.
        if let search = searchCommand(words) { return search }
        // ChatGPT's or Gemini's voice conversation: "شغّلي شات جي بي تي", "talk to Gemini".
        if let assistant = assistant(in: n) { return .startAssistant(assistant) }
        // The page's video over the whole window: "املا الشاشة", "ملء الشاشة", "full screen".
        if let on = fullscreenIntent(words) { return .fullscreen(on) }
        // The screen's shape: "مسطح", "اجعل العرض منحني", "سينما 120", "اقفل السينما".
        if let shape = screenShape(words) { return .screen(shape) }
        // "Open Google" alone.
        if has(words, googleWords), hasVerb(words, openWords), words.count <= 3, let google = RayaCommand.safeURL("https://www.google.com") { return .openURL(google) }

        // Two other actions in one sentence ("close the browser and open music") go to Gemini
        // whole, so the second half is not lost (the first phone round, 2026-11-30).
        let verbLists = [openWords, closeWords, minimizeWords, restoreWords, largerWords, smallerWords, moveWords]
        let verbCount = words.filter { w in verbLists.contains { hasVerb([w], $0) } }.count
        if verbCount >= 2 || (words.count > 2 && words.dropFirst().contains { andWords.contains($0) }) { return nil }

        // The time, the date and the weather where Raya is set.
        let hasPlace = words.contains { placeMarkers.contains($0) }
        // Only the weather now is known here; tomorrow's goes to Gemini.
        let future = has(words, ["بكره", "بكرا", "غدا", "tomorrow", "morgen"])
        if has(words, weatherWords) { return hasPlace || future ? nil : .weather(nil) }
        if has(words, timeWords) && words.count <= 4 && !has(words, dateWords) { return .time }
        if has(words, dateWords) && words.count <= 4 { return .date }

        // A site by its name: "open WhatsApp", "يوتيوب".
        for (site, names) in siteWords {
            let normalizedNames = names.map(normalize)
            if normalizedNames.contains(where: { name in n == name || n.hasSuffix(" " + name) || n.contains(" " + name + " ") || n.hasPrefix(name + " ") }) {
                // A site lives in the browser: "اقفل ال YouTube" closes the browser (it was taken
                // for "open YouTube": phone round 6, 2026-12-04).
                if hasVerb(words, closeWords) { return .close(.browser) }
                if hasVerb(words, minimizeWords) { return .minimize(.browser) }
                if words.count <= 4 { return .openSite(site) }
            }
        }

        if homeAlone.map(normalize).contains(n) { return .goHome }
        if has(words, recentreWords) && words.count <= 3 { return .recentre }

        let on: Bool? = has(words, offWords) ? false : (has(words, onWords) ? true : nil)
        let kinds = kindWords.filter { has(words, $0.value) }.map(\.key)
        let toggleTargets = [has(words, passthroughWords), has(words, handsWords), has(words, surfacesWords)].filter { $0 }.count
        if kinds.isEmpty && toggleTargets == 1 {
            if has(words, passthroughWords) { return .passthrough(on) }
            if has(words, handsWords) { return .hands(on) }
            if has(words, surfacesWords) { return .surfaces(on) }
        }

        // An address said outright: "open youtube.com".
        if hasVerb(words, openWords), let address = words.first(where: { $0.contains(".") && $0.count > 3 }), let url = RayaCommand.safeURL(address) {
            return .openURL(url)
        }

        // No app named: the window in front ("close the window", "اقفل", "سكر", "كبرها").
        if kinds.isEmpty {
            let aboutIt = has(words, frontWords) || words.count <= 2
            guard aboutIt else { return nil }
            if hasVerb(words, closeWords) { return .front(.close) }
            if hasVerb(words, minimizeWords) { return .front(.minimize) }
            if hasVerb(words, largerWords) { return .front(.larger) }
            if hasVerb(words, smallerWords) { return .front(.smaller) }
            if has(words, leftWords), words.count <= 5 { return .front(.left) }
            if has(words, rightWords), words.count <= 5 { return .front(.right) }
            return nil
        }

        // One verb and one window, or Gemini decides.
        guard kinds.count == 1, let kind = kinds.first else { return nil }
        if hasVerb(words, closeWords) { return .close(kind) }
        if hasVerb(words, minimizeWords) { return .minimize(kind) }
        if hasVerb(words, restoreWords) { return .restore(kind) }
        if hasVerb(words, largerWords) { return .resize(kind, larger: true) }
        if hasVerb(words, smallerWords) { return .resize(kind, larger: false) }
        if has(words, leftWords) { return .moveSide(kind, left: true) }
        if has(words, rightWords) { return .moveSide(kind, left: false) }
        if hasVerb(words, moveWords) { return .move(kind) }
        if hasVerb(words, openWords) { return kind == .home ? .goHome : .open(kind) }
        // The window's name with a word or two ("المتصفح لو سمحت"): open it.
        if words.count <= 3 { return kind == .home ? .goHome : .open(kind) }
        return nil
    }
}
