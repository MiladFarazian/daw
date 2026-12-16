import AVFoundation
import AudioToolbox

/// Bounces the timeline to a stereo WAV using AVAudioEngine's offline manual-rendering mode.
/// Builds a throwaway graph so it never disturbs live playback.
enum AudioExporter {
    enum ExportError: LocalizedError {
        case noContent
        case renderFailed
        var errorDescription: String? {
            switch self {
            case .noContent: return "Nothing to export."
            case .renderFailed: return "Offline render failed."
            }
        }
    }

    /// `masterChain` inserts the same master EQ and peak limiter the live engine plays through.
    /// `tail` keeps rendering after `duration` so reverb and delay decay into the file.
    static func render(tracks: [Track], duration: TimeInterval, to url: URL,
                       from: TimeInterval = 0, aac: Bool = false, masterVolume: Float = 1.0,
                       masterEQLow: Float = 0, masterEQMid: Float = 0, masterEQHigh: Float = 0,
                       masterChain: Bool = false, tail: TimeInterval = 0,
                       groups: [TrackGroup] = [],
                       sampleRate: Double = 44_100) throws {
        let renderDuration = duration + max(0, tail)
        let totalFrames = AVAudioFramePosition((renderDuration * sampleRate).rounded(.up))
        guard totalFrames > 0,
              let renderFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw ExportError.noContent
        }

        let engine = AVAudioEngine()
        let mainMixer = engine.mainMixerNode
        mainMixer.outputVolume = max(0, min(1, masterVolume))
        let soloing = tracks.contains { $0.isSoloed }

        var players: [AVAudioPlayerNode] = []
        var synths: [(au: AVAudioUnit, program: Int)] = []
        var midiEvents: [MIDISupport.Event] = []
        struct Automated {
            let track: Track
            let mixer: AVAudioMixerNode; let eq: AVAudioUnitEQ
            let reverbSend: AVAudioMixerNode; let delaySend: AVAudioMixerNode
            let audible: Bool
        }
        var automated: [Automated] = []

        let anyReverb = tracks.contains { $0.reverb > 0.001 || !$0.reverbAutomation.isEmpty }
        let anyDelay = tracks.contains { $0.delay > 0.001 || !$0.delayAutomation.isEmpty }
        let reverbSum = AVAudioMixerNode()
        let delaySum = AVAudioMixerNode()
        if anyReverb {
            let sharedReverb = AVAudioUnitReverb()
            sharedReverb.loadFactoryPreset(.mediumHall)
            sharedReverb.wetDryMix = 100
            engine.attach(reverbSum)
            engine.attach(sharedReverb)
            engine.connect(reverbSum, to: sharedReverb, format: renderFormat)
            engine.connect(sharedReverb, to: mainMixer, format: renderFormat)
        }
        if anyDelay {
            let sharedDelay = AVAudioUnitDelay()
            sharedDelay.delayTime = 0.33
            sharedDelay.feedback = 30
            sharedDelay.wetDryMix = 100
            engine.attach(delaySum)
            engine.attach(sharedDelay)
            engine.connect(delaySum, to: sharedDelay, format: renderFormat)
            engine.connect(sharedDelay, to: mainMixer, format: renderFormat)
        }

        var groupMixers: [UUID: AVAudioMixerNode] = [:]
        func destination(for track: Track) -> AVAudioNode {
            guard let gid = track.groupID else { return mainMixer }
            if let existing = groupMixers[gid] { return existing }
            let bus = AVAudioMixerNode()
            engine.attach(bus)
            engine.connect(bus, to: mainMixer, format: renderFormat)
            let group = groups.first { $0.id == gid }
            bus.outputVolume = (group?.muted == true) ? 0 : (group?.volume ?? 1)
            groupMixers[gid] = bus
            return bus
        }

        struct Built {
            var track: Track
            var player: AVAudioPlayerNode?
            var latency: TimeInterval
        }
        struct StaticMix {
            var mixer: AVAudioMixerNode
            var reverbSend: AVAudioMixerNode
            var delaySend: AVAudioMixerNode
            var volume: Float
            var pan: Float
            var reverb: Float
            var delay: Float
        }
        var built: [Built] = []
        var staticMix: [StaticMix] = []
        var pendingMIDI: [(events: [MIDISupport.Event], index: Int)] = []

        for track in tracks {
            let mixer = AVAudioMixerNode()
            let eq = AVAudioUnitEQ(numberOfBands: 3)
            eq.bands[0].filterType = .lowShelf; eq.bands[0].frequency = 120; eq.bands[0].gain = track.eqLow; eq.bands[0].bypass = false
            eq.bands[1].filterType = .parametric; eq.bands[1].frequency = 1000; eq.bands[1].bandwidth = 1.0; eq.bands[1].gain = track.eqMid; eq.bands[1].bypass = false
            eq.bands[2].filterType = .highShelf; eq.bands[2].frequency = 8000; eq.bands[2].gain = track.eqHigh; eq.bands[2].bypass = false
            let comp = AVAudioUnitEffect(audioComponentDescription:
                AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                          componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                          componentManufacturer: kAudioUnitManufacturer_Apple,
                                          componentFlags: 0, componentFlagsMask: 0))
            let reverbSend = AVAudioMixerNode()
            let delaySend = AVAudioMixerNode()
            let useReverb = track.reverb > 0.001 || !track.reverbAutomation.isEmpty
            let useDelay = track.delay > 0.001 || !track.delayAutomation.isEmpty
            reverbSend.outputVolume = track.reverb
            delaySend.outputVolume = track.delay
            var chain: [AVAudioNode] = [mixer, eq, comp]
            if useReverb { chain.append(reverbSend) }
            if useDelay { chain.append(delaySend) }
            chain.forEach { engine.attach($0) }
            let threshold: Float = track.compress <= 0 ? 20 : 20 - track.compress * 50
            AudioUnitSetParameter(comp.audioUnit, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, threshold, 0)
            AudioUnitSetParameter(comp.audioUnit, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 5, 0)
            AudioUnitSetParameter(comp.audioUnit, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.002, 0)
            AudioUnitSetParameter(comp.audioUnit, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.1, 0)

            // Source: a synth (instrument track) or a player (audio track) → mixer.
            var player: AVAudioPlayerNode?
            var sourceLatency: TimeInterval = 0
            if track.isInstrument, let synth = MIDISupport.makeInstrument(for: track) {
                engine.attach(synth)
                engine.connect(synth, to: mixer, format: renderFormat)
                synths.append((synth, track.program))
                sourceLatency = synth.auAudioUnit.latency
                pendingMIDI.append((MIDISupport.events(for: track.notes, au: synth.audioUnit,
                                                       channel: track.midiChannel, from: from, sampleRate: sampleRate),
                                    built.count))
            } else {
                let node = AVAudioPlayerNode()
                engine.attach(node)
                let trackFormat = track.clips.first
                    .flatMap { try? AVAudioFile(forReading: $0.asset.url).processingFormat }
                engine.connect(node, to: mixer, format: trackFormat)
                player = node
            }

            // mixer → eq → comp → [plugins…] → group or master, plus post-fader sends.
            engine.connect(mixer, to: eq, format: renderFormat)
            engine.connect(eq, to: comp, format: renderFormat)
            if useReverb { engine.connect(reverbSend, to: reverbSum, format: renderFormat) }
            if useDelay { engine.connect(delaySend, to: delaySum, format: renderFormat) }
            var tail: AVAudioNode = comp
            var latency = sourceLatency
            for ref in track.plugins {
                guard let plugin = PluginHost.instantiate(ref) else { continue }
                engine.attach(plugin)
                engine.connect(tail, to: plugin, format: renderFormat)
                tail = plugin
                latency += plugin.auAudioUnit.latency
            }
            let dest = destination(for: track)
            let destBus = (dest as? AVAudioMixerNode)?.nextAvailableInputBus ?? 0
            var points = [AVAudioConnectionPoint(node: dest, bus: destBus)]
            if useReverb { points.append(AVAudioConnectionPoint(node: reverbSend, bus: 0)) }
            if useDelay { points.append(AVAudioConnectionPoint(node: delaySend, bus: 0)) }
            if points.count == 1 {
                engine.connect(tail, to: dest, fromBus: 0, toBus: destBus, format: renderFormat)
            } else {
                engine.connect(tail, to: points, fromBus: 0, format: renderFormat)
            }

            let audible = soloing ? track.isSoloed : !track.isMuted
            let group = track.groupID.flatMap { gid in groups.first { $0.id == gid } }
            let fader = audible && group?.muted != true ? track.volume : 0
            mixer.outputVolume = fader
            mixer.pan = track.pan
            staticMix.append(StaticMix(mixer: mixer, reverbSend: reverbSend, delaySend: delaySend,
                                       volume: fader, pan: track.pan, reverb: track.reverb, delay: track.delay))
            if track.hasAutomation {
                automated.append(Automated(track: track, mixer: mixer, eq: eq,
                                           reverbSend: reverbSend, delaySend: delaySend, audible: audible))
            }
            built.append(Built(track: track, player: player, latency: latency))
            if let player { players.append(player) }
        }

        let delays = compensationDelays(built.map(\.latency))
        for (index, item) in built.enumerated() {
            guard let player = item.player else { continue }
            let delay = delays[index]
            for clip in item.track.clips {
                guard !clip.muted, let file = try? AVAudioFile(forReading: clip.asset.url) else { continue }
                let fileRate = file.processingFormat.sampleRate
                let slices = compSlices(comp: clip.comp, takes: clip.takes, activeTake: clip.activeTake,
                                        clipOffset: clip.offset, clipDuration: clip.duration)
                for slice in slices {
                    let sliceStart = clip.startTime + slice.timelineOffset
                    let sliceEnd = sliceStart + slice.duration
                    guard sliceEnd > from else { continue }
                    let intoSlice = max(0, from - sliceStart)
                    let startFrame = AVAudioFramePosition((slice.assetOffset + intoSlice) * fileRate)
                    let available = file.length - startFrame
                    guard available > 0 else { continue }
                    let frames = AVAudioFrameCount(max(0, min((slice.duration - intoSlice) * fileRate, Double(available))))
                    guard frames > 0 else { continue }
                    let whenSeconds = delay + max(0, sliceStart - from)
                    let when = AVAudioTime(sampleTime: AVAudioFramePosition(whenSeconds * sampleRate), atRate: sampleRate)
                    let fadeIn = max(0, clip.fadeIn - slice.timelineOffset - intoSlice)
                    if let buffer = ClipBuffer.faded(file: file, startFrame: startFrame, frames: frames,
                                                     fadeInFrames: Int(fadeIn * fileRate),
                                                     fadeOutFrames: Int(clip.fadeOut * fileRate),
                                                     gain: clip.gain, curve: clip.fadeCurve) {
                        player.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
                    }
                }
            }
        }
        for pending in pendingMIDI {
            let shift = AVAudioFramePosition((delays[pending.index] * sampleRate).rounded())
            midiEvents += pending.events.map { event in
                var moved = event
                moved.sample += shift
                return moved
            }
        }

        if masterChain {
            let masterEQ = AVAudioUnitEQ(numberOfBands: 3)
            let low = masterEQ.bands[0]
            low.filterType = .lowShelf; low.frequency = 120; low.bypass = false; low.gain = masterEQLow
            let mid = masterEQ.bands[1]
            mid.filterType = .parametric; mid.frequency = 1000; mid.bandwidth = 1.0
            mid.bypass = false; mid.gain = masterEQMid
            let high = masterEQ.bands[2]
            high.filterType = .highShelf; high.frequency = 8000; high.bypass = false; high.gain = masterEQHigh
            let limiter = AVAudioUnitEffect(audioComponentDescription:
                AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                          componentSubType: kAudioUnitSubType_PeakLimiter,
                                          componentManufacturer: kAudioUnitManufacturer_Apple,
                                          componentFlags: 0, componentFlagsMask: 0))
            engine.attach(masterEQ)
            engine.attach(limiter)
            engine.disconnectNodeOutput(mainMixer)
            engine.connect(mainMixer, to: masterEQ, format: renderFormat)
            engine.connect(masterEQ, to: limiter, format: renderFormat)
            engine.connect(limiter, to: engine.outputNode, format: renderFormat)
        }

        try engine.enableManualRenderingMode(.offline, format: renderFormat,
                                             maximumFrameCount: 4096)
        try engine.start()
        // Starting the engine can put mixer faders back to unity. Put the mix back
        // before the first buffer, or a dry track picks up the shared hall and delay.
        for mix in staticMix {
            mix.mixer.outputVolume = mix.volume
            mix.mixer.pan = mix.pan
            mix.reverbSend.outputVolume = mix.reverb
            mix.delaySend.outputVolume = mix.delay
        }
        for (id, bus) in groupMixers {
            let group = groups.first { $0.id == id }
            bus.outputVolume = (group?.muted == true) ? 0 : (group?.volume ?? 1)
        }
        players.forEach { $0.play() }
        for synth in synths { MIDISupport.program(synth.au.audioUnit, synth.program) }

        let settings: [String: Any] = aac
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
               AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
            : renderFormat.settings
        let outputFile = try AVAudioFile(forWriting: url, settings: settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw ExportError.renderFailed
        }

        // Apply volume/pan automation at the given timeline time.
        func updateAutomation(at time: TimeInterval) {
            for a in automated {
                let t = a.track
                if !t.volumeAutomation.isEmpty {
                    a.mixer.outputVolume = a.audible ? automationValue(t.volumeAutomation, at: time, default: t.volume) : 0
                }
                if !t.panAutomation.isEmpty { a.mixer.pan = automationValue(t.panAutomation, at: time, default: t.pan) }
                if !t.reverbAutomation.isEmpty { a.reverbSend.outputVolume = automationValue(t.reverbAutomation, at: time, default: t.reverb) }
                if !t.delayAutomation.isEmpty { a.delaySend.outputVolume = automationValue(t.delayAutomation, at: time, default: t.delay) }
                if !t.eqLowAutomation.isEmpty { a.eq.bands[0].gain = automationValue(t.eqLowAutomation, at: time, default: t.eqLow) }
                if !t.eqMidAutomation.isEmpty { a.eq.bands[1].gain = automationValue(t.eqMidAutomation, at: time, default: t.eqMid) }
                if !t.eqHighAutomation.isEmpty { a.eq.bands[2].gain = automationValue(t.eqHighAutomation, at: time, default: t.eqHigh) }
            }
        }

        // Render up to a target sample, writing each chunk. When automation is present,
        // step at ~control rate so envelopes are applied smoothly.
        // ~6 ms at 44.1 kHz. A 10 ms fade has to be a ramp, not a held step.
        let autoStep: AVAudioFrameCount = automated.isEmpty ? buffer.frameCapacity : 256
        func renderUpTo(_ target: AVAudioFramePosition) throws {
            while engine.manualRenderingSampleTime < target {
                let cur = engine.manualRenderingSampleTime
                if !automated.isEmpty { updateAutomation(at: from + Double(cur) / sampleRate) }
                let remaining = target - cur
                let toRender = min(min(AVAudioFrameCount(remaining), buffer.frameCapacity), autoStep)
                switch try engine.renderOffline(toRender, to: buffer) {
                case .success:
                    try outputFile.write(from: buffer)
                case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                    continue
                case .error:
                    throw ExportError.renderFailed
                @unknown default:
                    throw ExportError.renderFailed
                }
            }
        }

        // Render to each MIDI event's time, fire it, then finish — sample-accurate.
        let sortedEvents = midiEvents.sorted { $0.sample < $1.sample }
        for event in sortedEvents where event.sample < totalFrames {
            try renderUpTo(event.sample)
            if event.isOn {
                MIDISupport.noteOn(event.au, pitch: event.pitch, velocity: event.velocity, channel: event.channel)
            } else {
                MIDISupport.noteOff(event.au, pitch: event.pitch, channel: event.channel)
            }
        }
        try renderUpTo(totalFrames)

        players.forEach { $0.stop() }
        engine.stop()
    }

    /// Peak-normalize a rendered WAV in place to `targetPeak` (≈ −1 dBFS by default).
    static func normalizeFile(at url: URL, targetPeak: Float = 0.89) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength), channels = Int(format.channelCount)

        var peak: Float = 0
        for c in 0..<channels { let p = data[c]; for i in 0..<n { let a = abs(p[i]); if a > peak { peak = a } } }
        guard peak > 0.0001 else { return }
        let gain = min(targetPeak / peak, 8)            // cap boost to avoid blowing up near-silence
        guard abs(gain - 1) > 0.01 else { return }      // already at target
        for c in 0..<channels { let p = data[c]; for i in 0..<n { p[i] *= gain } }

        // Rewrite via a temp file, then swap.
        let tmp = url.deletingLastPathComponent().appendingPathComponent("norm-\(UUID().uuidString).wav")
        let outFile = try AVAudioFile(forWriting: tmp, settings: format.settings)
        try outFile.write(from: buffer)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
