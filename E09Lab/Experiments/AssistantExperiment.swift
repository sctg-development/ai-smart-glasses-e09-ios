import E09Core
import Foundation

// MARK: - E6 — Assistant loop (microphone → speech-to-text → chat → text-to-speech → A2DP)

/// The whole voice-assistant loop, end to end, with the glasses as microphone and (over A2DP) speaker.
///
/// ## Question it answers
/// Does the loop work on an iPhone, and where does the time go? The report gives the duration of each stage
/// (capture, speech-to-text, chat, text-to-speech, playback start) and which provider answered, so the stage that
/// makes the assistant feel slow can be identified.
///
/// ## Requirements
/// * API keys for at least one provider per stage in *Settings* (Cohere or Gemini for speech-to-text and chat,
///   OpenRouter or Gemini for text-to-speech). They are kept in the Keychain and never logged.
/// * The glasses selected as audio output if you want to *hear* the answer on them (otherwise it plays on the phone).
///
/// ## What you have to do
/// Press Run, then speak into the glasses for the chosen duration. The reply is spoken back. Your speech is sent to
/// the AI providers whose keys you entered, and the transcript and reply are stored in the report.
enum AssistantExperiment {

    static let spec = ExperimentSpec(
        id: "assistant",
        title: "E6 · Assistant loop",
        summary: "Glasses microphone → speech-to-text → chat → text-to-speech → playback, with per-stage timings.",
        instructions: "Needs AI keys in Settings. Press Run and speak into the glasses for the chosen time. Your speech is sent to the providers you configured.",
        parameters: [
            ExperimentParameter(key: "recordSeconds", label: "Speak for", unit: "s", defaultValue: 5, range: 2...20, step: 1),
        ],
        body: run)

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }

        let ai = AIServices(environment: env.settings.aiEnvironment())
        ai.log = { env.log.log("ai", $0) }                       // lines name providers, never keys
        report.set("routing", ai.configurationSummary)
        let missing = [AICapability.stt, .chat, .tts].filter { !ai.isAvailable($0) }
        guard missing.isEmpty else {
            report.verdict(.inconclusive, "no API key for: \(missing.map(\.rawValue).joined(separator: ", ")). Add keys in Settings.")
            return
        }
        guard let decoder = try? OpusMicDecoder() else { report.verdict(.fail, "could not create the Opus decoder"); return }

        // 1. Capture from the glasses' microphone.
        let seconds = context.value("recordSeconds")
        context.progress("SPEAK NOW into the glasses (\(Int(seconds)) s)…")
        var samples: [Int16] = []
        let token = env.ble.addObserver { notification in
            if case .command(let frame, _) = notification, frame.command == E09.Command.receiveVoiceData,
               let pcm = try? decoder.decode(packet: frame.payload) { samples.append(contentsOf: pcm) }
        }
        _ = await env.ble.send(E09.Command.startVoiceRecognition, payload: [E09.Param.none])
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        _ = await env.ble.send(E09.Command.stopVoiceRecognition, payload: [E09.Param.none])
        env.ble.removeObserver(token)
        report.set("capturedSeconds", Double(samples.count) / Double(OpusMicDecoder.sampleRate))
        guard samples.count > OpusMicDecoder.sampleRate / 2 else {
            report.verdict(.fail, "less than half a second of audio arrived from the glasses")
            return
        }
        let wav = WAV.makeMono16(samples: samples, sampleRate: OpusMicDecoder.sampleRate)

        // 2. Speech to text.
        context.progress("Transcribing…")
        let sttStart = ProcessInfo.processInfo.systemUptime
        let transcript: String
        do { transcript = try await ai.transcribe(audioData: wav, fileName: "speech.wav", language: env.settings.language) } catch {
            report.verdict(.fail, "speech-to-text failed: \(error.localizedDescription)")
            return
        }
        report.set("transcript", transcript)
        report.set("sttSeconds", ProcessInfo.processInfo.systemUptime - sttStart)
        context.progress("Heard: \(transcript)")
        guard !transcript.isEmpty else { report.verdict(.warn, "the transcript is empty (nothing intelligible was said)"); return }

        // 3. Chat.
        context.progress("Thinking…")
        let chatStart = ProcessInfo.processInfo.systemUptime
        let prompt = "Tu es Luma, l'assistant vocal intégré à des lunettes connectées. Réponds en une ou deux phrases courtes et naturelles, sans liste ni markdown, dans la langue de l'utilisateur."
        let reply: String
        do {
            let result = try await ai.chat(messages: [.system(prompt), .user(transcript)])
            reply = result.text ?? ""
            report.set("chatProvider", result.provider.rawValue)
        } catch {
            report.verdict(.fail, "chat failed: \(error.localizedDescription)")
            return
        }
        report.set("reply", reply)
        report.set("chatSeconds", ProcessInfo.processInfo.systemUptime - chatStart)
        context.progress("Answer: \(reply)")

        // 4. Text to speech, then playback.
        context.progress("Speaking…")
        let ttsStart = ProcessInfo.processInfo.systemUptime
        do {
            let speech = try await ai.synthesize(text: reply, language: env.settings.language)
            report.set("ttsSeconds", ProcessInfo.processInfo.systemUptime - ttsStart)
            report.set("ttsBytes", speech.audio.count)
            report.set("routeAtPlayback", env.audio.snapshot())
            let played = await env.audio.play(speech.audio, fileTypeHint: speech.fileExtension)
            report.set("played", played)
            if !played { report.verdict(.fail, "the reply could not be played") }
        } catch {
            report.verdict(.fail, "text-to-speech failed: \(error.localizedDescription)")
            return
        }
        let total = ProcessInfo.processInfo.systemUptime - sttStart
        report.set("speechEndToReplyStartSeconds", total)
        if total > 8 { report.verdict(.warn, String(format: "%.1f s from the end of your sentence to the spoken answer: slow for a conversation", total)) }
        if !report.hasVerdicts { report.verdict(.pass, "the whole loop ran") }
    }
}
