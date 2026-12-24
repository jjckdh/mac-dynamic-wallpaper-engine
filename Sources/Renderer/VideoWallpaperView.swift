import AVFoundation
import AppKit
import Foundation

final class VideoWallpaperView: NSView {
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var looperStatusObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var didReportCurrentError = false
    private var currentVideoPath: String?
    private var isPaused = false
    private var playbackConfig: PlaybackConfig = .defaultConfig
    private var bufferSeconds: Double = 1.0

    var onPlaybackError: ((String, String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        teardown()
    }

    override func makeBackingLayer() -> CALayer {
        let playerLayer = AVPlayerLayer()
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.clear.cgColor
        return playerLayer
    }

    func loadVideo(path: String, bufferSeconds: Double, playback: PlaybackConfig, paused: Bool) {
        self.bufferSeconds = max(0.3, min(3.0, bufferSeconds))
        self.playbackConfig = playback
        self.isPaused = paused

        if currentVideoPath == path, queuePlayer != nil {
            applyPlaybackConfig(playback)
            setPaused(paused)
            return
        }

        teardown()
        currentVideoPath = path

        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = self.bufferSeconds
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false

        let player = AVQueuePlayer()
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .none

        let loop = AVPlayerLooper(player: player, templateItem: item)
        self.queuePlayer = player
        self.looper = loop
        self.didReportCurrentError = false
        self.itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            if observedItem.status == .failed {
                self?.reportErrorIfNeeded(path: path, error: observedItem.error)
            }
        }
        self.looperStatusObservation = loop.observe(\.status, options: [.initial, .new]) { [weak self] observedLooper, _ in
            if observedLooper.status == .failed {
                self?.reportErrorIfNeeded(path: path, error: observedLooper.error)
            }
        }

        if let pLayer = layer as? AVPlayerLayer {
            pLayer.player = player
            pLayer.videoGravity = mapGravity(playback.fillMode)
        }

        applyPlaybackConfig(playback)
        if paused {
            player.pause()
        } else {
            player.playImmediately(atRate: max(0.25, playback.rate))
        }
    }

    func applyPlaybackConfig(_ playback: PlaybackConfig) {
        playbackConfig = playback
        if let pLayer = layer as? AVPlayerLayer {
            pLayer.videoGravity = mapGravity(playback.fillMode)
        }
        guard let player = queuePlayer else { return }
        player.isMuted = playback.muted
        player.volume = playback.muted ? 0.0 : max(0.0, min(1.0, playback.volume))
        if !isPaused {
            player.rate = max(0.25, min(2.0, playback.rate))
        }
    }

    func applyBufferDuration(_ seconds: Double) {
        bufferSeconds = max(0.3, min(3.0, seconds))
        queuePlayer?.currentItem?.preferredForwardBufferDuration = bufferSeconds
    }

    func setPaused(_ paused: Bool) {
        if paused == isPaused, queuePlayer != nil {
            return
        }
        isPaused = paused
        guard let player = queuePlayer else { return }
        if paused {
            player.pause()
        } else {
            player.playImmediately(atRate: max(0.25, min(2.0, playbackConfig.rate)))
        }
    }

    private func reportErrorIfNeeded(path: String, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.currentVideoPath == path,
                  !self.didReportCurrentError else {
                return
            }
            self.didReportCurrentError = true
            let detail = error?.localizedDescription ?? "AVFoundation 无法打开或解码该视频文件"
            self.onPlaybackError?(path, detail)
        }
    }

    func teardown() {
        looperStatusObservation?.invalidate()
        looperStatusObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        didReportCurrentError = false
        looper?.disableLooping()
        looper = nil
        if let player = queuePlayer {
            player.pause()
            player.removeAllItems()
        }
        queuePlayer = nil
        if let pLayer = layer as? AVPlayerLayer {
            pLayer.player = nil
        }
        currentVideoPath = nil
    }

    private func mapGravity(_ mode: VideoFillMode) -> AVLayerVideoGravity {
        switch mode {
        case .aspectFill:
            return .resizeAspectFill
        case .aspectFit:
            return .resizeAspect
        case .stretch:
            return .resize
        }
    }
}
