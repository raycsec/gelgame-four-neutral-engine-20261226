import Foundation
@preconcurrency import AVFoundation

/// Main-actor commands only post work. Files, route configuration and the
/// player graph are owned by one serial queue, outside the touch/render loop.
@MainActor
final class AudioRack {
    struct Playback: Sendable {
        let language: VoiceLanguage
        let requested: VoiceLanguage
        let semitones: Double
        let duration: TimeInterval
        let usedPitchUnit: Bool
    }

    private let mixer = AudioMixer()
    private var independentChannels=false
    private lazy var workshop = SpeechWorkshop(metrics: mixer.window)
    var localState: SpeechWorkshop.Availability { workshop.state }
    var preloadCount: Int { workshop.lookahead == 0 ? 3 : 6 }

    func configureMix(_ mix: InitialMix?) {
        // The mixer tears down all playback. Invalidate the matching UI-side
        // requests as well, including a suspended automatic-turn waiter.
        stopVoice()
        score?.cancel()
        effect?.cancel()
        cancelAuditions()
        independentChannels=mix?.independentChannels == true
        mixer.post { $0.configureMix(mix) }
    }

    func configureVoice(paths: MediaPaths, changeProject: Bool = false) {
        if changeProject { mixer.window.clearSessionMetrics() }
        workshop.configure(options: SpeechOptions(), paths: paths)
    }
    var speechWindow: VoiceWindow { mixer.window }
    private var voice: AudioTicket?
    private var score: AudioTicket?
    private var effect: AudioTicket?
    private var auditionEffect: AudioTicket?
    private var auditionMusic: AudioTicket?
    private var waiter: (UUID, CheckedContinuation<Void,Never>)?
    var speaking: Bool { voice != nil }
    var didFinish: (@MainActor () -> Void)?

    func preload(_ cues: [SpeechCue], current: SpeechCue?, paths: MediaPaths) {
        let local = workshop
        mixer.window.schedule(Array(cues.prefix(3)), paths: paths) { cue, options in
            local.cached(cue, candidates: options)
        }
        local.schedule(cues, current: current, paths: paths)
    }

    func prepareReplay(_ cue: SpeechCue, paths:MediaPaths) {
        workshop.schedule([], current:cue, paths:paths)
    }

    func cancelPreload(purge: Bool = false, memoryWarning: Bool = false) {
        mixer.window.cancel(purge: purge)
        workshop.cancel(purge: purge, memoryWarning: memoryWarning)
    }

    func volumes(_ value: Preferences) {
        mixer.post { $0.volumes(value) }
    }

    func playScore(_ id: String?, paths: MediaPaths?, volume: Double) {
        score?.cancel()
        let next = AudioTicket()
        score = next
        mixer.post { driver in
            guard !next.cancelled else { return }
            let url = paths?.backgroundTrack(id)
            if !next.cancelled { driver.playScore(url, volume: volume) }
        }
    }

    func fadeCredits(_ tail: CreditFade, volume: Double) {
        guard let ticket = score, tail.remaining > 0 else { return }
        mixer.post { driver in
            guard !ticket.cancelled else { return }
            driver.fadeCredits(tail,volume:volume)
        }
    }

    /// Explicit Stop in the music room is ordered before a subsequent Play.
    /// Unlike rapid scene changes it must not be coalesced with the next selection.
    func stopScore() {
        score?.cancel()
        score = nil
        mixer.post { driver in driver.playScore(nil, volume:0) }
    }

    /// Script stop commands are instantaneous. Use only a short de-click
    /// ramp here, distinct from leaving a preview screen.
    func stopSceneEffect(over duration:TimeInterval = 0.006) {
        effect?.cancel()
        effect = nil
        mixer.post { $0.stopEffect(over:duration) }
    }

    private func cancelAuditions() {
        auditionEffect?.cancel()
        auditionMusic?.cancel()
        auditionEffect=nil
        auditionMusic=nil
    }

    func stopSettingsAuditions() {
        cancelAuditions()
        mixer.post { $0.stopSettingsAuditions() }
    }

    func audition(_ key:String, music:Bool, paths:MediaPaths, volume:Double) {
        let ticket=AudioTicket()
        if music {
            auditionMusic?.cancel()
            auditionMusic=ticket
        } else {
            auditionEffect?.cancel()
            auditionEffect=ticket
        }
        mixer.post { driver in
            guard !ticket.cancelled, volume>0 else { return }
            let url=music ? paths.backgroundTrack(key) : paths.effect(key)
            guard let url, !ticket.cancelled else { return }
            driver.audition(url,music:music,volume:volume,ticket:ticket)
        }
    }

    func pauseMusic(_ paused: Bool) { mixer.post { $0.pauseMusic(paused) } }

    func playTitleEffect(_ key: String, paths: MediaPaths, volume: Double) {
        guard volume > 0 else { return }
        mixer.post { driver in
            guard let url = paths.effect(key) else { return }
            driver.playTitleEffect(url, volume: volume)
        }
    }

    func playEffect(_ key: String?, paths: MediaPaths, volume: Double) {
        // Missing cues inherit the current ambience, including a queued start.
        // The empty string is the script's explicit stop command.
        guard let key else { return }
        if key.isEmpty { stopSceneEffect(over:0.300); return }
        guard key.clean != nil else { return }
        effect?.cancel()
        let next = AudioTicket()
        effect = next
        mixer.post { driver in
            guard !next.cancelled else { return }
            let url = paths.effect(key)
            if !next.cancelled { driver.playEffect(url, volume: volume) }
        }
    }

    /// The logo call and master-volume test use the original voice bus, not
    /// the effects slider, a role channel, a translated take or a playback rate.
    func playSystemVoice(_ key:String, paths:MediaPaths, settings:Preferences,
                         source:ListeningClip.Source = .effect,
                         prepared:@escaping @MainActor @Sendable (Playback?) -> Void) {
        speak(key,paths:paths,speaker:"",preference:.ja,settings:settings,
              originalPitch:true,library:true,librarySource:source,prepared:prepared)
    }

    func speak(_ key: String?, paths: MediaPaths?, speaker: String, preference: VoiceLanguage, cue: SpeechCue? = nil,
               settings: Preferences, channel: Int? = nil, originalPitch: Bool = false, library: Bool = false,
               effectPreview: Bool = false, librarySource: ListeningClip.Source = .effect,
               prepared: @escaping @MainActor @Sendable (Playback?) -> Void) {
        stopVoice()
        let level = effectPreview ? settings.effectVolume
            : settings.effectiveVolume(speaker,channel:channel,reference:library,independent:independentChannels)
        guard let paths, let key = key?.clean, level > 0 else {
            prepared(nil)
            return
        }
        let next = AudioTicket()
        voice = next
        let local = workshop
        mixer.post { [weak self] driver in
            guard !next.cancelled else { return }
            let candidates: [MediaPaths.VoiceClip]
            if library {
                switch librarySource {
                case .effect:
                    candidates = paths.effect(key).map { [MediaPaths.VoiceClip(url:$0,language:.ja)] } ?? []
                case .voiceJA:
                    candidates = paths.clips(key,preferred:.ja)
                case .bonusWAV:
                    candidates = paths.bonus(key).map { [MediaPaths.VoiceClip(url:$0,language:.ja)] } ?? []
                }
            } else {
                let choices = paths.clips(key, preferred:preference)
                if preference == .zh, cue?.take == key, cue?.actor == speaker,
                   let generated = local.cached(cue, candidates: choices) {
                    candidates = [.init(url:generated, language:.zh)] + choices
                } else {
                    candidates = choices
                }
            }
            guard !next.cancelled else { return }
            // The mixer produces the prepared result before its terminal callback.
            // Keep that order on the main queue, including very short clips and
            // failed fallback takes. Independent tasks can overtake one another.
            let publish: @Sendable (Playback?) -> Void = { [weak self] result in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.voice === next, !next.cancelled else { return }
                    if result == nil { self.finish(next) }
                    prepared(result)
                }
            }
            let result = driver.speak(candidates, speaker:speaker, preference:preference,
                                      settings:settings, channel:channel, originalPitch:originalPitch, ticket:next,
                                      library:library, effectPreview:effectPreview, librarySource:librarySource,
                                      update:publish) { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.finish(next) }
            }
            publish(result)
        }
    }

    /// Auto-play suspends until the terminal callback. No periodic audio polling.
    func awaitSpeech() async {
        guard speaking, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || !speaking { continuation.resume(); return }
                releaseWaiter()
                waiter = (id,continuation)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                if self?.waiter?.0 == id { self?.releaseWaiter() }
            }
        })
    }

    private func releaseWaiter() {
        let current = waiter
        waiter = nil
        current?.1.resume()
    }

    private func finish(_ ticket: AudioTicket) {
        guard ticket === voice else { return }
        voice = nil
        releaseWaiter()
        didFinish?()
    }

    func stopVoice() {
        guard let old = voice else { return }
        old.cancel()
        finish(old)
        mixer.post { $0.stopVoice() }
    }
    func pause() {
        cancelAuditions()
        mixer.post { $0.pause() }
    }
    func resume() { mixer.post { $0.resume() } }

    func stopAll() {
        cancelPreload(purge:true)
        stopVoice()
        score?.cancel()
        effect?.cancel()
        cancelAuditions()
        mixer.post { $0.stopAll() }
    }
}

/// Tickets can be invalidated while the worker is opening a file.
private final class AudioTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var invalid = false
    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return invalid
    }
    func cancel() {
        lock.lock()
        invalid = true
        lock.unlock()
    }
}

/// All mutable AVFoundation objects are confined to queue. The audio engine
/// callback only enqueues a completion and never waits for the UI.
private final class AudioCompletion: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    let done: @Sendable () -> Void
    private let failed: @Sendable () -> Void
    init(_ done: @escaping @Sendable () -> Void, failed:(@Sendable () -> Void)? = nil) {
        self.done=done
        self.failed=failed ?? done
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if flag { done() } else { failed() }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { failed() }
}

/// Only allocated for an explicit sample. Closing settings must never stop
/// ambient scene audio. A music sample borrows focus, not the score player.
private final class SettingsAudition {
    private var music: AVAudioPlayer?
    private var effect: AVAudioPlayer?
    private weak var suspended: AVAudioPlayer?
    private var musicGain=1.0, effectGain=1.0

    func play(_ url:URL, music isMusic:Bool, volume:Double, gain:Double,
              score:AVAudioPlayer?, ticket:AudioTicket) {
        guard !ticket.cancelled, volume>0 else { return }
        let current=isMusic ? music : effect
        if isMusic, current?.url==url, current?.isPlaying==true {
            musicGain=gain
            current?.volume=Float(volume*gain)
            return
        }
        guard let sample=try? AVAudioPlayer(contentsOf:url), sample.duration>0,
              sample.prepareToPlay(), !ticket.cancelled else { return }
        sample.numberOfLoops=isMusic ? -1 : 0
        sample.volume=Float(volume*gain)
        guard sample.play() else { return }
        guard !ticket.cancelled else { sample.stop(); return }
        current?.stop()
        if isMusic {
            if score?.isPlaying==true {
                suspended=score
                score?.pause()
            }
            music=sample
            musicGain=gain
        } else {
            effect=sample
            effectGain=gain
        }
    }

    func volumes(music value:Double,effect level:Double) {
        music?.volume=Float(value*musicGain)
        effect?.volume=Float(level*effectGain)
    }

    @discardableResult
    func stopMusic(score:AVAudioPlayer?=nil) -> Bool {
        let resume=suspended != nil && suspended === score
        music?.stop()
        music=nil
        suspended=nil
        return resume
    }

    @discardableResult
    func stop(score:AVAudioPlayer?=nil) -> Bool {
        effect?.stop()
        effect=nil
        return stopMusic(score:score)
    }
}

private final class AudioMixer: @unchecked Sendable {
    private let settingsAudition=SettingsAudition()
    let window = VoiceWindow()
    private let queue = DispatchQueue(label:"reader.audio", qos:.userInitiated)
    func post(_ body: @escaping @Sendable (AudioMixer) -> Void) {
        queue.async { [self] in body(self) }
    }
    private var onEnd: (@Sendable () -> Void)?
    private var expires: TimeInterval = 0
    private var remaining: TimeInterval = 0
    private var watchdog: DispatchWorkItem?
    private var ticket: AudioTicket?
    private var score: AVAudioPlayer?
    private var scoreURL: URL?
    private enum Bus { case music, effect }
    private var retiring: [UUID:(bus:Bus,player:AVAudioPlayer)] = [:]
    private var calibration = MixCalibration<SecureDigest>(nil)
    private var independentChannels=false
    private var scoreGain = 1.0, soundGain = 1.0, voiceGain = 1.0
    private var effectPreview = false
    private var libraryPlayback = false
    private var scoreFadeUntil = 0.0, soundFadeUntil = 0.0

    func configureMix(_ mix: InitialMix?) {
        stopAll()
        calibration = MixCalibration(mix)
        independentChannels=mix?.independentChannels == true
        scoreGain = calibration.master
        soundGain = calibration.master
        voiceGain = calibration.master
    }

    private func adjust(_ player: AVAudioPlayer?, target: Double, deadline: TimeInterval) {
        guard let player else { return }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if remaining > 0 && player.isPlaying { player.setVolume(Float(target),fadeDuration:remaining) }
        else { player.volume = Float(target) }
    }

    private func fade(_ old: AVAudioPlayer?, on bus: Bus, over duration: TimeInterval) {
        // Retarget the entire outgoing bus before raising the new player.
        // A rapid series of taps cannot leave several independent full-gain tails.
        for item in retiring.values where item.bus == bus {
            item.player.setVolume(0,fadeDuration:duration)
        }
        guard let old else { return }
        guard duration > 0, old.isPlaying, !paused else { old.stop(); return }
        if retiring.count >= 4, let quietest = retiring.min(by:{ $0.value.player.volume < $1.value.player.volume }) {
            retiring.removeValue(forKey:quietest.key)?.player.stop()
        }
        let key = UUID()
        retiring[key] = (bus,old)
        old.setVolume(0,fadeDuration:duration)
        queue.asyncAfter(deadline:.now()+duration+0.02) { [weak self] in
            self?.retiring.removeValue(forKey:key)?.player.stop()
        }
    }
    private func flushFades() {
        for clip in retiring.values { clip.player.stop() }
        retiring.removeAll(keepingCapacity:true)
    }
    private var sound: AVAudioPlayer?
    // Keep the short title click off the scene sound, score and speech buses.
    private var titleClick: AVAudioPlayer?
    private var titleClickGain = 1.0
    private var direct: AVAudioPlayer?
    // A player initialized from cached bytes has no URL. Keep the exact clip
    // that won language fallback, so a speed change never starts another take.
    private var directClip: MediaPaths.VoiceClip?
    private var activeVersion: VoiceWindow.Version?
    private var pausedBytes: Data?
    private func matchesActiveSource(_ url:URL) -> Bool {
        guard let activeVersion else { return false }
        return VoiceWindow.Version(url,ceiling:activeVersion.size) == activeVersion
    }
    private struct Handoff {
        let outgoing: AVAudioPlayer
        var gain: Float
        var step = 0
    }
    private var handoff: Handoff?
    private var completion: AudioCompletion?
    private var directAttempt: UInt64=0
    private var directStartedAt: TimeInterval=0
    private var nextTake: ((Preferences) -> Void)?
    private var fallbackSettings: Preferences?
    private var currentChannel: Int?
    private var speed = 1.0
    private enum Transport: Sendable { case direct, processed, recovered }
    private var transport = Transport.direct
    private var usingProcessor: Bool { transport == .processed }
    private let processors = VoiceProcessor.Pool()
    private var processor: VoiceProcessor?

    private func retireProcessor() {
        guard let retired = processor else { return }
        processor = nil
        processors.retire(retired)
    }

    private var sessionReady = false
    private var currentSpeaker = ""
    private var paused = false
    private var resumeScore = false
    private var resumeSound = false
    private var resumeVoice = false
    private(set) var speaking = false

    private func activate() {
        guard !sessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)
            sessionReady = true
        } catch {
            sessionReady = false
        }
    }

    func volumes(_ value: Preferences) {
        adjust(score,target:value.musicVolume*scoreGain,deadline:scoreFadeUntil)
        adjust(sound,target:value.effectVolume*soundGain,deadline:soundFadeUntil)
        titleClick?.volume = Float(value.effectVolume * titleClickGain)
        settingsAudition.volumes(music:value.musicVolume,effect:value.effectVolume)
        if nextTake != nil { fallbackSettings=value }
        let level = effectPreview ? value.effectVolume
            : value.effectiveVolume(currentSpeaker,channel:currentChannel,reference:libraryPlayback,
                                    independent:independentChannels)
        let gain = Float(level * voiceGain)
        if handoff != nil { handoff?.gain = gain }
        else if usingProcessor { processor?.volume = gain }
        else { direct?.volume = gain }
        // Reference takes and the sound library follow their live gain only.
        guard speaking, !libraryPlayback, !effectPreview, let ticket,
              abs(value.playbackRate-speed)>0.001, !ticket.cancelled else { return }
        let nextRate = value.playbackRate
        let seconds: Double
        if let direct {
            if !paused, let left = moveToProcessor(direct, rate:nextRate, ticket:ticket, resuming:false) {
                seconds = left + 1
            } else {
                guard !ticket.cancelled else { return }
                seconds = max(0.01,direct.duration-direct.currentTime)/nextRate + 0.20
                direct.rate = Float(nextRate)
            }
        } else {
            let left = paused ? remaining : expires - ProcessInfo.processInfo.systemUptime
            seconds = max(0.04,left-1)*speed/nextRate+1
            processor?.setRate(nextRate)
        }
        speed = nextRate
        if paused { remaining = seconds }
        else { startWatchdog(duration:seconds,ticket:ticket) }
    }

    private func endHandler(_ ticket:AudioTicket, from transport:Transport) -> @Sendable () -> Void {
        { [weak self] in
            self?.post { driver in
                // An earlier player may already have queued its final callback.
                // Direct, processed and interruption recovery each finish once.
                guard driver.transport == transport else { return }
                driver.finished(ticket)
            }
        }
    }

    // A decode error may arrive after prepareToPlay and play both succeeded.
    // Consume the remaining candidates without ending the automatic-turn wait.
    // Queued callbacks from a discarded direct player share the speech ticket,
    // so also match the particular playback attempt.
    private func directHandler(_ ticket:AudioTicket,attempt:UInt64,failed:Bool) -> @Sendable () -> Void {
        { [weak self] in
            let reported=ProcessInfo.processInfo.systemUptime
            self?.post { mixer in
                guard mixer.ticket === ticket, !ticket.cancelled, mixer.transport == .direct,
                      mixer.directAttempt == attempt else { return }
                if failed, !mixer.paused, let current=mixer.direct,
                   current.currentTime==0, reported-mixer.directStartedAt <= min(0.20,current.duration/2),
                   let retry=mixer.nextTake, let settings=mixer.fallbackSettings {
                    retry(settings)
                } else {
                    mixer.finished(ticket)
                }
            }
        }
    }

    /// Only an uninterrupted, normal-speed take can migrate. On failure the
    /// current player keeps its position and applies the requested rate itself.
    private func moveToProcessor(_ player:AVAudioPlayer, rate:Double, ticket:AudioTicket,
                                 resuming:Bool) -> TimeInterval? {
        guard let clip = directClip, abs(rate-1) >= 0.001, !ticket.cancelled,
              matchesActiveSource(clip.url) else { return nil }
        directClip = nil // Do not rebuild a failed graph on every slider event.
        if processor == nil { processor = processors.take() }
        let gain = player.volume
        guard let processor, let duration = processor.play(file:clip.url,semitones:0,rate:rate,
              gain:resuming ? Double(gain) : 0,ticket:ticket,continuing:player,resuming:resuming,
               sameSource:{ self.matchesActiveSource(clip.url) },
              ended:endHandler(ticket,from:.processed)) else {
            retireProcessor()
            return nil
        }
        guard !ticket.cancelled else { retireProcessor(); return nil }
        player.delegate = nil
        completion = nil
        nextTake=nil
        fallbackSettings=nil
        direct = nil
        transport = .processed
        if resuming {
            player.stop()
        } else {
            handoff = Handoff(outgoing:player,gain:gain)
            fadeSpeech(ticket)
        }
        #if targetEnvironment(simulator)
        if processor.isMeasuring {
            let key = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
            measure(key,ticket:ticket,tries:9,warmed:false,processed:true)
        }
        #endif
        return duration
    }

    // A single short overlap, confined to the audio queue. Its two gains add
    // up to the current role gain, even if the user moves a volume slider.
    private func fadeSpeech(_ ticket:AudioTicket) {
        queue.asyncAfter(deadline:.now() + .milliseconds(4)) { [weak self] in
            guard let self, self.ticket === ticket, !ticket.cancelled, var fade = self.handoff else { return }
            fade.step += 1
            let fraction = Float(fade.step) / 4
            fade.outgoing.volume = fade.gain * (1-fraction)
            self.processor?.volume = fade.gain * fraction
            if fade.step == 4 {
                fade.outgoing.stop()
                self.handoff = nil
            } else {
                self.handoff = fade
                self.fadeSpeech(ticket)
            }
        }
    }

    func fadeCredits(_ tail: CreditFade, volume: Double) {
        guard let score, !paused else { return }
        scoreFadeUntil = 0
        score.volume = Float(volume * scoreGain * tail.fraction)
        score.setVolume(0,fadeDuration:tail.remaining)
    }

    func playScore(_ url: URL?, volume: Double) {
        settingsAudition.stopMusic()
        guard url != scoreURL else {
            adjust(score,target:volume*scoreGain,deadline:scoreFadeUntil)
            if !paused && score?.isPlaying == false { score?.play() }
            return
        }
        let outgoing = score
        score = nil
        scoreURL = nil
        resumeScore = false
        guard let url else { fade(outgoing,on:.music,over:0.010);return }
        activate()
        guard let player = try? AVAudioPlayer(contentsOf:url) else {
            fade(outgoing,on:.music,over:0.010)
            return
        }
        scoreGain = calibration.gain(url,music:true)
        let target = Float(volume*scoreGain)
        player.numberOfLoops = -1
        player.volume = paused ? target : 0
        player.prepareToPlay()
        fade(outgoing,on:.music,over:0.010)
        if !paused {
            player.play()
            scoreFadeUntil = ProcessInfo.processInfo.systemUptime + 0.010
            player.setVolume(target,fadeDuration:0.010)
        } else { resumeScore = true }
        score = player
        scoreURL = url
    }

    func pauseMusic(_ value: Bool) {
        if value { score?.pause(); resumeScore = false }
        else if !paused { score?.play() }
        else { resumeScore = true }
    }

    func audition(_ url:URL,music:Bool,volume:Double,ticket:AudioTicket) {
        guard !paused, !ticket.cancelled else { return }
        activate()
        settingsAudition.play(url,music:music,volume:volume,
                              gain:calibration.gain(url,music:music),score:score,ticket:ticket)
    }

    func stopSettingsAuditions() {
        if settingsAudition.stop(score:score) {
            if paused { resumeScore=true } else { score?.play() }
        }
    }

    func stopEffect(over duration: TimeInterval = 0.300) {
        fade(sound,on:.effect,over:duration)
        sound = nil
        resumeSound = false
    }

    func playTitleEffect(_ url: URL, volume: Double) {
        guard !paused, volume > 0 else { return }
        activate()
        if titleClick?.url != url {
            guard let player = try? AVAudioPlayer(contentsOf: url),
                  player.duration > 0, player.duration <= 0.5 else { return }
            titleClick?.stop()
            titleClickGain = calibration.gain(url, music:false)
            titleClick = player
        }
        guard let player = titleClick else { return }
        if player.isPlaying { player.stop() }
        player.currentTime = 0
        player.volume = Float(min(1,volume) * titleClickGain)
        player.play()
    }

    func playEffect(_ url: URL?, volume: Double) {
        // Follow the script while muted. Raising the slider must reveal the
        // current cue at its actual position, never the previous one.
        guard !paused else { return }
        guard let url else { stopEffect(over:0.006); return }
        activate()
        guard let player = try? AVAudioPlayer(contentsOf:url) else {
            stopEffect(over:0.006)
            return
        }
        soundGain = calibration.gain(url,music:false)
        player.volume = 0
        player.prepareToPlay()
        fade(sound,on:.effect,over:0.050)
        sound = player
        player.play()
        soundFadeUntil = ProcessInfo.processInfo.systemUptime + 0.050
        player.setVolume(Float(volume*soundGain),fadeDuration:0.050)
    }

    func speak(_ clips: [MediaPaths.VoiceClip], speaker: String, preference: VoiceLanguage,
               settings: Preferences, channel:Int?, originalPitch: Bool, ticket: AudioTicket,
               library:Bool, effectPreview:Bool, librarySource:ListeningClip.Source = .effect,
               update:(@Sendable (AudioRack.Playback?) -> Void)?=nil,
               ended: @escaping @Sendable () -> Void) -> AudioRack.Playback? {
        stopVoice()
        currentSpeaker = speaker
        currentChannel = channel
        speed = library ? 1 : settings.playbackRate
        let volume = effectPreview ? settings.effectVolume
            : settings.effectiveVolume(speaker,channel:channel,reference:library,independent:independentChannels)
        guard !paused, volume > 0, !clips.isEmpty, !ticket.cancelled else { return nil }
        self.effectPreview = effectPreview
        libraryPlayback = library
        activate()
        self.ticket = ticket
        onEnd = ended
        for (position,clip) in clips.enumerated() {
            guard !ticket.cancelled else { break }
            voiceGain = library && librarySource == .effect
                ? calibration.gain(clip.url,music:false) : calibration.master
            activeVersion=VoiceWindow.Version(clip.url,ceiling:Int.max)
            let gain = volume * voiceGain
            let shift = originalPitch ? 0 : settings.pitch(for: speaker, language: clip.language)
            // Change rate and pitch independently. Keep music and effects
            // outside the speech processor, including during automatic play.
            let needsProcessor = !effectPreview && (abs(shift) >= 0.01 || abs(speed - 1) >= 0.001)
            if needsProcessor {
                if processor == nil { processor = processors.take() }
                if let duration = processor?.play(file:clip.url,semitones:shift,rate:speed,
                                                   gain:gain,ticket:ticket,ended:endHandler(ticket,from:.processed)) {
                    guard !ticket.cancelled else { break }
                    transport = .processed
                    speaking = true
                    startWatchdog(duration:duration+1,ticket:ticket)
                    #if targetEnvironment(simulator)
                    if processor?.isMeasuring == true {
                        let file = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
                        measure(file, ticket:ticket, tries:9, warmed:false,processed:true)
                    }
                    #endif
                    return AudioRack.Playback(language:clip.language,requested:preference,semitones:shift,
                                              duration:duration,usedPitchUnit:true)
                }
                // A cancelled schedule can still own a buffer. Detach it before
                // falling back to the direct player or opening another file.
                retireProcessor()
            }
            guard !ticket.cancelled else { break }
            let cached = window.take(clip.url).flatMap { try? AVAudioPlayer(data:$0) }
            guard let player = cached ?? (try? AVAudioPlayer(contentsOf:clip.url)) else { continue }
            directAttempt &+= 1
            let callback = AudioCompletion(directHandler(ticket,attempt:directAttempt,failed:false),
                                           failed:directHandler(ticket,attempt:directAttempt,failed:true))
            player.delegate = callback
            player.enableRate = true
            player.rate = Float(speed)
            player.volume = Float(gain)
            #if targetEnvironment(simulator)
            player.isMeteringEnabled = ProcessInfo.processInfo.arguments.contains("-VoiceProof")
            #endif
            guard player.prepareToPlay(), !ticket.cancelled else { continue }
            directStartedAt=ProcessInfo.processInfo.systemUptime
            guard player.play() else { continue }
            direct = player
            if !library, !effectPreview, position+1<clips.count {
                let remainingClips=Array(clips.dropFirst(position+1))
                fallbackSettings=settings
                nextTake={ [weak self] latest in
                    guard let self, !ticket.cancelled else { return }
                    let fallback=self.speak(remainingClips,speaker:speaker,preference:preference,settings:latest,
                        channel:channel,originalPitch:originalPitch,ticket:ticket,library:false,
                        effectPreview:false,librarySource:librarySource,update:update,ended:ended)
                    if !ticket.cancelled {
                        update?(fallback)
                        if fallback==nil { ended() }
                    }
                }
            }
            if !library && !effectPreview && !needsProcessor { directClip = clip }
            completion = callback
            speaking = true
            let length = player.duration/speed
            startWatchdog(duration:length+0.2,ticket:ticket)
            #if targetEnvironment(simulator)
            if player.isMeteringEnabled {
                let file = clip.language.rawValue+"-"+clip.url.deletingPathExtension().lastPathComponent
                measure(file, ticket:ticket, tries:6, warmed:cached != nil)
            }
            #endif
            return AudioRack.Playback(language:clip.language,requested:preference,semitones:0,
                                      duration:length,usedPitchUnit:false)
        }
        // If every backend refused playback the session may have lost activation
        // without a notification. Recheck on the next request, never on cancellation.
        if !ticket.cancelled { sessionReady=false }
        stopVoice()
        return nil
    }

    #if targetEnvironment(simulator)
    private func measure(_ key:String,ticket:AudioTicket,tries:Int,warmed:Bool,processed:Bool = false) {
        // A decode retry keeps the ticket. Never label its replacement
        // player's meter reading with the earlier take's name or cache state.
        let attempt = directAttempt
        queue.asyncAfter(deadline:.now()+0.16) { [weak self] in
            guard let self, self.ticket === ticket, !ticket.cancelled,
                  processed || self.directAttempt == attempt,
                  self.transport == (processed ? .processed : .direct) else { return }
            let reading: (rate:Float,level:Float,time:Double)?
            if self.usingProcessor {
                reading = self.processor?.reading
            } else if let player = self.direct, player.isPlaying {
                player.updateMeters()
                reading = (player.rate,player.averagePower(forChannel:0),player.currentTime)
            } else {
                reading = nil
            }
            if let reading, reading.level > -65, reading.time > 0 {
                let rate = Int((reading.rate*100).rounded())
                let music = self.score?.isPlaying == true
                let path = self.usingProcessor ? "pitch" : (warmed ? "cached" : "file")
                let offset = processed && self.processor?.resumedSegment == true ? ":resumed" : ""
                let data = "\(key)@\(rate):\(music ? "music":"solo"):\(path)" + offset
                print("SPEECH-CHECK \(data) level \(reading.level) time \(reading.time)")
                Task { @MainActor in
                    if !ticket.cancelled { InterfaceDemo.recordSpeechProof(data) }
                }
            } else if tries > 0 {
                self.measure(key,ticket:ticket,tries:tries-1,warmed:warmed,processed:processed)
            }
        }
    }
    #endif
    // One scheduled timeout protects against lost delegate callbacks, e.g. after a route change.
    private func startWatchdog(duration: TimeInterval, ticket: AudioTicket) {
        watchdog?.cancel()
        let seconds = duration.clamped(to: 0.04 ... 3600)
        remaining = seconds
        expires = ProcessInfo.processInfo.systemUptime + seconds
        let job = DispatchWorkItem { [weak self] in
            guard let self, !self.paused else { return }
            self.finished(ticket)
        }
        watchdog = job
        queue.asyncAfter(deadline: .now() + seconds, execute: job)
    }

    private func finished(_ item: AudioTicket) {
        guard ticket === item, !item.cancelled else { return }
        let notify = onEnd
        stopVoice()
        notify?()
    }

    func stopVoice() {
        ticket = nil
        onEnd = nil
        remaining = 0
        resumeVoice = false
        speaking = false
        watchdog?.cancel()
        watchdog = nil
        handoff?.outgoing.stop()
        handoff = nil
        directClip = nil
        activeVersion=nil
        pausedBytes=nil
        nextTake=nil
        fallbackSettings=nil
        retireProcessor()
        direct?.delegate = nil
        direct?.stop()
        direct = nil
        completion = nil
        transport = .direct
    }

    func pause() {
        guard !paused else { return }
        paused = true
        // A click that was interrupted must never restart with the scene.
        titleClick?.stop()
        flushFades()
        if let handoff {
            handoff.outgoing.stop()
            processor?.volume = handoff.gain
            self.handoff = nil
        }
        sessionReady = false
        let borrowedScore=settingsAudition.stop(score:score)
        resumeScore = borrowedScore || score?.isPlaying == true
        resumeSound = sound?.isPlaying == true
        resumeVoice = speaking
        if speaking {
            remaining = max(0.04,expires - ProcessInfo.processInfo.systemUptime)
            watchdog?.cancel()
            watchdog = nil
        }
        score?.pause()
        sound?.pause()
        processor?.pause()
        direct?.pause()
        if usingProcessor, let activeVersion, ticket?.cancelled == false {
            pausedBytes = window.retainedTake(activeVersion)
        }
    }

    /// A route interruption can invalidate the audio engine. Salvage the same
    /// take at its paused position without replaying the start or another dub.
    private func recoverVoice(_ ticket:AudioTicket) -> Bool {
        guard !ticket.cancelled, let processor,
              let point = processor.checkpoint(remaining:max(0,remaining-1)*speed) else { return false }
        let gain = processor.volume
        retireProcessor()
        let backup=pausedBytes.flatMap { try? AVAudioPlayer(data:$0) }
        guard let player=backup ?? (matchesActiveSource(point.url) ? try? AVAudioPlayer(contentsOf:point.url) : nil),
              abs(player.duration-point.length) <= 0.05,
              player.duration > point.offset else { return false }
        let callback = AudioCompletion(endHandler(ticket,from:.recovered))
        player.delegate = callback
        player.volume = gain
        player.enableRate = true
        player.rate = Float(speed)
        player.currentTime = point.offset
        guard player.prepareToPlay(), !ticket.cancelled,
              backup != nil || matchesActiveSource(point.url), player.play() else { return false }
        direct = player
        completion = callback
        transport = .recovered
        remaining = (player.duration-point.offset)/speed+0.2
        return true
    }

    func resume() {
        guard paused else { return }
        paused = false
        if resumeScore || resumeSound || resumeVoice { activate() }
        if resumeScore { score?.play() }
        if resumeSound { sound?.play() }
        if resumeVoice, speaking, let ticket, !ticket.cancelled {
            defer { pausedBytes=nil }
            let started:Bool
            if usingProcessor {
                started = processor?.resume() == true || recoverVoice(ticket)
            } else if let direct {
                if let left = moveToProcessor(direct,rate:speed,ticket:ticket,resuming:true) {
                    remaining = left + 1
                    started = true
                } else {
                    started = !ticket.cancelled && direct.play()
                }
            } else { started = false }
            if !started { finished(ticket) }
            else if !ticket.cancelled { startWatchdog(duration:remaining, ticket:ticket) }
        }
        resumeVoice = false
        resumeSound = false
        resumeScore = false
    }

    func stopAll() {
        stopVoice()
        flushFades()
        titleClick?.stop()
        titleClick = nil
        settingsAudition.stop()
        score?.stop()
        score = nil
        scoreURL = nil
        sound?.stop()
        sound = nil
        resumeScore = false
        resumeSound = false
    }
}

enum VoiceTimeStretch {
    static func configure(_ unit: AVAudioUnitTimePitch, rate:Double, semitones:Double) {
        unit.overlap = 16
        unit.rate = Float(rate.clamped(to:0.5...2))
        unit.pitch = Float(semitones.clamped(to:-4...4) * 100)
        unit.bypass = false
    }
}

#if targetEnvironment(simulator)
/// One probe per synthetic test take. Sample only the speech mix, downstream
/// of the time-pitch unit. The separate music player cannot trigger a pass.
private final class PitchProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = -160
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
    func observe(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength), step = Int(buffer.stride)
        var energy: Float = 0
        for i in 0..<count {
            let sample = samples[i * step]
            energy += sample * sample
        }
        guard energy.isFinite && energy > 0 else { return }
        let db = 10 * log10(energy / Float(count))
        lock.lock()
        peak = max(peak,db)
        lock.unlock()
    }
}
#endif

/// Speech has its own signal path. Sound effects and background loops never enter the time-pitch unit.
private final class VoiceProcessor {
    /// Only the mixer checks out nodes. Once the graph is silent, the last
    /// file and its scheduled buffers belong to a worker until stop returns.
    /// A slow drain must not serialize the next history replay behind it.
    final class Pool: @unchecked Sendable {
        private struct Transfer: @unchecked Sendable {
            let processor: VoiceProcessor
        }
        private let lock = NSLock()
        private var idle: VoiceProcessor?
        private var pending = 0
        private static let limit = 3

        func take() -> VoiceProcessor? {
            lock.lock()
            let available = idle
            idle = nil
            let canCreate = pending < Self.limit
            lock.unlock()
            // Do not hold the lock during any AVFoundation operation.
            if let available { return available }
            return canCreate ? VoiceProcessor() : nil
        }

        func retire(_ processor: VoiceProcessor) {
            guard processor.silence() else { return }
            let move = Transfer(processor:processor)
            lock.lock()
            pending += 1
            lock.unlock()
            DispatchQueue.global(qos:.utility).async { [self,move] in
                move.processor.flush()
                lock.lock()
                pending -= 1
                if idle == nil { idle = move.processor }
                lock.unlock()
            }
        }
    }

    private let engine = AVAudioEngine()
    private let source = AVAudioPlayerNode()
    private let tuner = AVAudioUnitTimePitch()
    private var configuredFormat: AVAudioFormat?
    private var currentFile: AVAudioFile?
    private var scheduledPCM: AVAudioPCMBuffer?
    private var startFrame: Int64 = 0
    private var pausedPosition: Double?
    #if targetEnvironment(simulator)
    private var probe: PitchProbe?
    var resumedSegment: Bool { startFrame > 0 }
    var usesPCM: Bool { scheduledPCM != nil }
    var isMeasuring: Bool { probe != nil }
    var reading: (rate:Float,level:Float,time:Double)? {
        guard let probe, source.isPlaying, !tuner.bypass,
              let render = source.lastRenderTime, let stamp = source.playerTime(forNodeTime:render),
              stamp.sampleRate > 0 else { return nil }
        return (tuner.rate,probe.level,Double(stamp.sampleTime)/stamp.sampleRate)
    }
    #endif
    var volume: Float {
        get { source.volume }
        set { source.volume = newValue }
    }

    init() {
        engine.attach(source)
        engine.attach(tuner)
    }

    func setRate(_ rate:Double) { tuner.rate = Float(rate) }

    /// Decode bounded speech on the mixer queue. Cancelling a scheduled
    /// compressed segment can leave the next history take waiting in stop().
    /// Long recordings keep the streaming path. No second PCM copy is held.
    private static func shortTake(_ file: AVAudioFile) -> AVAudioPCMBuffer? {
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard (1...2).contains(channels), !format.isInterleaved, format.commonFormat == .pcmFormatFloat32,
              file.length > 0, file.length <= (8 << 20) / (channels * MemoryLayout<Float>.stride),
              let frames = AVAudioFrameCount(exactly:file.length),
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames) else { return nil }
        do {
            try file.read(into:buffer,frameCount:frames)
            guard buffer.frameLength == frames, buffer.floatChannelData != nil else {
                file.framePosition=0
                return nil
            }
            return buffer
        } catch {
            file.framePosition=0
            return nil
        }
    }

    func play(file url: URL, semitones: Double, rate:Double, gain: Double, ticket: AudioTicket,
              continuing previous:AVAudioPlayer? = nil, resuming:Bool = false,
              sameSource:() -> Bool = { true },
              ended: @escaping @Sendable () -> Void) -> TimeInterval? {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard (1 ... 2).contains(Int(format.channelCount)), format.sampleRate.isFinite,
                  format.sampleRate > 0, file.length > 0,
                  engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { return nil }
            guard !ticket.cancelled else { return nil }
            let pcm = Self.shortTake(file)
            guard !ticket.cancelled, sameSource() else { return nil }
            if configuredFormat?.channelCount != format.channelCount ||
                configuredFormat?.sampleRate != format.sampleRate {
                engine.stop()
                if configuredFormat != nil {
                    engine.disconnectNodeOutput(source)
                    engine.disconnectNodeOutput(tuner)
                }
                engine.connect(source, to: tuner, format: format)
                engine.connect(tuner, to: engine.mainMixerNode, format: format)
                configuredFormat = format
            }
            VoiceTimeStretch.configure(tuner,rate:rate,semitones:semitones)
            source.volume = Float(gain)
            guard !ticket.cancelled else { return nil }
            engine.prepare()
            if !engine.isRunning { try engine.start() }
            guard !ticket.cancelled, engine.isRunning else { engine.pause(); return nil }
            // Opening the file and attaching the graph may take time. Sample
            // the old clock only now, while its original audio is still live.
            var segment: (start:Int64,count:UInt32)?
            if let previous {
                let position = previous.currentTime
                let length = Double(file.length) / format.sampleRate
                guard (resuming || previous.isPlaying), position.isFinite, position >= 0,
                      abs(previous.duration-length) <= max(0.05,2048/format.sampleRate),
                      min(previous.duration,length)-position > 0.04,
                      let start = Int64(exactly:(position * format.sampleRate).rounded(.down)),
                      start >= 0, start < file.length,
                      let count = UInt32(exactly:file.length-start) else {
                    engine.pause()
                    return nil
                }
                segment = (start,count)
            }
            currentFile = file
            startFrame = segment?.start ?? 0
            pausedPosition = nil
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
                let meter = PitchProbe()
                probe = meter
                engine.mainMixerNode.installTap(onBus:0,bufferSize:1024,format:nil) { buffer,_ in
                    meter.observe(buffer)
                }
            }
            #endif
            if let pcm, let planes = pcm.floatChannelData {
                // Read the outgoing clock after decode and graph setup. Trim
                // in place so the transfer never repeats the previous onset.
                if let segment {
                    let bytes = Int(segment.count) * MemoryLayout<Float>.stride
                    for channel in 0..<Int(format.channelCount) {
                        let plane = planes[channel]
                        memmove(plane,plane.advanced(by:Int(segment.start)),bytes)
                    }
                    pcm.frameLength = segment.count
                }
                scheduledPCM = pcm
                source.scheduleBuffer(pcm, completionCallbackType:.dataPlayedBack) { _ in ended() }
            } else if let segment {
                source.scheduleSegment(file,startingFrame:segment.start,frameCount:segment.count,at:nil,
                                       completionCallbackType:.dataPlayedBack) { _ in ended() }
            } else {
                source.scheduleFile(file, at:nil,completionCallbackType:.dataPlayedBack) { _ in ended() }
            }
            // The mixer retires the graph on every failed start. Even before
            // play(), stopping a scheduled node can block the calling queue.
            guard !ticket.cancelled else { return nil }
            source.play()
            return Double(file.length - startFrame) / format.sampleRate / rate
        } catch {
            return nil
        }
    }

    private func silence() -> Bool {
        guard currentFile != nil else { return false }
        // Stop rendering this voice before flushing scheduled player events.
        // The output tap belongs to this take only. Completion callbacks
        // enqueue work on the mixer and never perform teardown themselves.
        engine.pause()
        #if targetEnvironment(simulator)
        if probe != nil {
            engine.mainMixerNode.removeTap(onBus:0)
            probe = nil
        }
        #endif
        return true
    }

    private func flush() {
        source.stop()
        scheduledPCM = nil
        currentFile = nil
        pausedPosition = nil
    }

    func pause() {
        guard let file = currentFile else { return }
        pausedPosition = nil
        if let render = source.lastRenderTime, let stamp = source.playerTime(forNodeTime:render),
           stamp.sampleRate > 0, stamp.sampleTime > 0 {
            pausedPosition = Double(startFrame) / file.processingFormat.sampleRate +
                Double(stamp.sampleTime) / stamp.sampleRate
        }
        source.pause()
        engine.pause()
    }

    func checkpoint(remaining:TimeInterval) -> (url:URL,offset:Double,length:Double)? {
        guard let file = currentFile else { return nil }
        let rate = file.processingFormat.sampleRate
        let length = Double(file.length) / rate
        let offset = pausedPosition ?? max(Double(startFrame)/rate,length-remaining)
        guard offset.isFinite, offset >= 0, offset < length else { return nil }
        return (file.url,offset,length)
    }

    func resume() -> Bool {
        guard currentFile != nil else { return false }
        do {
            try engine.start()
            guard engine.isRunning else { return false }
            source.play()
            return source.isPlaying
        } catch {
            return false
        }
    }
}
