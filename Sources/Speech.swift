import AppKit
import AVFoundation
import Foundation
import Observation

/// Speaks Fen's replies and questions out loud using local Kokoro-82M (MLX) when installed,
/// falling back to macOS's built-in on-device voices (`AVSpeechSynthesizer`).
@MainActor @Observable final class Speaker {
    enum Engine: String, Equatable {
        case kokoro
        case system
    }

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
        var kokoroSpeed: Double {
            switch self {
            case .slow: 0.88
            case .normal: 1.0
            case .fast: 1.15
            }
        }
    }

    struct Option: Identifiable, Equatable {
        let id: String
        let name: String
        let label: String
        let language: String
        let engine: Engine
        let quality: Int

        var badge: String? {
            switch engine {
            case .kokoro: "Neural"
            case .system: quality >= 3 ? "Premium" : quality == 2 ? "Enhanced" : nil
            }
        }
    }

    struct RawVoice {
        let id: String
        let name: String
        let language: String
        let quality: Int
        let isNovelty: Bool
    }

    static let kokoroVoices: [Option] = [
        Option(id: "kokoro:af_heart", name: "Heart", label: "Heart (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:af_sky", name: "Sky", label: "Sky (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:af_bella", name: "Bella", label: "Bella (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:af_nova", name: "Nova", label: "Nova (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:af_sarah", name: "Sarah", label: "Sarah (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:am_michael", name: "Michael", label: "Michael (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:am_fenrir", name: "Fenrir", label: "Fenrir (US)", language: "en-US", engine: .kokoro, quality: 4),
        Option(id: "kokoro:bf_emma", name: "Emma", label: "Emma (UK)", language: "en-GB", engine: .kokoro, quality: 4),
        Option(id: "kokoro:bm_george", name: "George", label: "George (UK)", language: "en-GB", engine: .kokoro, quality: 4),
    ]

    static let kokoroDir = URL.applicationSupportDirectory.appending(path: "Dot/kokoro")
    static let kokoroPython = kokoroDir.appending(path: ".venv/bin/python")
    static let kokoroWorker = kokoroDir.appending(path: "worker.py")

    private static let workerSource = #"""
import json, os, sys, traceback

proto = os.fdopen(os.dup(1), "w", buffering=1)
os.dup2(2, 1)
sys.stdout = sys.stderr

def emit(obj):
    proto.write(json.dumps(obj) + "\n")
    proto.flush()

try:
    import numpy as np
    import soundfile as sf
    from mlx_audio.tts.utils import load_model

    model = load_model("mlx-community/Kokoro-82M-bf16")
    emit({"ready": True})
except Exception as e:
    emit({"ready": False, "error": f"{type(e).__name__}: {e}"})
    sys.exit(1)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    req_id = None
    try:
        req = json.loads(line)
        req_id = req.get("id")
        text = req["text"]
        voice = req.get("voice", "af_heart")
        speed = float(req.get("speed", 1.0))
        out = req["out"]
        lang_code = "b" if voice.startswith("b") else "a"
        chunks = []
        sr = 24000
        for r in model.generate(text=text, voice=voice, speed=speed, lang_code=lang_code):
            chunks.append(np.asarray(r.audio, dtype=np.float32))
            sr = getattr(r, "sample_rate", 24000) or 24000
        if not chunks:
            raise RuntimeError("No audio generated")
        audio = np.concatenate(chunks)
        sf.write(out, audio, sr)
        emit({"id": req_id, "ok": True})
    except Exception as e:
        emit({"id": req_id, "ok": False, "error": f"{type(e).__name__}: {e}"})
"""#

    // MARK: Delegate bridges

    private final class SynthBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        var onWord: (@MainActor (ObjectIdentifier) -> Void)?
        var onEnd: (@MainActor (ObjectIdentifier) -> Void)?

        func speechSynthesizer(_: AVSpeechSynthesizer, willSpeakRangeOfSpeechString _: NSRange, utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance), cb = onWord
            Task { @MainActor in cb?(id) }
        }
        func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance), cb = onEnd
            Task { @MainActor in cb?(id) }
        }
        func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance), cb = onEnd
            Task { @MainActor in cb?(id) }
        }
    }

    private final class PlayerBridge: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
        var onEnd: (@MainActor (ObjectIdentifier) -> Void)?

        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
            let id = ObjectIdentifier(player), cb = onEnd
            Task { @MainActor in cb?(id) }
        }
        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error _: (any Error)?) {
            let id = ObjectIdentifier(player), cb = onEnd
            Task { @MainActor in cb?(id) }
        }
    }

    // MARK: Warm Kokoro MLX worker

    private final class LineReader: @unchecked Sendable {
        private let handle: FileHandle
        private let lock = NSLock()
        private var buffer = Data()

        init(handle: FileHandle, onLine: @escaping @MainActor (String) -> Void, onEOF: @escaping @MainActor () -> Void) {
            self.handle = handle
            handle.readabilityHandler = { [weak self] fh in
                guard let self else { return }
                let chunk = fh.availableData
                if chunk.isEmpty {
                    fh.readabilityHandler = nil
                    Task { @MainActor in onEOF() }
                    return
                }
                let lines = self.lock.withLock { () -> [String] in
                    self.buffer.append(chunk)
                    var out: [String] = []
                    while let nl = self.buffer.firstIndex(of: 0x0A) {
                        var slice = self.buffer[self.buffer.startIndex..<nl]
                        if slice.last == 0x0D { slice = slice.dropLast() }
                        if let line = String(data: Data(slice), encoding: .utf8) {
                            out.append(line)
                        }
                        self.buffer.removeSubrange(self.buffer.startIndex...nl)
                    }
                    return out
                }
                if !lines.isEmpty {
                    Task { @MainActor in
                        for line in lines { onLine(line) }
                    }
                }
            }
        }

        func stop() {
            handle.readabilityHandler = nil
        }
    }

    @MainActor private final class KokoroEngine {
        var onLoading: ((Bool) -> Void)?

        private var process: Process?
        private var stdin: FileHandle?
        private var lineReader: LineReader?
        private var idleTask: Task<Void, Never>?
        private var ready = false
        private var readyWaiters: [CheckedContinuation<Void, Error>] = []
        private var pending: [Int: CheckedContinuation<URL, Error>] = [:]
        private var paths: [Int: URL] = [:]
        private var cancelled: Set<Int> = []
        private var nextID = 0

        private struct EngineError: LocalizedError {
            let message: String
            var errorDescription: String? { message }
        }

        private func scheduleIdleShutdown() {
            idleTask?.cancel()
            idleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self, self.pending.isEmpty else { return }
                self.shutdown()
            }
        }

        func warm() async {
            do {
                try await ensureStarted()
                scheduleIdleShutdown()
            } catch {
                NSLog("Fen: Kokoro warm failed: %@", "\(error)")
            }
        }

        func shutdown() {
            idleTask?.cancel(); idleTask = nil
            lineReader?.stop(); lineReader = nil
            if let p = process, p.isRunning { p.terminate() }
            process = nil; stdin = nil; ready = false
            onLoading?(false)
            let err = EngineError(message: "Kokoro worker stopped")
            let rw = readyWaiters; readyWaiters = []
            rw.forEach { $0.resume(throwing: err) }
            let pw = pending; pending = [:]
            pw.values.forEach { $0.resume(throwing: err) }
            for url in paths.values { try? FileManager.default.removeItem(at: url) }
            paths = [:]; cancelled = []
        }

        private func ensureWorkerScript() throws {
            let fm = FileManager.default
            try fm.createDirectory(at: Speaker.kokoroDir, withIntermediateDirectories: true)
            let existing = try? String(contentsOf: Speaker.kokoroWorker, encoding: .utf8)
            if existing != Speaker.workerSource {
                try Speaker.workerSource.write(to: Speaker.kokoroWorker, atomically: true, encoding: .utf8)
            }
        }

        private func ensureStarted() async throws {
            if ready, process?.isRunning == true { return }
            if process?.isRunning != true {
                try ensureWorkerScript()
                let p = Process(), inPipe = Pipe(), outPipe = Pipe()
                p.executableURL = Speaker.kokoroPython
                p.arguments = [Speaker.kokoroWorker.path]
                var env = Shell.environment()
                env["PYTHONUNBUFFERED"] = "1"
                env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
                env["TOKENIZERS_PARALLELISM"] = "false"
                if let espeak = ["/opt/homebrew/lib/libespeak-ng.dylib", "/usr/local/lib/libespeak-ng.dylib"].first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    env["PHONEMIZER_ESPEAK_LIBRARY"] = espeak
                }
                env["DYLD_FALLBACK_LIBRARY_PATH"] = "/opt/homebrew/lib:/usr/local/lib"
                p.environment = env
                p.standardInput = inPipe
                p.standardOutput = outPipe
                p.standardError = FileHandle.nullDevice
                try p.run()
                process = p
                stdin = inPipe.fileHandleForWriting
                ready = false
                onLoading?(true)
                lineReader = LineReader(
                    handle: outPipe.fileHandleForReading,
                    onLine: { [weak self] line in
                        guard let self, self.process === p else { return }
                        self.handleLine(line)
                    },
                    onEOF: { [weak self] in
                        guard let self, self.process === p else { return }
                        self.shutdown()
                    }
                )
            }
            let waitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(45))
                guard !Task.isCancelled, let self, !self.ready else { return }
                self.shutdown()
            }
            defer { waitTask.cancel() }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if ready { cont.resume() } else { readyWaiters.append(cont) }
            }
        }

        private func handleLine(_ line: String) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            if let isReady = obj["ready"] as? Bool {
                onLoading?(false)
                let waiters = readyWaiters; readyWaiters = []
                if isReady {
                    ready = true
                    waiters.forEach { $0.resume() }
                } else {
                    let msg = obj["error"] as? String ?? "Kokoro failed to start"
                    let err = EngineError(message: msg)
                    waiters.forEach { $0.resume(throwing: err) }
                    shutdown()
                }
                return
            }
            guard let id = (obj["id"] as? NSNumber)?.intValue else { return }
            let url = paths.removeValue(forKey: id)
            if cancelled.remove(id) != nil {
                if let url { try? FileManager.default.removeItem(at: url) }
                return
            }
            guard let cont = pending.removeValue(forKey: id) else {
                if let url { try? FileManager.default.removeItem(at: url) }
                return
            }
            if obj["ok"] as? Bool == true, let url, FileManager.default.fileExists(atPath: url.path) {
                cont.resume(returning: url)
            } else {
                if let url { try? FileManager.default.removeItem(at: url) }
                cont.resume(throwing: EngineError(message: obj["error"] as? String ?? "Kokoro synthesis failed"))
            }
        }

        func synthesize(text: String, voice: String, speed: Double) async throws -> URL {
            idleTask?.cancel()
            defer { scheduleIdleShutdown() }
            try await ensureStarted()
            try Task.checkCancellation()
            guard let stdin else { throw EngineError(message: "Kokoro worker unavailable") }
            nextID += 1
            let id = nextID
            let out = FileManager.default.temporaryDirectory.appending(path: "fen-tts-\(UUID().uuidString).wav")
            let payload: [String: Any] = ["id": id, "text": text, "voice": voice, "speed": speed, "out": out.path]
            let line = try JSONSerialization.data(withJSONObject: payload) + Data("\n".utf8)
            return try await withTaskCancellationHandler {
                let timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(25))
                    guard !Task.isCancelled, let self, let cont = self.pending.removeValue(forKey: id) else { return }
                    self.cancelled.insert(id)
                    if let url = self.paths.removeValue(forKey: id) { try? FileManager.default.removeItem(at: url) }
                    cont.resume(throwing: EngineError(message: "Kokoro synthesis timed out"))
                }
                defer { timeoutTask.cancel() }
                return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                    paths[id] = out
                    pending[id] = cont
                    do {
                        try stdin.write(contentsOf: line)
                    } catch {
                        pending.removeValue(forKey: id)
                        paths.removeValue(forKey: id)
                        cont.resume(throwing: error)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cancelled.insert(id)
                    if let url = self.paths.removeValue(forKey: id) { try? FileManager.default.removeItem(at: url) }
                    if let cont = self.pending.removeValue(forKey: id) { cont.resume(throwing: CancellationError()) }
                }
            }
        }
    }

    // MARK: Settings & state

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
    private(set) var loading = false
    private(set) var word = 0
    private(set) var level = 0.0
    private(set) var kokoroInstalled = false
    private(set) var systemVoices: [Option] = []

    var available: [Option] { (kokoroInstalled ? Self.kokoroVoices : []) + systemVoices }

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let synthBridge = SynthBridge()
    @ObservationIgnored private let playerBridge = PlayerBridge()
    @ObservationIgnored private let kokoro = KokoroEngine()
    @ObservationIgnored private var activeSynth: (id: ObjectIdentifier, done: CheckedContinuation<Void, Never>, guardTask: Task<Void, Never>)?
    @ObservationIgnored private var activePlayer: (id: ObjectIdentifier, player: AVAudioPlayer, url: URL, done: CheckedContinuation<Void, Never>, meterTask: Task<Void, Never>, guardTask: Task<Void, Never>)?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    init() {
        on = UserDefaults.standard.object(forKey: "speak") as? Bool ?? true
        voiceID = UserDefaults.standard.string(forKey: "voiceID") ?? ""
        pace = UserDefaults.standard.string(forKey: "voicePace").flatMap(Pace.init) ?? .normal
        synth.delegate = synthBridge
        kokoro.onLoading = { [weak self] in self?.loading = $0 }
        synthBridge.onWord = { [weak self] id in
            guard let self, self.activeSynth?.id == id else { return }
            self.word += 1
        }
        synthBridge.onEnd = { [weak self] id in
            guard let self, let current = self.activeSynth, current.id == id else { return }
            self.activeSynth = nil
            self.speaking = false
            self.level = 0
            current.guardTask.cancel()
            current.done.resume()
        }
        playerBridge.onEnd = { [weak self] id in
            guard let self, let current = self.activePlayer, current.id == id else { return }
            self.finishPlayer(current)
        }
        refresh()
    }

    func refresh() {
        kokoroInstalled = FileManager.default.isExecutableFile(atPath: Self.kokoroPython.path)
        let raw = AVSpeechSynthesisVoice.speechVoices().map {
            RawVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue, isNovelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }
        systemVoices = Self.curate(raw)
    }

    var selected: Option? {
        if let match = available.first(where: { $0.id == voiceID }) { return match }
        return kokoroInstalled ? Self.kokoroVoices.first : systemVoices.first
    }

    var summary: String {
        guard on else { return "Off" }
        return selected?.label.replacingOccurrences(of: #"\s*\([^)]*\)$"#, with: "", options: .regularExpression) ?? "On"
    }

    func warm() async {
        guard on, kokoroInstalled else { return }
        await kokoro.warm()
    }

    func shutdown() {
        stop()
        kokoro.shutdown()
    }

    private func finishPlayer(_ current: (id: ObjectIdentifier, player: AVAudioPlayer, url: URL, done: CheckedContinuation<Void, Never>, meterTask: Task<Void, Never>, guardTask: Task<Void, Never>)) {
        activePlayer = nil
        speaking = false
        level = 0
        current.meterTask.cancel()
        current.guardTask.cancel()
        current.player.stop()
        try? FileManager.default.removeItem(at: current.url)
        current.done.resume()
    }

    func stop() {
        previewTask?.cancel()
        previewTask = nil
        if let current = activePlayer {
            finishPlayer(current)
        }
        if let current = activeSynth {
            activeSynth = nil
            speaking = false
            level = 0
            current.guardTask.cancel()
            synth.stopSpeaking(at: .immediate)
            current.done.resume()
        } else if synth.isSpeaking {
            speaking = false
            level = 0
            synth.stopSpeaking(at: .immediate)
        }
    }

    func say(_ text: String) async {
        let clean = Self.spoken(text)
        guard on, !clean.isEmpty, !Task.isCancelled else { return }
        stop()
        if let choice = selected, choice.engine == .kokoro, kokoroInstalled {
            let rawVoice = String(choice.id.dropFirst("kokoro:".count))
            do {
                let url = try await kokoro.synthesize(text: clean, voice: rawVoice, speed: pace.kokoroSpeed)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                await playWAV(url)
                return
            } catch is CancellationError {
                return
            } catch {
                NSLog("Fen: Kokoro TTS failed (%@), falling back to macOS voice", "\(error)")
            }
        }
        guard !Task.isCancelled else { return }
        await saySystem(clean)
    }

    private func playWAV(_ url: URL) async {
        guard let player = try? AVAudioPlayer(contentsOf: url) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        player.isMeteringEnabled = true
        player.delegate = playerBridge
        player.prepareToPlay()
        let id = ObjectIdentifier(player)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                speaking = true
                let meterTask = Task { @MainActor [weak self, weak player] in
                    var prev = 0.0
                    while !Task.isCancelled, let self, let player, self.activePlayer?.id == id {
                        player.updateMeters()
                        let db = Double(player.averagePower(forChannel: 0))
                        let norm = max(0, min(1, (db + 50) / 50))
                        self.level = norm
                        if norm > 0.22 && prev <= 0.22 { self.word += 1 }
                        prev = norm
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                let timeout = max(15, player.duration + 5)
                let guardTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, let current = self.activePlayer, current.id == id else { return }
                    self.finishPlayer(current)
                }
                activePlayer = (id, player, url, done, meterTask, guardTask)
                if !player.play(), let current = activePlayer, current.id == id {
                    finishPlayer(current)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let current = self.activePlayer, current.id == id else { return }
                self.finishPlayer(current)
            }
        }
    }

    private func saySystem(_ clean: String) async {
        let utterance = AVSpeechUtterance(string: clean)
        let systemPick = systemVoices.first { $0.id == voiceID } ?? systemVoices.first
        utterance.voice = systemPick.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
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
                    guard let self, let current = self.activeSynth, current.id == id else { return }
                    self.activeSynth = nil
                    self.speaking = false
                    self.level = 0
                    self.synth.stopSpeaking(at: .immediate)
                    current.done.resume()
                }
                activeSynth = (id, done, guardTask)
                synth.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeSynth?.id == id else { return }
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

    static func installKokoro() {
        let file = FileManager.default.temporaryDirectory.appending(path: "Install Fen Neural Voice.command")
        let script = """
        #!/bin/sh
        set -e
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        clear
        echo "Installing local Kokoro-82M neural voice for Fen..."
        echo
        if ! command -v brew >/dev/null 2>&1; then
          echo "Homebrew is required. Install it from https://brew.sh and run this again."
          exit 1
        fi
        if ! command -v espeak-ng >/dev/null 2>&1; then
          brew install espeak-ng
        fi
        if ! command -v uv >/dev/null 2>&1; then
          brew install uv
        fi
        DIR="$HOME/Library/Application Support/Dot/kokoro"
        mkdir -p "$DIR"
        uv venv --python 3.12 "$DIR/.venv"
        uv pip install --python "$DIR/.venv/bin/python" "mlx-audio" "misaki[en]" soundfile numpy
        uv pip install --python "$DIR/.venv/bin/python" "https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/en_core_web_sm-3.8.0-py3-none-any.whl"
        uv pip uninstall --python "$DIR/.venv/bin/python" spacy-curated-transformers curated-transformers || true
        PHONEMIZER_ESPEAK_LIBRARY="/opt/homebrew/lib/libespeak-ng.dylib" DYLD_FALLBACK_LIBRARY_PATH="/opt/homebrew/lib:/usr/local/lib" "$DIR/.venv/bin/python" -c "from mlx_audio.tts.utils import load_model; m = load_model('mlx-community/Kokoro-82M-bf16'); list(m.generate(text='Ready.', voice='af_heart', speed=1.0, lang_code='a'))"
        echo
        echo "Done! You can close this window and go back to Fen."
        """
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch {
            NSLog("Fen: failed to open Kokoro installer: %@", "\(error)")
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
        return region.isEmpty ? name : "\(name) (\(region))"
    }

    private static func score(_ v: RawVoice) -> Int {
        v.quality * 10 + (v.id.contains("super-compact") ? 0 : 2) + (v.id.contains("premium") ? 5 : 0)
    }

    static func curate(_ raw: [RawVoice], preferredLocale: String = Locale.current.identifier) -> [Option] {
        let pref = localeParts(preferredLocale)
        let kept = raw.filter { v in
            guard !v.isNovelty else { return false }
            let id = v.id.lowercased()
            if id.contains(".eloquence.") || id.hasPrefix("com.apple.speech.synthesis.voice.") || id.contains("siri") { return false }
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
                engine: .system,
                quality: v.quality
            )
        }
        return options.sorted { a, b in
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

        Guard.must(label(name: "Zoe", identifier: "com.apple.voice.premium.en-US.Zoe", language: "en-US") == "Zoe (US)", "label Zoe US")
        Guard.must(label(name: "Daniel", identifier: "com.apple.voice.compact.en-GB.Daniel", language: "en-GB") == "Daniel (UK)", "label Daniel UK")
        Guard.must(label(name: "Samantha", identifier: "com.apple.voice.compact.en-US.Samantha", language: "en-US") == "Samantha (US)", "label Samantha US")

        let sample = [
            RawVoice(id: "com.apple.eloquence.en-US.Eddy", name: "Eddy", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.speech.synthesis.voice.Zarvox", name: "Zarvox", language: "en-US", quality: 1, isNovelty: true),
            RawVoice(id: "com.apple.speech.synthesis.voice.Albert", name: "Albert", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.siri.natural.Simone", name: "Voice 2", language: "en-US", quality: 2, isNovelty: false),
            RawVoice(id: "com.apple.siri.natural.Minji", name: "Voice 2", language: "ko-KR", quality: 2, isNovelty: false),
            RawVoice(id: "com.apple.voice.super-compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1, isNovelty: false),
            RawVoice(id: "com.apple.voice.enhanced.en-GB.Daniel", name: "Daniel", language: "en-GB", quality: 2, isNovelty: false),
            RawVoice(id: "com.apple.voice.premium.en-US.Zoe", name: "Zoe", language: "en-US", quality: 3, isNovelty: false),
        ]
        let curated = curate(sample, preferredLocale: "en_US")
        Guard.must(curated.map(\.id) == [
            "com.apple.voice.premium.en-US.Zoe",
            "com.apple.voice.enhanced.en-GB.Daniel",
            "com.apple.voice.compact.en-US.Samantha",
        ], "curate order and filtering: \(curated.map(\.id))")
        Guard.must(curated[0].badge == "Premium" && curated[1].badge == "Enhanced" && curated[2].badge == nil, "system voice badges")

        Guard.must(!kokoroVoices.isEmpty && kokoroVoices[0].id == "kokoro:af_heart" && kokoroVoices[0].badge == "Neural", "kokoro presets")
        Guard.must(Pace.slow.rate < Pace.normal.rate && Pace.normal.rate < Pace.fast.rate, "pace ordering")
        Guard.must(Pace.slow.kokoroSpeed < Pace.normal.kokoroSpeed && Pace.normal.kokoroSpeed < Pace.fast.kokoroSpeed, "kokoro speed ordering")
        for p in Pace.allCases {
            Guard.must(p.rate >= AVSpeechUtteranceMinimumSpeechRate && p.rate <= AVSpeechUtteranceMaximumSpeechRate, "pace bounds \(p)")
        }
    }
}
