import Foundation

/// A serializable snapshot of a project. Audio is referenced by filename in the
/// app library (Application Support/Gosan/Imports); waveforms are recomputed on load.
struct ProjectDocument: Codable {
    var version = 1
    var name: String
    var tempo: Double
    var pixelsPerSecond: Double
    var tracks: [TrackData]
    var markers: [Marker] = []
    var masterEqLow: Float = 0
    var masterEqMid: Float = 0
    var masterEqHigh: Float = 0
    var masterVolume: Float = 1.0
    var beatsPerBar: Int = 4
    var scaleLockEnabled: Bool = false
    var scaleLockRoot: Int = 0
    var scaleLockScale: Int = 0     // 0 = major, 1 = minor
    var tempoPoints: [TempoPoint] = []
    var groups: [GroupData] = []

    struct GroupData: Codable {
        var id: UUID
        var name: String
        var colorIndex: Int
        var collapsed: Bool = false
        var volume: Float = 1.0
        var muted: Bool = false
        var soloed: Bool = false
    }

    struct TrackData: Codable {
        var name: String
        var colorIndex: Int
        var volume: Float
        var pan: Float
        var reverb: Float = 0
        var delay: Float = 0
        var compress: Float = 0
        var eqLow: Float = 0
        var eqMid: Float = 0
        var eqHigh: Float = 0
        var isMuted: Bool
        var isSoloed: Bool
        var groupID: UUID? = nil
        var clips: [ClipData]
        var isInstrument: Bool = false
        var isDrumKit: Bool = false
        var program: Int = 0
        var instrumentPlugin: PluginRef? = nil
        var notes: [NoteData] = []
        var volumeAutomation: [PointData] = []
        var panAutomation: [PointData] = []
        var reverbAutomation: [PointData] = []
        var delayAutomation: [PointData] = []
        var eqLowAutomation: [PointData] = []
        var eqMidAutomation: [PointData] = []
        var eqHighAutomation: [PointData] = []
        var plugins: [PluginRef] = []
        var controls: [ControlData]? = nil
        var sidechainID: UUID? = nil
    }

    struct ControlData: Codable {
        var controller: Int
        var beat: Double
        var value: Int
        var time: TimeInterval = 0
    }

    struct NoteData: Codable {
        var pitch: Int
        var start: TimeInterval
        var duration: TimeInterval
        var velocity: Int = 100
        var startBeat: Double? = nil
        var durationBeats: Double? = nil
    }

    struct PointData: Codable {
        var time: TimeInterval
        var value: Float
    }

    struct ClipData: Codable {
        var assetFile: String       // filename within the library
        var assetName: String
        var sampleRate: Double
        var assetDuration: TimeInterval
        var startTime: TimeInterval
        var offset: TimeInterval
        var duration: TimeInterval
        var fadeIn: TimeInterval = 0
        var fadeOut: TimeInterval = 0
        var fadeCurve: Int = 0
        var gain: Float = 1.0
        var muted: Bool = false
        var customName: String? = nil
        var takes: [TakeData] = []     // take folder (all takes share this clip's assetFile)
        var activeTake: Int = 0
        /// Suno clip ID for stem-split / extend; nil for non-Suno clips.
        /// Decoded with decodeIfPresent so old saved projects (missing key) still load.
        var sunoClipID: String? = nil
        /// Suno style tags; nil for non-Suno clips or clips generated before Wave 2.
        /// Decoded with decodeIfPresent so old saved projects (missing key) still load.
        var sunoStyleTags: String? = nil
        var comp: [CompSegment]? = nil
    }

    struct TakeData: Codable {
        var offset: TimeInterval
        var duration: TimeInterval
        var name: String
    }
}
