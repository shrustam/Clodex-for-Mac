import AudioToolbox
import AVFoundation

/// the assistant's short sounds, the reference (Speaker cue / think_start, talk.CUES and TICKS; exported by
/// tools/shared.py): while the model thinks a metronome ticks, high and low every 0.5 s, until his voice begins or
/// the turn ends (owner 22.11.2026; 26.11.2026: the iPhone had none); «think» when a quick command is taken (the phone app's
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

    private var volume: Float { PhoneTools.voiceGain }

    /// The metronome from now until thinkStop().
    func thinkStart() {
        if metronome == nil { metronome = Self.player("metronome") }
        guard let metronome, !metronome.isPlaying else { return }
        metronome.numberOfLoops = -1
        metronome.volume = volume
        metronome.currentTime = 0
        metronome.play()
    }

    func thinkStop() { metronome?.stop() }

    private var listen: AVAudioPlayer?

    /// «listen»: the trigger word alone with nothing to ask (the reference talk.CUES["listen"], the phone app's sound_listen;
    /// owner 26.11.2026: «вернём, как было»).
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
