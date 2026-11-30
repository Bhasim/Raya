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
    static let contextualStrings = ["رايا", "راية", "يا رايا", "يا راية", "Raya", "Hey Raya"]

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

    private static let openWords = ["افتح", "افتحي", "شغل", "شغلي", "اعرض", "اعرضي", "open", "launch", "start", "show", "offne", "oeffne", "offnen", "starte", "zeige", "zeig"]
    private static let closeWords = ["اغلق", "اغلقي", "سكر", "سكري", "close", "quit", "exit", "schliesse", "schliess", "schliessen"]
    private static let minimizeWords = ["اخف", "اخفي", "خبي", "خبئ", "minimize", "minimise", "hide", "minimiere", "minimieren", "verstecke"]
    private static let restoreWords = ["ارجع", "رجع", "رجعي", "استعد", "استعيدي", "restore", "unhide", "wiederherstellen", "zuruck"]
    private static let largerWords = ["كبر", "كبري", "اكبر", "bigger", "larger", "enlarge", "grosser", "vergrossere", "vergrossern"]
    private static let smallerWords = ["صغر", "صغري", "اصغر", "smaller", "shrink", "kleiner", "verkleinere", "verkleinern"]
    private static let moveWords = ["جيب", "جيبي", "هات", "هاتي", "حرك", "حركي", "move", "bring", "hol", "hole", "bewege", "verschiebe"]
    private static let recentreWords = ["وسط", "وسطي", "رتب", "رتبي", "recenter", "recentre", "center", "centre", "zentriere", "zentrieren", "ausrichten"]
    private static let onWords = ["شغل", "شغلي", "اظهر", "اظهري", "فعل", "فعلي", "on", "show", "enable", "an", "ein", "einschalten", "zeige", "zeig", "aktiviere"]
    private static let offWords = ["اطفي", "اطفئ", "اطفئي", "وقف", "وقفي", "اخف", "اخفي", "عطل", "عطلي", "off", "hide", "disable", "aus", "ausschalten", "verstecke", "deaktiviere"]
    private static let passthroughWords = ["الغرفه", "الكاميرا", "المحيط", "الواقع", "passthrough", "camera", "kamera", "raumansicht"]
    private static let handsWords = ["الايدي", "اليدين", "ايدي", "يدي", "hands", "hande"]
    private static let surfacesWords = ["الاسطح", "اسطح", "surfaces", "oberflachen", "flachen"]
    private static let searchPrefixes = ["ابحث عن", "ابحثي عن", "دور علي", "دوري علي", "ابحث", "ابحثي", "دور",
                                         "search for", "search", "look up", "google", "suche nach", "such nach", "suche", "such"]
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

    // MARK: Matching

    /// A command when the words leave no doubt; nil sends the text to Gemini.
    static func match(_ text: String) -> RayaCommand? {
        let n = normalize(text)
        guard !n.isEmpty else { return nil }
        let words = n.split(separator: " ").map(String.init)

        // Two actions in one sentence ("open the browser and search for …") go to Gemini whole,
        // so the second half is not lost (the first phone round, 2026-11-30).
        let verbLists = [openWords, closeWords, minimizeWords, restoreWords, largerWords, smallerWords, moveWords, searchPrefixes]
        let verbs = Set(verbLists.flatMap { $0 }.filter { !$0.contains(" ") }.map(normalize))
        let verbCount = words.filter { w in verbs.contains(w) || (w.hasPrefix("و") && verbs.contains(String(w.dropFirst()))) }.count
        if verbCount >= 2 || (words.count > 2 && words.dropFirst().contains { andWords.contains($0) }) { return nil }

        // "Search for …": everything after the prefix is the query.
        for prefix in searchPrefixes.map(normalize) where n == prefix || n.hasPrefix(prefix + " ") {
            let query = String(n.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return RayaCommand.safeQuery(query).map { .search($0) }
        }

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
        if has(words, openWords), let address = words.first(where: { $0.contains(".") && $0.count > 3 }), let url = RayaCommand.safeURL(address) {
            return .openURL(url)
        }

        // One verb and one window, or Gemini decides.
        guard kinds.count == 1, let kind = kinds.first else { return nil }
        if has(words, closeWords) { return .close(kind) }
        if has(words, minimizeWords) { return .minimize(kind) }
        if has(words, restoreWords) { return .restore(kind) }
        if has(words, largerWords) { return .resize(kind, larger: true) }
        if has(words, smallerWords) { return .resize(kind, larger: false) }
        if has(words, leftWords) { return .moveSide(kind, left: true) }
        if has(words, rightWords) { return .moveSide(kind, left: false) }
        if has(words, moveWords) { return .move(kind) }
        if has(words, openWords) { return kind == .home ? .goHome : .open(kind) }
        // The window's name alone: open it.
        if words.count <= 2 { return kind == .home ? .goHome : .open(kind) }
        return nil
    }
}
