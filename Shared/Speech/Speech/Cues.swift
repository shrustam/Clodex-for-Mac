import AudioToolbox
import AVFoundation

/// The short sounds (the reference Speaker cue / think_start, talk.CUES and TICKS; exported by
/// tools/shared.py): while the model thinks a metronome ticks, high and low every 0.5 s, until his voice begins or
/// the turn ends (owner 22.11.2026; 26.11.2026: the iPhone had none); «think» when a quick command is taken (as on Android:
/// THINK); the camera's shutter for a still (the reference freedesktop shutter; here iOS's own).
final class Cues {
    static let shared = Cues()
    private var metronome: AVAudioPlayer?
    private var think: AVAudioPlayer?

    private static func player(_ name: String) -> AVAudioPlayer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "shared") else { return nil }
        let player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        return player
    }

    /// Checks play the sounds at no volume (Clodex for Mac, 30.11.2026: a check's metronome over the app's own, two at once).
    var silent = false
    private var volume: Float { silent ? 0 : PhoneTools.voiceGain }

    /// The metronome from now until thinkStop(), silent while the voice speaks (voice).
    func thinkStart() {
        wanted = true
        if metronome == nil { metronome = Self.player("metronome") }
        guard let metronome, !metronome.isPlaying, !voiceOn else { return }
        metronome.numberOfLoops = -1
        metronome.volume = volume
        metronome.currentTime = 0
        metronome.play()
    }

    func thinkStop() { wanted = false; metronome?.stop() }

    private var wanted = false, voiceOn = false
    /// The voice began or ended (Clodex for Mac, owner 30.11.2026: «while you speak there must be no metronome» — it
    /// ticked over an answer said while a turn still thought): it waits while the voice speaks and goes on after it
    /// while the turn still thinks.
    func voice(_ on: Bool) {
        voiceOn = on
        if on { metronome?.pause() } else if wanted { thinkStart() }
    }
    /// The metronome is heard now (checks).
    var ticking: Bool { metronome?.isPlaying ?? false }

    private var listen: AVAudioPlayer?

    /// «listen»: the trigger word alone with nothing to ask (the reference talk.CUES["listen"];
    /// owner 26.11.2026: brought back in the other assistant apps).
    @discardableResult func listening() -> Double {
        if listen == nil { listen = Self.player("sound_listen") }
        listen?.volume = volume
        listen?.currentTime = 0
        listen?.play()
        return listen?.duration ?? 0   // its length: Clodex for Mac keeps it out of the microphone
    }

    private var stop: AVAudioPlayer?

    /// «stop»: listening ends (Clodex for Mac: a conversation or a dictation; owner 27.11.2026: «listen» backwards — the
    /// same two tones, 1320 then 880 Hz). An app without the file stays silent.
    func stopped() {
        if stop == nil { stop = Self.player("sound_stop") }
        stop?.volume = volume
        stop?.currentTime = 0
        stop?.play()
    }

    /// «think»: a quick command is taken.
    func taken() {
        if think == nil { think = Self.player("sound_think") }
        think?.volume = volume
        think?.currentTime = 0
        think?.play()
    }

    /// The shutter of a still.
    func shutter() { AudioServicesPlaySystemSound(1108) }
}
