import AVFoundation
import SwiftUI

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var assetID: UUID?
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func load(url: URL, assetID: UUID) throws {
        stop()
        let next = try AVAudioPlayer(contentsOf: url)
        next.prepareToPlay()
        player = next
        self.assetID = assetID
        duration = next.duration
    }

    func toggle(at position: Double? = nil) {
        guard let player else { return }
        if let position { seek(position) }
        if isPlaying && position == nil {
            player.pause(); isPlaying = false; timer?.invalidate(); return
        }
        isPlaying = player.play()
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { timer.invalidate(); return }
                self.time = player.currentTime
                self.isPlaying = player.isPlaying
                if !player.isPlaying { timer.invalidate() }
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func seek(_ position: Double) {
        let value = max(0, min(position.isFinite ? position : 0, duration))
        player?.currentTime = value
        time = value
    }

    func stop() {
        player?.stop(); player = nil; timer?.invalidate(); timer = nil
        time = 0; duration = 0; isPlaying = false; assetID = nil
    }
}

struct ObservedPlaybackView<Content: View>: View {
    @ObservedObject var playback: PlaybackController
    @ViewBuilder let content: (PlaybackController) -> Content
    var body: some View { content(playback) }
}
