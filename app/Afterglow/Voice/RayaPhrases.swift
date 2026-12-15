import Foundation

/// What Raya says, in her own language (Arabic, German or English), which is chosen in the menu
/// and need not be the interface's. Short, so the answer is quick to hear.
enum RayaPhrases {
    static func kindName(_ kind: WindowKind, _ l: RayaLanguage) -> String {
        switch (kind, l) {
        case (.browser, .arabic), (.web2, .arabic), (.web3, .arabic): "المتصفح"
        case (.media, .arabic): "الوسائط"
        case (.files, .arabic): "الملفات"
        case (.games, .arabic): "الألعاب"
        case (.places, .arabic): "الأماكن"
        case (.settings, .arabic): "الإعدادات"
        case (.music, .arabic): "الموسيقى"
        case (.home, .arabic), (.gameControls, .arabic): "القائمة الرئيسية"
        case (.browser, .german), (.web2, .german), (.web3, .german): "den Browser"
        case (.media, .german): "die Medien"
        case (.files, .german): "die Dateien"
        case (.games, .german): "die Spiele"
        case (.places, .german): "die Orte"
        case (.settings, .german): "die Einstellungen"
        case (.music, .german): "die Musik"
        case (.home, .german), (.gameControls, .german): "das Menü"
        case (.browser, .english), (.web2, .english), (.web3, .english): "the browser"
        case (.media, .english): "media"
        case (.files, .english): "files"
        case (.games, .english): "games"
        case (.places, .english): "places"
        case (.settings, .english): "settings"
        case (.music, .english): "music"
        case (.home, .english), (.gameControls, .english): "the menu"
        }
    }

    /// The confirmation for a command that was carried out.
    static func done(_ c: RayaCommand, _ l: RayaLanguage) -> String {
        switch l {
        case .arabic:
            switch c {
            case .open(let k): return "فتحت " + kindName(k, l)
            case .close(let k): return "أغلقت " + kindName(k, l)
            case .minimize(let k): return "صغّرت " + kindName(k, l)
            case .restore(let k): return "أرجعت " + kindName(k, l)
            case .resize(let k, let larger): return (larger ? "كبّرت " : "صغّرت ") + kindName(k, l)
            case .move(let k): return "أحضرت " + kindName(k, l) + " أمامك"
            case .moveSide(let k, let left): return "حرّكت " + kindName(k, l) + (left ? " إلى اليسار" : " إلى اليمين")
            case .front(let a):
                switch a {
                case .close: return "أغلقت النافذة"
                case .minimize: return "أخفيت النافذة"
                case .larger: return "كبّرت النافذة"
                case .smaller: return "صغّرت النافذة"
                case .left: return "حرّكتها إلى اليسار"
                case .right: return "حرّكتها إلى اليمين"
                }
            case .recentre: return "رتّبت النوافذ أمامك"
            case .goHome: return "هذه القائمة الرئيسية"
            case .openURL(let u): return "أفتح " + (u.host ?? "الصفحة")
            case .search(let q): return "أبحث في جوجل عن " + q
            case .passthrough(let on): return on == false ? "أطفأت عرض الغرفة" : "بدّلت عرض الغرفة"
            case .hands(let on): return on == false ? "أخفيت اليدين" : "بدّلت عرض اليدين"
            case .surfaces(let on): return on == false ? "أخفيت الأسطح" : "بدّلت عرض الأسطح"
            case .openSite(let site): return "فتحت " + site.name
            case .startAssistant(let a): return "أشغّل " + a.name
            case .screen(let c):
                switch c {
                case .flat: return "جعلت الشاشة مسطّحة"
                case .light: return "جعلت الشاشة منحنية قليلًا"
                case .soft: return "جعلت الشاشة منحنية بنعومة"
                case .strong: return "جعلت الشاشة منحنية بقوة"
                case .cinema(let d): return "وضع السينما \(d) درجة"
                case .cinemaOff: return "أوقفت وضع السينما"
                }
            case .fullscreen(let on): return on == false ? "رجّعت الشاشة" : "ملأت الشاشة"
            case .time, .date, .weather: return ""
            }
        case .german:
            switch c {
            case .open(let k): return "Ich öffne " + kindName(k, l)
            case .close(let k): return "Ich schließe " + kindName(k, l)
            case .minimize(let k): return "Ich minimiere " + kindName(k, l)
            case .restore(let k): return "Ich hole " + kindName(k, l) + " zurück"
            case .resize(let k, let larger): return "Ich mache " + kindName(k, l) + (larger ? " größer" : " kleiner")
            case .move(let k): return "Ich hole " + kindName(k, l) + " nach vorn"
            case .moveSide(let k, let left): return "Ich schiebe " + kindName(k, l) + (left ? " nach links" : " nach rechts")
            case .front(let a):
                switch a {
                case .close: return "Fenster geschlossen"
                case .minimize: return "Fenster minimiert"
                case .larger: return "Fenster größer"
                case .smaller: return "Fenster kleiner"
                case .left: return "Nach links geschoben"
                case .right: return "Nach rechts geschoben"
                }
            case .recentre: return "Fenster neu ausgerichtet"
            case .goHome: return "Hier ist das Menü"
            case .openURL(let u): return "Ich öffne " + (u.host ?? "die Seite")
            case .search(let q): return "Ich suche bei Google nach " + q
            case .passthrough: return "Raumansicht umgeschaltet"
            case .hands: return "Hände umgeschaltet"
            case .surfaces: return "Oberflächen umgeschaltet"
            case .openSite(let site): return "Ich öffne " + site.name
            case .startAssistant(let a): return "Ich starte " + a.name
            case .screen(let c):
                switch c {
                case .flat: return "Bildschirm flach"
                case .light: return "Bildschirm leicht gebogen"
                case .soft: return "Bildschirm sanft gebogen"
                case .strong: return "Bildschirm stark gebogen"
                case .cinema(let d): return "Kino mit \(d) Grad"
                case .cinemaOff: return "Kino aus"
                }
            case .fullscreen(let on): return on == false ? "Vollbild aus" : "Vollbild"
            case .time, .date, .weather: return ""
            }
        case .english:
            switch c {
            case .open(let k): return "Opening " + kindName(k, l)
            case .close(let k): return "Closed " + kindName(k, l)
            case .minimize(let k): return "Minimized " + kindName(k, l)
            case .restore(let k): return "Restored " + kindName(k, l)
            case .resize(let k, let larger): return "Made " + kindName(k, l) + (larger ? " larger" : " smaller")
            case .move(let k): return "Brought " + kindName(k, l) + " in front of you"
            case .moveSide(let k, let left): return "Moved " + kindName(k, l) + (left ? " to the left" : " to the right")
            case .front(let a):
                switch a {
                case .close: return "Window closed"
                case .minimize: return "Window minimized"
                case .larger: return "Window larger"
                case .smaller: return "Window smaller"
                case .left: return "Moved to the left"
                case .right: return "Moved to the right"
                }
            case .recentre: return "Windows re-centred"
            case .goHome: return "Here is the menu"
            case .openURL(let u): return "Opening " + (u.host ?? "the page")
            case .search(let q): return "Searching Google for " + q
            case .passthrough: return "Switched the room view"
            case .hands: return "Switched the hands"
            case .surfaces: return "Switched the surfaces"
            case .openSite(let site): return "Opening " + site.name
            case .startAssistant(let a): return "Starting " + a.name
            case .screen(let c):
                switch c {
                case .flat: return "Screen flat"
                case .light: return "Screen slightly curved"
                case .soft: return "Screen softly curved"
                case .strong: return "Screen strongly curved"
                case .cinema(let d): return "Cinema at \(d) degrees"
                case .cinemaOff: return "Cinema off"
                }
            case .fullscreen(let on): return on == false ? "Full screen off" : "Full screen"
            case .time, .date, .weather: return ""
            }
        }
    }

    enum Situation {
        case yes, notFound, noKey, badKey, rateLimited, timeout, offline, failed, didNotUnderstand, heardNothing,
             noPermission, noOnDevice, wakeInEnglish, noCity, unknownCity
    }

    static func say(_ s: Situation, _ l: RayaLanguage) -> String {
        switch (s, l) {
        case (.yes, .arabic): "نعم؟"
        case (.yes, .german): "Ja?"
        case (.yes, .english): "Yes?"
        case (.notFound, .arabic): "هذه النافذة غير مفتوحة"
        case (.notFound, .german): "Dieses Fenster ist nicht offen"
        case (.notFound, .english): "That window isn't open"
        case (.noKey, .arabic): "أحتاج مفتاح Gemini لهذا الطلب. أخرج الهاتف من النظارة، واضغط الترس أعلى الشاشة، ثم اختر مفتاح Gemini"
        case (.noKey, .german): "Dafür brauche ich einen Gemini-Schlüssel. Tippe oben rechts auf das Zahnrad und wähle Gemini-Schlüssel"
        case (.noKey, .english): "I need a Gemini key for that. Tap the gear at the top right and choose Gemini API key"
        case (.badKey, .arabic): "مفتاح Gemini غير صحيح. أدخله من جديد من زر الترس"
        case (.badKey, .german): "Der Gemini-Schlüssel stimmt nicht. Gib ihn über das Zahnrad neu ein"
        case (.badKey, .english): "The Gemini key isn't valid. Enter it again from the gear menu"
        case (.rateLimited, .arabic): "وصلت إلى حد الطلبات المجانية. حاول بعد قليل"
        case (.rateLimited, .german): "Das kostenlose Limit ist erreicht. Versuch es gleich noch einmal"
        case (.rateLimited, .english): "The free request limit is reached. Try again in a moment"
        case (.timeout, .arabic): "تأخر الرد. حاول مرة أخرى"
        case (.timeout, .german): "Die Antwort dauert zu lange. Versuch es noch einmal"
        case (.timeout, .english): "That took too long. Please try again"
        case (.offline, .arabic): "لا يوجد اتصال بالإنترنت"
        case (.offline, .german): "Keine Internetverbindung"
        case (.offline, .english): "There's no internet connection"
        case (.failed, .arabic): "حدث خطأ. حاول مرة أخرى"
        case (.failed, .german): "Etwas ist schiefgegangen. Versuch es noch einmal"
        case (.failed, .english): "Something went wrong. Please try again"
        case (.didNotUnderstand, .arabic): "لم أفهم الطلب"
        case (.didNotUnderstand, .german): "Das habe ich nicht verstanden"
        case (.didNotUnderstand, .english): "I didn't understand that"
        case (.heardNothing, .arabic): "لم أسمع شيئاً"
        case (.heardNothing, .german): "Ich habe nichts gehört"
        case (.heardNothing, .english): "I didn't hear anything"
        case (.noPermission, .arabic): "رايا تحتاج إذن الميكروفون والتعرف على الكلام من إعدادات الآيفون"
        case (.noPermission, .german): "Raya braucht Mikrofon und Spracherkennung in den iPhone-Einstellungen"
        case (.noPermission, .english): "Raya needs microphone and speech recognition access in iPhone Settings"
        case (.noOnDevice, .arabic): "التعرف على الكلام دون إنترنت غير متاح. فعّل الإملاء في إعدادات الآيفون"
        case (.noOnDevice, .german): "Spracherkennung auf dem Gerät fehlt. Aktiviere Diktat in den iPhone-Einstellungen"
        case (.noOnDevice, .english): "On-device speech isn't available. Turn on Dictation in iPhone Settings"
        case (.wakeInEnglish, .arabic): "قل Hey Raya بالإنجليزية لتنبيهي"
        case (.wakeInEnglish, .german): "Sag Hey Raya auf Englisch, um mich zu rufen"
        case (.wakeInEnglish, .english): "Say Hey Raya to call me"
        case (.noCity, .arabic): "قل مثلاً: يا رايا، الطقس في برلين. أو اكتب مدينتك من زر الترس"
        case (.noCity, .german): "Sag zum Beispiel: Hey Raya, Wetter in Berlin. Oder trag deine Stadt im Zahnrad-Menü ein"
        case (.noCity, .english): "Say, for example: Hey Raya, weather in Berlin. Or set your city in the gear menu"
        case (.unknownCity, .arabic): "لم أجد هذه المدينة"
        case (.unknownCity, .german): "Diese Stadt habe ich nicht gefunden"
        case (.unknownCity, .english): "I couldn't find that city"
        }
    }

    /// The time, as people say it in the language.
    static func time(_ date: Date, _ l: RayaLanguage) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: l.localeID)
        f.timeStyle = .short
        f.dateStyle = .none
        let t = f.string(from: date)
        switch l {
        case .arabic: return "الساعة الآن " + t
        case .german: return "Es ist " + t
        case .english: return "It's " + t
        }
    }

    static func date(_ date: Date, _ l: RayaLanguage) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: l.localeID)
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
        let d = f.string(from: date)
        switch l {
        case .arabic: return "اليوم " + d
        case .german: return "Heute ist " + d
        case .english: return "Today is " + d
        }
    }

    /// A sample sentence for trying a voice out (gear menu).
    static func sample(_ l: RayaLanguage) -> String {
        switch l {
        case .arabic: "أهلاً، أنا رايا. هذا صوتي الآن."
        case .german: "Hallo, ich bin Raya. So klinge ich jetzt."
        case .english: "Hi, I'm Raya. This is how I sound now."
        }
    }

    /// The status line's word for listening.
    static func listening(_ l: RayaLanguage) -> String {
        switch l {
        case .arabic: "رايا تستمع…"
        case .german: "Raya hört zu…"
        case .english: "Raya is listening…"
        }
    }

    static func thinking(_ l: RayaLanguage) -> String {
        switch l {
        case .arabic: "رايا تفكر…"
        case .german: "Raya denkt nach…"
        case .english: "Raya is thinking…"
        }
    }
}
