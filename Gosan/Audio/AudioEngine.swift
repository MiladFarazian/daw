import AVFoundation
import AudioToolbox

/// Owns the AVAudioEngine graph: one player + mixer per track, summed into a main mixer.
/// Designed for multi-track sample-synchronized playback from any timeline position.
final class AudioEngine {
    private let engine = AVAudioEngine()
    private let mainMixer = AVAudioMixerNode()

    private struct TrackNode {
        let player: AVAudioPlayerNode?       // audio tracks
        let synth: AVAudioUnit?              // instrument (MIDI) tracks
        let mixer: AVAudioMixerNode
        let eq: AVAudioUnitEQ
        let comp: AVAudioUnitEffect
        let reverbSend: AVAudioMixerNode
        let delaySend: AVAudioMixerNode
        let plugins: [AVAudioUnit]           // inserted AU effects (post-FX)
        var latency: TimeInterval
    }
    private var nodes: [UUID: TrackNode] = [:]
    private var midiWorkItems: [DispatchWorkItem] = []
    private var routingGroups: [TrackGroup] = []
    private var groupMixers: [UUID: AVAudioMixerNode] = [:]
    private var reverbBus: AVAudioMixerNode?
    private var delayBus: AVAudioMixerNode?
    private var reverbUnit: AVAudioUnitReverb?
    private var delayUnit: AVAudioUnitDelay?
    private let peakLock = NSLock()
    private var sourcePeaks: [UUID: Float] = [:]
    private(set) var playbackOriginHost: UInt64 = 0
    var maxLatency: TimeInterval { nodes.values.map(\.latency).max() ?? 0 }
    private(set) var playbackOriginPosition: TimeInterval = 0
    private var captureFile: AVAudioFile?
    private var captureURL: URL?
    private var monitorSend: AVAudioMixerNode?
    private var monitoring = false
    private var inputTapped = false
    var onInputLevel: ((Float) -> Void)?

    private static func makeCompressor() -> AVAudioUnitEffect {
        AVAudioUnitEffect(audioComponentDescription:
            AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                      componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                      componentManufacturer: kAudioUnitManufacturer_Apple,
                                      componentFlags: 0, componentFlagsMask: 0))
    }

    /// amount 0 = off (threshold above any signal); higher = lower threshold = more compression.
    private func configureCompressor(_ comp: AVAudioUnitEffect, amount: Float) {
        let au = comp.audioUnit
        let threshold: Float = amount <= 0 ? 20 : 20 - amount * 50   // +20 dB (off) → -30 dB
        AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, threshold, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 5, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.002, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.1, 0)
    }

    private func configureEQ(_ eq: AVAudioUnitEQ) {
        let low = eq.bands[0]; low.filterType = .lowShelf; low.frequency = 120; low.bypass = false
        let mid = eq.bands[1]; mid.filterType = .parametric; mid.frequency = 1000; mid.bandwidth = 1.0; mid.bypass = false
        let high = eq.bands[2]; high.filterType = .highShelf; high.frequency = 8000; high.bypass = false
    }

    // Metronome
    private let metronomePlayer = AVAudioPlayerNode()
    private lazy var clickFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    private lazy var normalClick = makeClick(freq: 1000, amp: 0.4)
    private lazy var accentClick = makeClick(freq: 1500, amp: 0.6)

    /// Called on a realtime thread with the master output peak (0...1). Hop to main yourself.
    var onLevel: ((Float) -> Void)?
    /// Called on a realtime thread with each track's post-effects peak (id, 0...1).
    var onTrackLevel: ((UUID, Float) -> Void)?

    // Master bus: mainMixer → master EQ → peak limiter → output.
    private let masterEQ = AVAudioUnitEQ(numberOfBands: 3)
    private let masterLimiter = AVAudioUnitEffect(audioComponentDescription:
        AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                  componentSubType: kAudioUnitSubType_PeakLimiter,
                                  componentManufacturer: kAudioUnitManufacturer_Apple,
                                  componentFlags: 0, componentFlagsMask: 0))

    func setMasterVolume(_ volume: Float) {
        mainMixer.outputVolume = max(0, min(1, volume))
    }

    func setMasterEQ(low: Float, mid: Float, high: Float) {
        masterEQ.bands[0].gain = low
        masterEQ.bands[1].gain = mid
        masterEQ.bands[2].gain = high
    }

    init() {
        configureEQ(masterEQ)
        engine.attach(mainMixer)
        engine.attach(masterEQ)
        engine.attach(masterLimiter)
        engine.connect(mainMixer, to: masterEQ, format: nil)
        engine.connect(masterEQ, to: masterLimiter, format: nil)
        engine.connect(masterLimiter, to: engine.outputNode, format: nil)
        engine.attach(metronomePlayer)
        engine.connect(metronomePlayer, to: mainMixer, format: clickFormat)

        mainMixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            var peak: Float = 0
            for c in 0..<Int(buffer.format.channelCount) {
                let p = channels[c]
                for i in 0..<n { let a = abs(p[i]); if a > peak { peak = a } }
            }
            self?.onLevel?(min(1, peak))
        }
    }

    private func makeClick(freq: Double, amp: Float) -> AVAudioPCMBuffer? {
        let sr = clickFormat.sampleRate
        let frames = AVAudioFrameCount(sr * 0.045)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: clickFormat, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        for ch in 0..<Int(clickFormat.channelCount) {
            let p = buffer.floatChannelData![ch]
            for i in 0..<Int(frames) {
                let t = Double(i) / sr
                p[i] = amp * Float(exp(-t * 80)) * Float(sin(2 * .pi * freq * t))
            }
        }
        return buffer
    }

    /// Schedule clicks on the beat grid, synced to the same t0 as playback.
    /// Honors the tempo map so clicks land on the same beats the ruler draws.
    private func scheduleMetronome(tempo: Double, tempoPoints: [TempoPoint], from position: TimeInterval,
                                   t0: AVAudioTime, beatsPerBar: Int) {
        metronomePlayer.stop()
        guard tempo > 0 else { return }
        // Beat times from song start; downbeat = global beat index divisible by the bar length.
        let times = beatTimes(base: tempo, points: tempoPoints, until: position + 600)
        var scheduled = 0
        for (index, t) in times.enumerated() {
            let whenSeconds = t - position
            guard whenSeconds >= -0.0001 else { continue }
            let when = AVAudioTime(hostTime: t0.hostTime + AVAudioTime.hostTime(forSeconds: max(0, whenSeconds)))
            if let buffer = (index % max(1, beatsPerBar) == 0) ? accentClick : normalClick {
                metronomePlayer.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
            }
            scheduled += 1
            if scheduled >= 4096 { break }
        }
        metronomePlayer.play(at: t0)
    }

    /// Make sure every track has audio nodes attached and the mix reflects current state.
    /// Reverb and delay are shared auxes. A group sums its members before the master.
    func prepare(tracks: [Track], groups: [TrackGroup]? = nil) {
        if let groups { routingGroups = groups }
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        ensureAuxes(format: stereo)
        for track in tracks where nodes[track.id] == nil {
            let mixer = AVAudioMixerNode()
            let eq = AVAudioUnitEQ(numberOfBands: 3)
            configureEQ(eq)
            let comp = Self.makeCompressor()
            let reverbSend = AVAudioMixerNode()
            let delaySend = AVAudioMixerNode()
            [mixer, eq, comp, reverbSend, delaySend].forEach { engine.attach($0) }

            // Source: an instrument synth or an audio player → mixer.
            var player: AVAudioPlayerNode?
            var synth: AVAudioUnit?
            if track.isInstrument, let s = MIDISupport.makeInstrument(for: track) {
                engine.attach(s)
                engine.connect(s, to: mixer, format: stereo)
                synth = s
            } else {
                let node = AVAudioPlayerNode()
                engine.attach(node)
                let format = track.clips.first
                    .flatMap { try? AVAudioFile(forReading: $0.asset.url).processingFormat } ?? stereo
                engine.connect(node, to: mixer, format: format)
                player = node
            }

            // source → mixer → eq → comp → [plugins…] → group or master, with post-fader sends.
            engine.connect(mixer, to: eq, format: stereo)
            engine.connect(eq, to: comp, format: stereo)
            var pluginNodes: [AVAudioUnit] = []
            var latency: TimeInterval = 0
            if let synth { latency += synth.auAudioUnit.latency }
            var tail: AVAudioNode = comp
            for ref in track.plugins {
                guard let plugin = PluginHost.instantiate(ref) else { continue }
                engine.attach(plugin)
                engine.connect(tail, to: plugin, format: stereo)
                tail = plugin
                latency += plugin.auAudioUnit.latency
                pluginNodes.append(plugin)
            }
            let dest = groupMixer(for: track.groupID, format: stereo)
            if let reverbBus, let delayBus {
                engine.connect(reverbSend, to: reverbBus, format: stereo)
                engine.connect(delaySend, to: delayBus, format: stereo)
                let destBus = (dest as? AVAudioMixerNode)?.nextAvailableInputBus ?? 0
                engine.connect(tail, to: [
                    AVAudioConnectionPoint(node: dest, bus: destBus),
                    AVAudioConnectionPoint(node: reverbSend, bus: 0),
                    AVAudioConnectionPoint(node: delaySend, bus: 0)
                ], fromBus: 0, format: stereo)
            } else {
                engine.connect(tail, to: dest, format: stereo)
            }
            nodes[track.id] = TrackNode(player: player, synth: synth, mixer: mixer, eq: eq,
                                        comp: comp, reverbSend: reverbSend, delaySend: delaySend,
                                        plugins: pluginNodes, latency: latency)

            // Post-everything level meter for this track (tail = last plugin, or delay).
            let id = track.id
            tail.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                guard let channels = buffer.floatChannelData else { return }
                let n = Int(buffer.frameLength)
                var peak: Float = 0
                for c in 0..<Int(buffer.format.channelCount) {
                    let p = channels[c]
                    for i in 0..<n { let a = abs(p[i]); if a > peak { peak = a } }
                }
                self?.rememberPeak(id, min(1, peak))
                self?.onTrackLevel?(id, min(1, peak))
            }
        }
        if !engine.isRunning { try? engine.start() }
        applyMix(tracks: tracks)
    }

    /// Apply volume / pan / mute / solo to the per-track mixers.
    func applyMix(tracks: [Track]) {
        let soloing = tracks.contains { $0.isSoloed }
        for track in tracks {
            guard let node = nodes[track.id] else { continue }
            let audible = soloing ? track.isSoloed : !track.isMuted
            node.mixer.outputVolume = audible ? ducked(track, fallback: track.volume) : 0
            node.mixer.pan = track.pan
            node.reverbSend.outputVolume = audible ? track.reverb : 0
            node.delaySend.outputVolume = audible ? track.delay : 0
            node.eq.bands[0].gain = track.eqLow
            node.eq.bands[1].gain = track.eqMid
            node.eq.bands[2].gain = track.eqHigh
            configureCompressor(node.comp, amount: track.compress)
        }
        for group in routingGroups {
            let audible = soloing ? group.soloed || tracks.contains { $0.groupID == group.id && $0.isSoloed }
                : !group.muted
            groupMixers[group.id]?.outputVolume = audible ? group.volume : 0
        }
    }

    /// Live MIDI input → a track's instrument (sustained note on/off, for monitoring + recording).
    func midiNoteOn(trackID: UUID, program: Int, channel: UInt8, pitch: Int, velocity: Int) {
        guard let node = nodes[trackID], let synth = node.synth else { return }
        if !engine.isRunning { try? engine.start() }
        if channel != 9 { MIDISupport.program(synth.audioUnit, program) }
        MIDISupport.noteOn(synth.audioUnit, pitch: pitch, velocity: velocity, channel: channel)
    }
    func midiNoteOff(trackID: UUID, channel: UInt8, pitch: Int) {
        guard let node = nodes[trackID], let synth = node.synth else { return }
        MIDISupport.noteOff(synth.audioUnit, pitch: pitch, channel: channel)
    }

    /// Briefly play one note on a track's instrument so the user hears it (audition).
    func auditionNote(trackID: UUID, program: Int, channel: UInt8, pitch: Int, velocity: Int = 100) {
        guard let node = nodes[trackID], let synth = node.synth else { return }
        if !engine.isRunning { try? engine.start() }
        let au = synth.audioUnit
        if channel != 9 { MIDISupport.program(au, program) }
        MIDISupport.noteOn(au, pitch: pitch, velocity: velocity, channel: channel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { MIDISupport.noteOff(au, pitch: pitch, channel: channel) }
    }

    /// Update automated volume/pan mixers from each track's envelopes at `time` (called per tick).
    func applyAutomation(tracks: [Track], at time: TimeInterval) {
        let soloing = tracks.contains { $0.isSoloed }
        for track in tracks {
            guard let node = nodes[track.id] else { continue }
            let audible = soloing ? track.isSoloed : !track.isMuted
            if track.sidechainID != nil {
                node.mixer.outputVolume = audible ? ducked(track, fallback: track.volume) : 0
            } else if !track.volumeAutomation.isEmpty {
                node.mixer.outputVolume = audible ? automationValue(track.volumeAutomation, at: time, default: track.volume) : 0
            }
            if !track.panAutomation.isEmpty {
                node.mixer.pan = automationValue(track.panAutomation, at: time, default: track.pan)
            }
            if !track.reverbAutomation.isEmpty {
                node.reverbSend.outputVolume = audible
                    ? automationValue(track.reverbAutomation, at: time, default: track.reverb) : 0
            }
            if !track.delayAutomation.isEmpty {
                node.delaySend.outputVolume = audible
                    ? automationValue(track.delayAutomation, at: time, default: track.delay) : 0
            }
            if !track.eqLowAutomation.isEmpty {
                node.eq.bands[0].gain = automationValue(track.eqLowAutomation, at: time, default: track.eqLow)
            }
            if !track.eqMidAutomation.isEmpty {
                node.eq.bands[1].gain = automationValue(track.eqMidAutomation, at: time, default: track.eqMid)
            }
            if !track.eqHighAutomation.isEmpty {
                node.eq.bands[2].gain = automationValue(track.eqHighAutomation, at: time, default: track.eqHigh)
            }
        }
    }

    /// Start synchronized playback of all tracks from `position` seconds on the timeline.
    /// Returns the host time at which `position` is actually heard (after the schedule lead).
    @discardableResult
    func play(tracks: [Track], from position: TimeInterval, metronome: Bool = false,
              tempo: Double = 120, tempoPoints: [TempoPoint] = [], beatsPerBar: Int = 4,
              loopStart: TimeInterval? = nil, loopEnd: TimeInterval? = nil,
              groups: [TrackGroup] = []) -> UInt64 {
        prepare(tracks: tracks, groups: groups)

        let lead = 0.12 // schedule slightly in the future so every node starts together
        let startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: lead)
        let t0 = AVAudioTime(hostTime: startHost)
        playbackOriginHost = startHost
        playbackOriginPosition = position

        let delays = compensationDelays(tracks.map { nodes[$0.id]?.latency ?? 0 })

        struct Pass { var from: TimeInterval; var until: TimeInterval; var host: UInt64 }
        var passes: [Pass] = []
        let looping = loopStart != nil && loopEnd != nil && (loopEnd! - loopStart!) > 0.05
        if looping, let ls = loopStart, let le = loopEnd {
            var from = position >= le ? ls : position
            var host = startHost
            var guardCount = 0
            while guardCount < 180 && AVAudioTime.seconds(forHostTime: host - startHost) < 600 {
                passes.append(Pass(from: from, until: le, host: host))
                host += AVAudioTime.hostTime(forSeconds: max(0.05, le - from))
                from = ls
                guardCount += 1
            }
        } else {
            passes = [Pass(from: position, until: .greatestFiniteMagnitude, host: startHost)]
        }

        if metronome {
            scheduleMetronome(tempo: tempo, tempoPoints: tempoPoints, from: position, t0: t0, beatsPerBar: beatsPerBar)
        }

        for (index, track) in tracks.enumerated() {
            guard let node = nodes[track.id] else { continue }
            let delay = index < delays.count ? delays[index] : 0

            if let synth = node.synth {
                if !track.isDrumKit { MIDISupport.program(synth.audioUnit, track.program) }
                let notes = performanceNotes(track, tempo: tempo, points: tempoPoints)
                scheduleNotes(notes, controls: track.controls, on: synth, channel: track.midiChannel,
                              from: position, startHost: startHost, delay: delay,
                              loopStart: looping ? loopStart : nil, loopEnd: looping ? loopEnd : nil,
                              tempo: tempo, points: tempoPoints)
                continue
            }

            guard let player = node.player else { continue }
            player.stop()
            for pass in passes {
                scheduleClips(track, player: player, from: pass.from, until: pass.until, at: pass.host, delay: delay)
            }
            player.play(at: t0)
        }
        return startHost
    }

    /// Notes to perform. Regions, when present, are the arrangement; otherwise the flat list.
    private func performanceNotes(_ track: Track, tempo: Double, points: [TempoPoint]) -> [MIDINote] {
        guard !track.regions.isEmpty else { return track.notes }
        return track.regions.flatMap { region in
            region.notes.map { note in
                var copy = note
                let beat = region.startBeat + max(0, note.startBeat >= 0 ? note.startBeat : note.start)
                let length = note.durationBeats >= 0 ? note.durationBeats : note.duration
                copy.start = beatsToSeconds(beat, base: tempo, points: points)
                copy.duration = max(0.01, beatsToSeconds(beat + length, base: tempo, points: points) - copy.start)
                return copy
            }
        }
    }

    private func scheduleClips(_ track: Track, player: AVAudioPlayerNode, from: TimeInterval,
                               until: TimeInterval, at host: UInt64, delay: TimeInterval) {
        for clip in track.clips {
            guard !clip.muted, let file = try? AVAudioFile(forReading: clip.asset.url) else { continue }
            let sampleRate = file.processingFormat.sampleRate
            let slices = compSlices(comp: clip.comp, takes: clip.takes, activeTake: clip.activeTake,
                                    clipOffset: clip.offset, clipDuration: clip.duration)
            for slice in slices {
                let sliceStart = clip.startTime + slice.timelineOffset
                let sliceEnd = sliceStart + slice.duration
                guard sliceEnd > from, sliceStart < until else { continue }
                let playFrom = max(sliceStart, from)
                let playUntil = min(sliceEnd, until)
                let intoSlice = playFrom - sliceStart
                let frames = AVAudioFrameCount(max(0, (playUntil - playFrom) * sampleRate))
                guard frames > 0 else { continue }
                let startFrame = AVAudioFramePosition((slice.assetOffset + intoSlice) * sampleRate)
                guard file.length > startFrame else { continue }
                let whenSeconds = delay + max(0, playFrom - from)
                let when = AVAudioTime(hostTime: host + AVAudioTime.hostTime(forSeconds: whenSeconds))
                let fadeInFrames = Int(max(0, clip.fadeIn - slice.timelineOffset - intoSlice) * sampleRate)
                let fadeOutFrames = Int(clip.fadeOut * sampleRate)
                if let buffer = ClipBuffer.faded(file: file, startFrame: startFrame, frames: frames,
                                                 fadeInFrames: fadeInFrames, fadeOutFrames: fadeOutFrames,
                                                 gain: clip.gain, curve: clip.fadeCurve) {
                    player.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
                }
            }
        }
    }

    /// Fire note on/off and controller changes from the same host clock as the audio players.
    /// One queue item per track walks the events, including later loop passes.
    private func scheduleNotes(_ notes: [MIDINote], controls: [MIDIControl], on synth: AVAudioUnit,
                               channel: UInt8, from position: TimeInterval, startHost: UInt64,
                               delay: TimeInterval, loopStart: TimeInterval?, loopEnd: TimeInterval?,
                               tempo: Double, points: [TempoPoint]) {
        struct Hit {
            var host: UInt64
            var on: Bool
            var pitch: Int
            var velocity: Int
            var controller: Int?
        }
        var hits: [Hit] = []
        func add(from position: TimeInterval, at host0: UInt64, until: TimeInterval) {
            for note in notes {
                guard note.start < until else { continue }
                let offDelay = note.start + note.duration - position
                guard offDelay > 0 else { continue }
                hits.append(Hit(host: host0 + AVAudioTime.hostTime(forSeconds: delay + max(0, note.start - position)),
                                on: true, pitch: note.pitch, velocity: note.velocity, controller: nil))
                let offAt = note.start + note.duration
                if offAt < until {
                    hits.append(Hit(host: host0 + AVAudioTime.hostTime(forSeconds: delay + offDelay),
                                    on: false, pitch: note.pitch, velocity: 0, controller: nil))
                }
            }
            for cc in controls {
                let t = beatsToSeconds(cc.beat, base: tempo, points: points)
                guard t >= position, t < until else { continue }
                hits.append(Hit(host: host0 + AVAudioTime.hostTime(forSeconds: delay + t - position),
                                on: false, pitch: 0, velocity: cc.value, controller: cc.controller))
            }
        }
        if let ls = loopStart, let le = loopEnd, le > ls {
            var from = position >= le ? ls : position
            var host = startHost
            var guardCount = 0
            while guardCount < 180 && AVAudioTime.seconds(forHostTime: host - startHost) < 600 {
                add(from: from, at: host, until: le)
                host += AVAudioTime.hostTime(forSeconds: max(0.05, le - from))
                from = ls
                guardCount += 1
            }
        } else {
            add(from: position, at: startHost, until: .greatestFiniteMagnitude)
        }
        guard !hits.isEmpty else { return }
        hits.sort { $0.host < $1.host }

        let au = synth.audioUnit
        var item: DispatchWorkItem!
        item = DispatchWorkItem {
            for hit in hits {
                if item.isCancelled { return }
                var now = mach_absolute_time()
                while now < hit.host {
                    if item.isCancelled { return }
                    let remain = AVAudioTime.seconds(forHostTime: hit.host - now)
                    if remain > 0.02 {
                        Thread.sleep(forTimeInterval: min(remain - 0.001, 0.02))
                    } else if remain > 0.001 {
                        Thread.sleep(forTimeInterval: remain - 0.0005)
                    } else {
                        while mach_absolute_time() < hit.host {
                            if item.isCancelled { return }
                        }
                        break
                    }
                    now = mach_absolute_time()
                }
                if item.isCancelled { return }
                if let controller = hit.controller {
                    MIDISupport.control(au, controller: controller, value: hit.velocity, channel: channel)
                } else if hit.on {
                    MIDISupport.noteOn(au, pitch: hit.pitch, velocity: hit.velocity, channel: channel)
                } else {
                    MIDISupport.noteOff(au, pitch: hit.pitch, channel: channel)
                }
            }
        }
        midiWorkItems.append(item)
        DispatchQueue.global(qos: .userInteractive).async(execute: item)
    }

    /// Play one bar of metronome clicks, then call `completion` (for a recording count-in).
    func playCountIn(tempo: Double, beatsPerBar: Int, completion: @escaping () -> Void) {
        guard tempo > 0 else { completion(); return }
        if !engine.isRunning { try? engine.start() }
        let beat = 60.0 / tempo
        let lead = 0.1
        let t0 = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: lead))
        metronomePlayer.stop()
        let bpb = max(1, beatsPerBar)
        for i in 0..<bpb {
            let when = AVAudioTime(hostTime: t0.hostTime + AVAudioTime.hostTime(forSeconds: Double(i) * beat))
            if let buffer = (i == 0) ? accentClick : normalClick {
                metronomePlayer.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
            }
        }
        metronomePlayer.play(at: t0)
        let done = t0.hostTime + AVAudioTime.hostTime(forSeconds: Double(bpb) * beat)
        DispatchQueue.global(qos: .userInteractive).async {
            var now = mach_absolute_time()
            while now < done {
                let remain = AVAudioTime.seconds(forHostTime: done - now)
                if remain > 0.02 { Thread.sleep(forTimeInterval: min(0.02, remain - 0.001)) }
                else { while mach_absolute_time() < done {} ; break }
                now = mach_absolute_time()
            }
            DispatchQueue.main.async { completion() }
        }
    }

    func stop() {
        midiWorkItems.forEach { $0.cancel() }
        midiWorkItems.removeAll()
        for node in nodes.values {
            node.player?.stop()
            if let au = node.synth?.audioUnit { MIDISupport.allNotesOff(au) }
        }
        metronomePlayer.stop()
    }

    /// Tear down all track nodes (used when switching projects).
    func reset() {
        stop()
        for node in nodes.values {
            let tapped = node.plugins.last ?? node.comp
            tapped.removeTap(onBus: 0)
            var units: [AVAudioNode] = [node.mixer, node.eq, node.comp, node.reverbSend, node.delaySend]
            if let player = node.player { units.append(player) }
            if let synth = node.synth { units.append(synth) }
            units.append(contentsOf: node.plugins)
            units.forEach { engine.detach($0) }
        }
        nodes.removeAll()
        for mixer in groupMixers.values { engine.detach(mixer) }
        groupMixers.removeAll()
        if let node = reverbUnit { engine.detach(node) }
        if let node = delayUnit { engine.detach(node) }
        if let node = reverbBus { engine.detach(node) }
        if let node = delayBus { engine.detach(node) }
        reverbUnit = nil
        delayUnit = nil
        reverbBus = nil
        delayBus = nil
        removeInputTap()
        if let monitorSend {
            engine.disconnectNodeOutput(monitorSend)
            engine.detach(monitorSend)
        }
        self.monitorSend = nil
        monitoring = false
        captureFile = nil
    }

    /// Rebuild every track node (used after the plugin chain changes).
    func reload(tracks: [Track], groups: [TrackGroup]? = nil) {
        reset()
        prepare(tracks: tracks, groups: groups)
    }

    /// The live AVAudioUnit for a track's inserted plugin (for showing its UI).
    func pluginUnit(trackID: UUID, index: Int) -> AVAudioUnit? {
        guard let node = nodes[trackID], node.plugins.indices.contains(index) else { return nil }
        return node.plugins[index]
    }

    /// The live AU instrument for an instrument track (for showing its editor).
    func instrumentUnit(trackID: UUID) -> AVAudioUnit? {
        nodes[trackID]?.synth
    }

    /// Serialize a live plugin's full state (knob positions etc.) for persistence/export.
    func pluginState(trackID: UUID, index: Int) -> Data? {
        guard let node = nodes[trackID], node.plugins.indices.contains(index),
              let state = node.plugins[index].auAudioUnit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    /// Hear the input through an armed track's channel strip. One engine, so the mic is not opened twice.
    func setInputMonitor(_ on: Bool, trackID: UUID?) {
        let input = engine.inputNode
        removeInputTap()
        if let monitorSend { engine.disconnectNodeOutput(monitorSend) }
        monitoring = false
        guard on, let trackID, let node = nodes[trackID],
              input.inputFormat(forBus: 0).channelCount > 0 else { return }
        let format = input.inputFormat(forBus: 0)
        let send = monitorSend ?? AVAudioMixerNode()
        if monitorSend == nil {
            engine.attach(send)
            monitorSend = send
        }
        engine.connect(input, to: send, format: format)
        engine.connect(send, to: node.mixer, fromBus: 0, toBus: 1, format: format)
        installInputTap(format: format)
        monitoring = true
        if !engine.isRunning { try? engine.start() }
    }

    func beginCapture() -> URL? {
        guard let dir = try? LibraryStorage.importsDirectory() else { return nil }
        let url = dir.appendingPathComponent("\(UUID().uuidString)-recording.caf")
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.channelCount > 0, let file = try? AVAudioFile(forWriting: url, settings: format.settings) else {
            return nil
        }
        captureURL = url
        captureFile = file
        if !inputTapped { installInputTap(format: format) }
        if !engine.isRunning { try? engine.start() }
        return url
    }

    func endCapture() -> URL? {
        let keepMonitor = monitoring
        removeInputTap()
        if keepMonitor, let format = Optional(engine.inputNode.inputFormat(forBus: 0)), format.channelCount > 0 {
            installInputTap(format: format)
        }
        let url = captureURL
        captureFile = nil
        captureURL = nil
        return url
    }

    private func installInputTap(format: AVAudioFormat) {
        removeInputTap()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            try? self?.captureFile?.write(from: buffer)
            guard let channels = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            var peak: Float = 0
            for c in 0..<Int(buffer.format.channelCount) {
                let samples = channels[c]
                for i in 0..<n { peak = max(peak, abs(samples[i])) }
            }
            self?.onInputLevel?(min(1, peak))
        }
        inputTapped = true
    }

    private func removeInputTap() {
        guard inputTapped else { return }
        engine.inputNode.removeTap(onBus: 0)
        inputTapped = false
    }

    private func ensureAuxes(format: AVAudioFormat) {
        guard reverbUnit == nil, delayUnit == nil else { return }
        let reverb = AVAudioUnitReverb()
        reverb.loadFactoryPreset(.mediumHall)
        reverb.wetDryMix = 100
        let delay = AVAudioUnitDelay()
        delay.delayTime = 0.33
        delay.feedback = 30
        delay.wetDryMix = 100
        let rBus = AVAudioMixerNode()
        let dBus = AVAudioMixerNode()
        [reverb, delay, rBus, dBus].forEach { engine.attach($0) }
        engine.connect(rBus, to: reverb, format: format)
        engine.connect(reverb, to: mainMixer, format: format)
        engine.connect(dBus, to: delay, format: format)
        engine.connect(delay, to: mainMixer, format: format)
        reverbUnit = reverb
        delayUnit = delay
        reverbBus = rBus
        delayBus = dBus
    }

    private func groupMixer(for id: UUID?, format: AVAudioFormat) -> AVAudioNode {
        guard let id else { return mainMixer }
        if let existing = groupMixers[id] { return existing }
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)
        engine.connect(mixer, to: mainMixer, format: format)
        let group = routingGroups.first { $0.id == id }
        mixer.outputVolume = group?.muted == true ? 0 : (group?.volume ?? 1)
        groupMixers[id] = mixer
        return mixer
    }

    private func rememberPeak(_ id: UUID, _ peak: Float) {
        peakLock.lock()
        sourcePeaks[id] = peak
        peakLock.unlock()
    }

    private func ducked(_ track: Track, fallback: Float) -> Float {
        guard let source = track.sidechainID else { return fallback }
        peakLock.lock()
        let peak = sourcePeaks[source] ?? 0
        peakLock.unlock()
        return fallback * max(0.05, 1 - min(1, peak) * 0.9)
    }
}
