import AVFoundation
import Foundation
import Observation

/// Speaks Fen's replies and questions out loud using macOS's on-device voices (preferring Siri).
@MainActor @Observable final class Speaker {
    enum Pace: String, CaseIterable, Identifiable {
        case slow, normal, fast
        var id: String { rawValue }
        var title: String {
            switch self {
            case .slow: "Slower"
            case .normal: "Normal"
            case .fast: "Faster"
            }
        }
        var rate: Float {
            switch self {
            case .slow: 0.46
            case .normal: AVSpeechUtteranceDefaultSpeechRate
            case .fast: 0.56
            }
        }
    }

    struct Option: Identifiable, Equatable {
        let id: String
        let name: String
        let label: String
        let language: String
        let isSiri: Bool
        let quality: Int
    }

    struct RawVoice {
        let id: String
        let name: String
        let language: String
        let quality: Int
        let isNovelty: Bool
    }

    private final class Bridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        var onWord: (@MainActor (ObjectIdentifier) -> Void)?
        var onEnd: (@MainActor (ObjectIdentifier) -> Void)?

        func speechSynthesizer(_: AVSpeechSynthesizer, willSpeakRangeOfSpeechString _: NSRange, utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            let cb = onWord
            Task { @MainActor in cb?(id) }
        }
        func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            let cb = onEnd
            Task { @MainActor in cb?(id) }
        }
        func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            let cb = onEnd
            Task { @MainActor in cb?(id) }
        }
    }

    var on: Bool {
        didSet {
            UserDefaults.standard.set(on, forKey: "speak")
            if !on { stop() }
        }
    }
    var voiceID: String {
        didSet { UserDefaults.standard.set(voiceID, forKey: "voiceID") }
    }
    var pace: Pace {
        didSet { UserDefaults.standard.set(pace.rawValue, forKey: "voicePace") }
    }

    private(set) var speaking = false
    private(set) var word = 0
    private(set) var available: [Option] = []

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let bridge = Bridge()
    @ObservationIgnored private var active: (id: ObjectIdentifier, done: CheckedContinuation<Void, Never>, guardTask: Task<Void, Never>)?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    init() {
        on = UserDefaults.standard.object(forKey: "speak") as? Bool ?? true
        voiceID = UserDefaults.standard.string(forKey: "voiceID") ?? ""
        pace = UserDefaults.standard.string(forKey: "voicePace").flatMap(Pace.init) ?? .normal
        synth.delegate = bridge
        bridge.onWord = { [weak self] id in
            guard let self, self.active?.id == id else { return }
            self.word += 1
        }
        bridge.onEnd = { [weak self] id in
            guard let self, let current = self.active, current.id == id else { return }
            self.active = nil
            self.speaking = false
            current.guardTask.cancel()
            current.done.resume()
        }
        refresh()
    }

    func refresh() {
        let raw = AVSpeechSynthesisVoice.speechVoices().map {
            RawVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue, isNovelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }
        available = Self.curate(raw)
    }

    var selected: Option? {
        available.first { $0.id == voiceID } ?? available.first
    }

    var summary: String {
        guard on else { return "Off" }
        return selected?.label.replacingOccurrences(of: #"\s*\([^)]*\)$"#, with: "", options: .regularExpression) ?? "On"
    }

    func stop() {
        previewTask?.cancel()
        previewTask = nil
        if let current = active {
            active = nil
            speaking = false
            current.guardTask.cancel()
            synth.stopSpeaking(at: .immediate)
            current.done.resume()
        } else if synth.isSpeaking {
            speaking = false
            synth.stopSpeaking(at: .immediate)
        }
    }

    func say(_ text: String) async {
        let clean = Self.spoken(text)
        guard on, !clean.isEmpty, !Task.isCancelled else { return }
        stop()
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = (voiceID.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: voiceID))
            ?? selected.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
            ?? AVSpeechSynthesisVoice(language: Locale.current.identifier)
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = pace.rate
        let id = ObjectIdentifier(utterance)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                speaking = true
                let timeout = max(15, Double(clean.count) / 4)
                let guardTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, let current = self.active, current.id == id else { return }
                    self.active = nil
                    self.speaking = false
                    self.synth.stopSpeaking(at: .immediate)
                    current.done.resume()
                }
                active = (id, done, guardTask)
                synth.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.active?.id == id else { return }
                self.stop()
            }
        }
    }

    func preview(_ text: String) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self else { return }
            await self.say(text)
        }
    }

    // MARK: Voice curation & text cleanup

    private static let regionNames: [String: String] = [
        "US": "US", "GB": "UK", "AU": "AU", "IN": "IN", "IE": "IE",
        "ZA": "ZA", "CA": "CA", "NZ": "NZ", "SG": "SG",
    ]

    private static func localeParts(_ raw: String) -> (lang: String, region: String) {
        let base = raw.split(separator: "@", maxSplits: 1).first.map(String.init) ?? raw
        let parts = base.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        let lang = parts.first?.lowercased() ?? "en"
        let region = parts.count > 1 ? parts[1].uppercased() : ""
        return (lang, region)
    }

    static func label(name: String, identifier: String, language: String) -> String {
        let (_, code) = localeParts(language)
        let region = regionNames[code] ?? code
        let siri = identifier.localizedCaseInsensitiveContains("siri")
        let base = siri && !name.localizedCaseInsensitiveContains("siri") ? "Siri \(name)" : name
        return region.isEmpty ? base : "\(base) (\(region))"
    }

    private static func score(_ v: RawVoice) -> Int {
        let siri = v.id.localizedCaseInsensitiveContains("siri")
        return (siri ? 100 : 0) + v.quality * 10 + (v.id.contains("super-compact") ? 0 : 2) + (v.id.contains("premium") ? 5 : 0)
    }

    static func curate(_ raw: [RawVoice], preferredLocale: String = Locale.current.identifier) -> [Option] {
        let pref = localeParts(preferredLocale)
        let kept = raw.filter { v in
            guard !v.isNovelty else { return false }
            let id = v.id.lowercased()
            if id.contains(".eloquence.") || id.hasPrefix("com.apple.speech.synthesis.voice.") { return false }
            let lang = localeParts(v.language).lang
            return lang == pref.lang || lang == "en"
        }
        var best: [String: RawVoice] = [:]
        for v in kept {
            let key = "\(v.name.lowercased())|\(v.language.lowercased().replacingOccurrences(of: "_", with: "-"))"
            if let existing = best[key], score(existing) >= score(v) { continue }
            best[key] = v
        }
        let options = best.values.map { v in
            Option(
                id: v.id,
                name: v.name,
                label: label(name: v.name, identifier: v.id, language: v.language),
                language: v.language,
                isSiri: v.id.localizedCaseInsensitiveContains("siri"),
                quality: v.quality
            )
        }
        return options.sorted { a, b in
            if a.isSiri != b.isSiri { return a.isSiri }
            if a.quality != b.quality { return a.quality > b.quality }
            let ap = localeParts(a.language), bp = localeParts(b.language)
            let aExact = ap.lang == pref.lang && ap.region == pref.region
            let bExact = bp.lang == pref.lang && bp.region == pref.region
            if aExact != bExact { return aExact }
            let aLang = ap.lang == pref.lang, bLang = bp.lang == pref.lang
            if aLang != bLang { return aLang }
            return a.label < b.label
        }
    }

    static func spoken(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "⌃", with: "Control ")
            .replacingOccurrences(of: "⌥", with: "Option ")
            .replacingOccurrences(of: "⌘", with: "Command ")
            .replacingOccurrences(of: "⇧", with: "Shift ")
            .replacingOccurrences(of: "›", with: ", ")
        s = s.replacingOccurrences(of: #"(?m)^#{1,6}\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
        return s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static func check() {
        Guard.must(spoken("Press ⌃ Space or ⌥ Space") == "Press Control Space or Option Space", "spoken key glyphs")
        Guard.must(spoken("⌘A › **Hello** `world`\n__done__") == "Command A , Hello world done", "spoken markdown cleanup")
        Guard.must(spoken("## Title\n   line   two  ") == "Title line two", "spoken heading and whitespace")

        Guard.must(label(name: "Voice 2", identifier: "com.apple.siri.natural.Simone", language: "en-US") == "Siri Voice 2 (US)", "label Siri US")
        Guard.must(label(name: "Voice 1", identifier: "com.apple.siri.natural.Martha", language: "en-GB") == "Siri Voice 1 (UK)", "label Siri UK")
        Guard.must(label(name: "Samantha", identifier: "com.apple.voice.compact.en-US.Samantha", language: "en-US") == "Samantha (US)", "label Samantha US")

        let sample = [
            RawVoice(id: "com.apple.eloquence.en-US.Eddy", name: "Eddy", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.speech.synthesis.voice.Zarvox", name: "Zarvox", language: "en-US", quality: 1, isNovelty: true),
            RawVoice(id: "com.apple.speech.synthesis.voice.Albert", name: "Albert", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.siri.natural.Minji", name: "Voice 2", language: "ko-KR", quality: 2, isNovelty: false),
            RawVoice(id: "com.apple.voice.super-compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.siri.natural.Martha", name: "Voice 1", language: "en-GB", quality: 2, isNovelty: false),
            RawVoice(id: "com.apple.siri.natural.Simone", name: "Voice 2", language: "en-US", quality: 2, isNovelty: false),
        ]
        let curated = curate(sample, preferredLocale: "en_US")
        Guard.must(curated.map(\.id) == [
            "com.apple.siri.natural.Simone",
            "com.apple.siri.natural.Martha",
            "com.apple.voice.compact.en-US.Samantha",
        ], "curate order and filtering: \(curated.map(\.id))")

        Guard.must(Pace.slow.rate < Pace.normal.rate && Pace.normal.rate < Pace.fast.rate, "pace ordering")
        for p in Pace.allCases {
            Guard.must(p.rate >= AVSpeechUtteranceMinimumSpeechRate && p.rate <= AVSpeechUtteranceMaximumSpeechRate, "pace bounds \(p)")
        }
    }
}
