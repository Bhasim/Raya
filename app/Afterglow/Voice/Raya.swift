import AudioToolbox
import AVFoundation
import Metal
import QuartzCore
import Speech
import SwiftUI
import simd

/// Raya, the voice assistant. While she is on, the phone listens for her wake phrase ("Hey Raya",
/// "يا رايا") with on-device speech recognition; what follows the phrase is a command. Simple
/// commands are matched on the phone (RayaMatcher); the rest goes, as text only, to Gemini with
/// function calling. Every command is from a whitelist and validated (RayaCommand). She answers
/// with a short spoken confirmation and a status line under the view. Logs [Raya], never the
/// key and never what was heard.
@MainActor
final class Raya: NSObject {
    enum Phase: Equatable { case off, waiting, command, thinking, speaking }

    private(set) var phase: Phase = .off {
        didSet { if phase != oldValue { log("[Raya] \(oldValue) -> \(phase)") } }
    }
    /// Carries out a command; false when it could not (the window isn't open).
    var perform: ((RayaCommand) -> Bool)?
    let panel: ScenePanel

    private let settings: Settings
    private var suspended: Set<String> = []
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var listeningLocale = ""
    private var transcript = ""
    private var lastChange: Double = 0
    private var taskStarted: Double = 0
    private var wakeRemainder: String?
    private var restartAt: Double = 0
    private var failures = 0
    private var permission: Bool?
    private var askingPermission = false
    private var categoryBefore: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private let synthesizer = AVSpeechSynthesizer()
    private var afterSpeech: Phase = .off
    /// When speaking or thinking must be over by. The speech synthesizer sometimes never reports
    /// the end of an utterance; Raya then waited for it forever and stopped listening after her
    /// first answer (second phone round, 2026-11-30).
    private var phaseDeadline: Double = 0
    private var heardLine = ""
    private var replyLine = ""
    private var statusUntil: Double = 0
    private var gemini: Task<Void, Never>?
    private var toldWakeInEnglish = false
    /// After an answer she keeps listening for the next command without her name, for a few
    /// seconds (the owner: she took one command and then stopped).
    private var followUp = false
    private var pendingFollow = false
    private var lastReplyNorm = ""
    /// The phone's speech once never ended and stayed "speaking": she then uses the plain voice.
    private var speechHung = false
    private var player: AVAudioPlayer?
    private var speechToken = 0
    private var observers: [NSObjectProtocol] = []

    /// A wake phrase then this long without a new word ends the sentence.
    static let pause = 1.2
    /// A command after "Yes?": how long to wait for it.
    static let commandWindow = 8.0
    /// Listening restarts this often while waiting, so a transcript never grows long.
    /// Listening restarts after this long without her name, so a transcript never grows long. Longer
    /// than at first (50 s): each restart is a moment she can't hear.
    static let segment = 110.0

    init(device: MTLDevice, settings: Settings) {
        self.settings = settings
        panel = ScenePanel(device: device, pixelWidth: 1600, pixelHeight: 240)
        panel.pane.widthMeters = 0.9
        super.init()
        synthesizer.delegate = self
        // A phone call, Siri or a route change stops the microphone without telling the
        // recogniser; she then went deaf until the app restarted.
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { self?.audioChanged(began ? "interruption began" : "interruption ended") }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audioChanged("audio engine changed") }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audioChanged("media services reset") }
        })
    }

    private func audioChanged(_ why: String) {
        guard phase == .waiting || phase == .command else { return }
        log("[Raya] \(why): listening again")
        stopListening()
        phase = .off
        restartAt = CACurrentMediaTime() + 0.5
    }

    var language: RayaLanguage { RayaLanguage(rawValue: settings.rayaLanguage) ?? .arabic }
    var model: String { UserDefaults.standard.string(forKey: "raya.model") ?? GeminiClient.defaultModel }

    /// Raya stops listening while something else needs the microphone (dictation, the voice
    /// passcode) or the app is locked, and starts again when every reason is gone.
    func setSuspended(_ reason: String, _ on: Bool) {
        if on {
            let inserted = suspended.insert(reason).inserted
            // At once, before the other user of the microphone starts in this same turn.
            if inserted { goQuiet() }
        } else {
            suspended.remove(reason)
        }
    }

    /// Stops listening and speaking and gives the audio back.
    private func goQuiet() {
        if phase == .waiting || phase == .command { stopListening(); phase = .off }
        if phase == .speaking { afterSpeech = .off; synthesizer.stopSpeaking(at: .immediate); phase = .off }
        restoreAudio()
    }

    // MARK: The loop

    /// Called every frame from the renderer: starts, restarts and ends listening.
    func tick(time now: Double) {
        let want = settings.rayaEnabled && suspended.isEmpty && ProcessInfo.processInfo.thermalState != .critical
        guard want else {
            if (phase != .off && phase != .thinking) || categoryBefore != nil { goQuiet() }
            return
        }
        if permission == nil {
            if !askingPermission { askPermission() }
            return
        }
        guard permission == true else { return }
        switch phase {
        case .off:
            if now >= restartAt {
                let follow = pendingFollow
                pendingFollow = false
                startListening(follow ? .command : .waiting, now: now)
            }
        case .waiting:
            if wakeRemainder != nil, now - lastChange > Self.pause {
                woke(now: now)
            } else if now - taskStarted > Self.segment || transcript.count > 300 {
                stopListening()
                startListening(.waiting, now: now)
            }
        case .command:
            let said = !transcript.trimmingCharacters(in: .whitespaces).isEmpty
            if (said && now - lastChange > Self.pause) || now - taskStarted > Self.commandWindow {
                let text = transcript
                stopListening()
                if followUp && !said {
                    // Nothing more was said: back to waiting for her name, without a word.
                    followUp = false
                    phase = .off
                    restartAt = now + 0.2
                } else {
                    handle(text)
                }
            }
        case .speaking:
            // Not asked of the synthesizer: it can say "speaking" for ever without a sound (the
            // third phone round's log: nothing after her first answer, 90 s later still "speaking").
            if now > phaseDeadline {
                log("[Raya] Speech did not end in time (synthesizer speaking: \(synthesizer.isSpeaking)); stopped, listening again")
                speechHung = true
                synthesizer.stopSpeaking(at: .immediate)
                player?.stop()
                player = nil
                finishedSpeaking()
            }
        case .thinking:
            if now > phaseDeadline {
                log("[Raya] No answer in time; listening again")
                gemini?.cancel()
                phase = .off
                restartAt = now
            }
        }
    }

    private func askPermission() {
        askingPermission = true
        Task { @MainActor in
            let speech = await Dictation.askSpeechPermission()
            let microphone = await AVAudioApplication.requestRecordPermission()
            self.permission = speech == .authorized && microphone
            self.askingPermission = false
            log("[Raya] Permission \(self.permission == true ? "given" : "refused")")
            if self.permission != true { self.show(heard: "", reply: RayaPhrases.say(.noPermission, self.language), seconds: 10) }
        }
    }

    /// The recogniser for listening: the chosen language when it runs on the phone, else English
    /// on the phone for the wake phrase, else none (always-on listening never goes to a server).
    private func wakeRecognizer() -> SFSpeechRecognizer? {
        if let r = SFSpeechRecognizer(locale: Locale(identifier: language.localeID)), r.isAvailable, r.supportsOnDeviceRecognition { return r }
        if let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), r.isAvailable, r.supportsOnDeviceRecognition {
            if !toldWakeInEnglish { toldWakeInEnglish = true; show(heard: "", reply: RayaPhrases.say(.wakeInEnglish, language), seconds: 8) }
            return r
        }
        return nil
    }

    private func startListening(_ next: Phase, now: Double) {
        let recognizer: SFSpeechRecognizer?
        if next == .waiting {
            recognizer = wakeRecognizer()
            if recognizer == nil {
                show(heard: "", reply: RayaPhrases.say(.noOnDevice, language), seconds: 10)
                log("[Raya] No on-device recognition for \(language.localeID) or en-US; not listening")
                restartAt = now + 60
                return
            }
        } else {
            // The command alone may use Apple's server where the phone has no on-device model.
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.localeID))
        }
        guard let recognizer, recognizer.isAvailable else { backOff(now: now, why: "recogniser unavailable"); return }
        do {
            let session = AVAudioSession.sharedInstance()
            if categoryBefore == nil { categoryBefore = (session.category, session.mode, session.categoryOptions) }
            if session.category != .playAndRecord {
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            }
            try session.setActive(true)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            // Tells recognition to expect her name: without it "يا رايا" came out as other words
            // and she answered about one call in three (second phone round, 2026-11-30).
            request.contextualStrings = RayaMatcher.contextualStrings
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { backOff(now: now, why: "no input format"); return }
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Dictation.tap(into: request))
            tapInstalled = true
            self.engine = engine
            self.request = request
            engine.prepare()
            try engine.start()
            transcript = ""
            wakeRemainder = nil
            lastChange = now
            taskStarted = now
            listeningLocale = recognizer.locale.identifier
            let started = now
            task = recognizer.recognitionTask(with: request, resultHandler: Dictation.resultHandler { [weak self] heard, done in
                self?.recognized(heard, done: done, started: started)
            })
            phase = next
            if next == .command { show(heard: "", reply: RayaPhrases.listening(language), seconds: Self.commandWindow + 1) }
            log("[Raya] Listening for \(next == .waiting ? "the wake phrase" : "a command") (\(listeningLocale)\(request.requiresOnDeviceRecognition ? ", on device" : ""))")
        } catch {
            stopListening()
            backOff(now: now, why: error.localizedDescription)
        }
    }

    private func recognized(_ heard: String?, done: Bool, started: Double) {
        guard started == taskStarted, phase == .waiting || phase == .command else { return }
        let now = CACurrentMediaTime()
        if let heard, heard != transcript {
            transcript = heard
            lastChange = now
            failures = 0
            if phase == .waiting, let after = RayaMatcher.afterWake(heard) { wakeRemainder = after }
        }
        guard done else { return }
        // The recogniser ended the segment (silence, a time limit, an interruption).
        if phase == .waiting {
            if wakeRemainder != nil { woke(now: now) }
            else if transcript.isEmpty && now - started < 2 { stopListening(); backOff(now: now, why: "recognition ended at once") }
            else { stopListening(); phase = .off; restartAt = now + 0.3 }
        } else {
            let text = transcript
            stopListening()
            handle(text)
        }
    }

    private func woke(now: Double) {
        let remainder = (wakeRemainder ?? "").trimmingCharacters(in: .whitespaces)
        let sameLanguage = listeningLocale.hasPrefix(language.code)
        stopListening()
        followUp = false
        log("[Raya] Wake phrase heard")
        // A short tone the moment she hears her name, so the user knows she is listening.
        AudioServicesPlaySystemSound(1113)
        if !remainder.isEmpty && sameLanguage {
            handle(remainder)
        } else {
            speak(RayaPhrases.say(.yes, language), then: .command)
        }
    }

    private func backOff(now: Double, why: String) {
        failures += 1
        // At most five seconds deaf: longer waits made her seem to ignore people (2026-11-30).
        let wait = min(5, pow(2, Double(min(failures, 4))) / 2)
        restartAt = now + wait
        phase = .off
        log("[Raya] Not listening (\(why)); trying again in \(Int(wait)) s")
    }

    /// Diagnostic mode (gear menu): what was heard goes to this phone's own session log, to find
    /// how recognition writes her name. Off by default; nothing leaves the phone.
    static var diagnostic: Bool { UserDefaults.standard.bool(forKey: "raya.diagnostic") }

    private func stopListening() {
        if Self.diagnostic, !transcript.isEmpty, taskStarted >= 0 { log("[Raya] Heard (diagnostic): \(transcript)") }
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if let engine {
            engine.stop()
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        }
        tapInstalled = false
        engine = nil
        taskStarted = -1
    }

    /// Back to the app's own audio once Raya is off.
    private func restoreAudio() {
        guard let before = categoryBefore else { return }
        categoryBefore = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(before.0, mode: before.1, options: before.2)
    }

    // MARK: Understanding

    private func handle(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Her name said again in the follow-up: what comes after it is the command.
        if let after = RayaMatcher.afterWake(text), !after.isEmpty { text = after }
        guard !text.isEmpty else { speak(RayaPhrases.say(.heardNothing, language), then: .off); return }
        // The microphone can catch the end of her own answer: that is not a command.
        let heardNorm = RayaMatcher.normalize(text)
        if !lastReplyNorm.isEmpty, followUp, lastReplyNorm.contains(heardNorm) || heardNorm.contains(lastReplyNorm) {
            log("[Raya] Ignored her own voice")
            followUp = false
            phase = .off
            restartAt = CACurrentMediaTime() + 0.2
            return
        }
        if let command = RayaMatcher.match(text) {
            log("[Raya] Understood on the phone")
            run([command], heard: text)
            return
        }
        guard let key = RayaKeyStore.load() else {
            show(heard: text, reply: RayaPhrases.say(.noKey, language), seconds: 12)
            speak(RayaPhrases.say(.noKey, language), then: .off, show: false)
            return
        }
        phase = .thinking
        phaseDeadline = CACurrentMediaTime() + 25
        show(heard: text, reply: RayaPhrases.thinking(language), seconds: 15)
        let client = GeminiClient(apiKey: key, model: model)
        let language = self.language
        gemini?.cancel()
        gemini = Task { @MainActor [weak self] in
            let reply: GeminiClient.Reply
            do {
                reply = try await client.interpret(text, language: language)
            } catch let failure as GeminiClient.Failure {
                log("[Raya] Gemini failed: \(failure)")
                let situation: RayaPhrases.Situation
                switch failure {
                case .badKey: situation = .badKey
                case .rateLimited: situation = .rateLimited
                case .timeout: situation = .timeout
                case .offline: situation = .offline
                case .server, .badResponse: situation = .failed
                }
                self?.answer(heard: text, RayaPhrases.say(situation, language), follow: false)
                return
            } catch {
                log("[Raya] Gemini failed: \(error.localizedDescription)")
                self?.answer(heard: text, RayaPhrases.say(.failed, language), follow: false)
                return
            }
            guard let self else { return }
            switch reply {
            case .commands(let commands): self.run(commands, heard: text)
            case .text(let answer): self.answer(heard: text, answer)
            case .nothing: self.answer(heard: text, RayaPhrases.say(.didNotUnderstand, language), follow: false)
            }
        }
    }

    /// The city for "what's the weather?" without one (gear menu).
    static var homeCity: String? {
        let c = UserDefaults.standard.string(forKey: "raya.city")?.trimmingCharacters(in: .whitespaces) ?? ""
        return c.isEmpty ? nil : c
    }

    private func run(_ commands: [RayaCommand], heard: String) {
        // The weather needs the network: Raya fetches it, then says it with the rest.
        if let weather = commands.first(where: { if case .weather = $0 { true } else { false } }), case .weather(let named) = weather {
            let rest = commands.filter { if case .weather = $0 { false } else { true } }
            guard let city = named ?? Self.homeCity else {
                runLocal(rest, heard: heard, extra: RayaPhrases.say(.noCity, language))
                return
            }
            phase = .thinking
        phaseDeadline = CACurrentMediaTime() + 25
            show(heard: heard, reply: RayaPhrases.thinking(language), seconds: 12)
            let language = self.language
            Task { @MainActor [weak self] in
                var line: String
                do {
                    let report = try await RayaWeather().current(city: city, language: language)
                    line = RayaWeather.sentence(report, language)
                    log("[Raya] weather done")
                } catch RayaWeather.Failure.unknownPlace {
                    line = RayaPhrases.say(.unknownCity, language)
                } catch RayaWeather.Failure.offline {
                    line = RayaPhrases.say(.offline, language)
                } catch {
                    line = RayaPhrases.say(.failed, language)
                }
                self?.runLocal(rest, heard: heard, extra: line, credit: "Open-Meteo.com")
            }
            return
        }
        runLocal(commands, heard: heard)
    }

    private func runLocal(_ commands: [RayaCommand], heard: String, extra: String? = nil, credit: String? = nil) {
        var replies: [String] = []
        for command in commands {
            switch command {
            case .time: replies.append(RayaPhrases.time(Date(), language)); continue
            case .date: replies.append(RayaPhrases.date(Date(), language)); continue
            default: break
            }
            let ok = perform?(command) ?? false
            log("[Raya] \(command.logName) \(ok ? "done" : "not possible")")
            replies.append(ok ? RayaPhrases.done(command, language) : RayaPhrases.say(.notFound, language))
        }
        if let extra { replies.append(extra) }
        answer(heard: heard, replies.joined(separator: ". "), credit: credit)
    }

    private func answer(heard: String, _ reply: String, credit: String? = nil, follow: Bool = true) {
        // Open-Meteo's licence asks for its name beside its data: it stays on the line, unspoken.
        show(heard: heard, reply: credit.map { reply + "  · " + $0 } ?? reply, seconds: 8)
        followUp = follow
        lastReplyNorm = RayaMatcher.normalize(reply)
        speak(reply, then: follow ? .command : .off, show: false)
    }

    // MARK: Speaking

    /// The voice source: the iPhone's own (default) or Gemini's (this fork, gear menu).
    static var usesGeminiVoice: Bool { UserDefaults.standard.string(forKey: "raya.voiceSource") == "gemini" }
    static var geminiVoiceName: String { UserDefaults.standard.string(forKey: "raya.geminiVoice") ?? "Kore" }

    private func prepareSpeakerSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            if categoryBefore == nil { categoryBefore = (session.category, session.mode, session.categoryOptions) }
            if session.category != .playAndRecord {
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            }
            try session.setActive(true)
        } catch {
            log("[Raya] Audio for speaking: \(error.localizedDescription)")
        }
    }

    private func speak(_ text: String, then next: Phase, show showLine: Bool = true) {
        if showLine { show(heard: heardLine, reply: text, seconds: 4) }
        afterSpeech = next
        phase = .speaking
        if !settings.rayaEnabled || !suspended.isEmpty { phase = .off; return }
        prepareSpeakerSession()
        speechToken += 1
        let token = speechToken
        if Self.usesGeminiVoice, let key = RayaKeyStore.load() {
            // Gemini's voice: only the reply's words go to Google. If it fails, the phone speaks.
            phaseDeadline = CACurrentMediaTime() + 25
            let voice = Self.geminiVoiceName
            Task { @MainActor [weak self] in
                do {
                    let wav = try await GeminiSpeech(apiKey: key, voice: voice).synthesize(text)
                    guard let self, self.speechToken == token, self.phase == .speaking else { return }
                    let player = try AVAudioPlayer(data: wav)
                    player.delegate = self
                    self.player = player
                    self.phaseDeadline = CACurrentMediaTime() + player.duration + 3
                    log("[Raya] Speaking with Gemini voice \(voice) (\(String(format: "%.1f", player.duration)) s)")
                    if !player.play() { throw GeminiSpeech.Failure.badAudio }
                } catch {
                    log("[Raya] Gemini voice failed (\(error)); the phone speaks instead")
                    guard let self, self.speechToken == token, self.phase == .speaking else { return }
                    self.speakWithPhone(text)
                }
            }
            return
        }
        speakWithPhone(text)
    }

    private func speakWithPhone(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        let voice = Self.voice(for: language, plain: speechHung)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        // About 0.12 s a character, plus room: past it she stops waiting for the synthesizer.
        phaseDeadline = CACurrentMediaTime() + min(30, 2 + Double(text.count) * 0.12)
        log("[Raya] Speaking with \(voice?.name ?? "the default voice") (quality \(voice?.quality.rawValue ?? 0))")
        synthesizer.speak(utterance)
    }

    /// Says a sample in the chosen voice (gear menu). With Raya on it goes through her own
    /// turn-taking; with her off it plays on its own.
    func preview() {
        let sample = RayaPhrases.sample(language)
        if settings.rayaEnabled {
            if phase == .waiting || phase == .command { stopListening() }
            phase = .off
            pendingFollow = false
            followUp = false
            speak(sample, then: .off)
            return
        }
        speechToken += 1
        let token = speechToken
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        if Self.usesGeminiVoice, let key = RayaKeyStore.load() {
            let voice = Self.geminiVoiceName
            Task { @MainActor [weak self] in
                guard let wav = try? await GeminiSpeech(apiKey: key, voice: voice).synthesize(sample), self?.speechToken == token,
                      let player = try? AVAudioPlayer(data: wav) else { self?.previewWithPhone(sample); return }
                self?.player = player
                player.play()
            }
        } else {
            previewWithPhone(sample)
        }
    }

    private func previewWithPhone(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: language, plain: false)
        synthesizer.speak(utterance)
    }

    // MARK: Voices

    /// One of the phone's voices for a language, as the gear menu lists it.
    struct VoiceChoice: Identifiable, Equatable {
        let id: String
        let name: String
        /// "♀" or "♂", then stars for an enhanced (★) or premium (★★) voice.
        let label: String
    }

    static func voiceKey(_ l: RayaLanguage) -> String { "raya.voice." + l.code }

    private static func ranked(_ language: RayaLanguage) -> [AVSpeechSynthesisVoice] {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language.code) }
        let exact = voices.filter { $0.language == language.localeID }
        return (exact.isEmpty ? voices : exact).sorted { a, b in
            // A woman's voice first, then the best quality, then by name.
            if (a.gender == .female) != (b.gender == .female) { return a.gender == .female }
            if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
            return a.name < b.name
        }
    }

    static func choices(for language: RayaLanguage) -> [VoiceChoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language.code) }
            .sorted { a, b in
                if (a.gender == .female) != (b.gender == .female) { return a.gender == .female }
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                return a.name < b.name
            }
            .map { v in
                let sex = v.gender == .female ? "♀" : (v.gender == .male ? "♂" : "·")
                let stars = v.quality.rawValue >= 3 ? " ★★" : (v.quality.rawValue == 2 ? " ★" : "")
                return VoiceChoice(id: v.identifier, name: v.name, label: sex + " " + v.name + stars)
            }
    }

    /// The chosen voice, else a woman's voice of the best quality; `plain` after a hang: the
    /// language's default voice.
    static func voice(for language: RayaLanguage, plain: Bool) -> AVSpeechSynthesisVoice? {
        if plain { return AVSpeechSynthesisVoice(language: language.localeID) }
        if let id = UserDefaults.standard.string(forKey: voiceKey(language)), !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return ranked(language).first ?? AVSpeechSynthesisVoice(language: language.localeID)
    }

    fileprivate func finishedSpeaking() {
        guard phase == .speaking else { return }
        let next = afterSpeech
        afterSpeech = .off
        phase = .off
        player = nil
        let now = CACurrentMediaTime()
        if next == .command {
            // The next command, without her name, after a breath: the end of her own voice is
            // not caught (restartAt), and nothing said in time returns her to waiting.
            pendingFollow = true
            restartAt = now + 0.45
        } else {
            pendingFollow = false
            restartAt = now + 0.3
        }
    }

    // MARK: The status line

    private func show(heard: String, reply: String, seconds: Double) {
        heardLine = heard
        replyLine = reply
        statusUntil = CACurrentMediaTime() + seconds
    }

    /// Whether the status line is up now.
    func statusVisible(time now: Double) -> Bool {
        (phase == .command || phase == .thinking || phase == .speaking || now < statusUntil) && !replyLine.isEmpty
    }

    /// Hangs the line below the view, ahead of the head, level.
    func placeStatus(head: simd_float4x4) {
        let position = head.columns.3.xyz
        var forward = -head.columns.2.xyz
        forward.y = 0
        if simd_length(forward) < 1e-3 { forward = SIMD3(0, 0, -1) }
        forward = simd_normalize(forward)
        panel.pane.centre = position + forward * 1.2 + SIMD3(0, -0.32, 0)
        panel.pane.right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        panel.pane.up = SIMD3(0, 1, 0)
    }

    func renderStatus() {
        panel.set(buttons: [], version: "raya|\(heardLine)|\(replyLine)")
        panel.render(RayaStatusView(heard: heardLine, reply: replyLine))
    }
}

extension Raya: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in log("[Raya] Speech started") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speechHung = false
            self.finishedSpeaking()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishedSpeaking() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finishedSpeaking() }
    }
}

extension RayaCommand {
    /// A name for the log, without what was said, searched or opened.
    var logName: String {
        switch self {
        case .open(let k): "open \(k.rawValue)"
        case .close(let k): "close \(k.rawValue)"
        case .minimize(let k): "minimize \(k.rawValue)"
        case .restore(let k): "restore \(k.rawValue)"
        case .resize(let k, let larger): "resize \(k.rawValue) \(larger ? "larger" : "smaller")"
        case .move(let k): "move \(k.rawValue)"
        case .moveSide(let k, let left): "move \(k.rawValue) \(left ? "left" : "right")"
        case .front(let action): "front \(action)"
        case .startAssistant(let a): "assistant \(a.rawValue)"
        case .screen(let choice): "screen \(choice)"
        case .fullscreen(let on): "fullscreen \(on.map { $0 ? "on" : "off" } ?? "toggle")"
        case .recentre: "recentre"
        case .goHome: "home"
        case .openURL: "open a page"
        case .openSite(let site): "open \(site.rawValue)"
        case .time: "time"
        case .date: "date"
        case .weather: "weather"
        case .search: "search"
        case .passthrough: "passthrough"
        case .hands: "hands"
        case .surfaces: "surfaces"
        }
    }
}

/// The status line in the panels' glass: what was heard, dim, over Raya's answer.
struct RayaStatusView: View {
    let heard: String
    let reply: String

    var body: some View {
        ZStack {
            PanelStyle.glass(radius: 60)
            VStack(spacing: 10) {
                if !heard.isEmpty {
                    Text(verbatim: "“\(heard)”")
                        .font(.system(size: 50, weight: .medium, design: PanelStyle.font))
                        .foregroundStyle(PanelStyle.dim).legible()
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                HStack(spacing: 18) {
                    Image(systemName: "waveform")
                        .font(.system(size: 60, weight: .semibold))
                        .foregroundStyle(PanelStyle.accent).legible()
                    Text(verbatim: reply)
                        .font(.system(size: 66, weight: .semibold, design: PanelStyle.font))
                        .foregroundStyle(PanelStyle.text).legible()
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.horizontal, 50)
        }
    }
}
