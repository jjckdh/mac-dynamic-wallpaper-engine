import Foundation

final class PlaylistScheduler {
    private var timer: Timer?
    private var config: PlaylistConfig
    var onAdvanceRequested: ((String) -> Void)?

    init(config: PlaylistConfig) {
        self.config = config
    }

    func updateConfig(_ newConfig: PlaylistConfig) {
        config = newConfig
        reschedule()
    }

    func reschedule() {
        timer?.invalidate()
        timer = nil
        guard config.enabled else { return }
        let intervalSecs = TimeInterval(max(1, config.intervalMinutes) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: intervalSecs, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.onAdvanceRequested?("timer")
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func selectNextID(items: [WallpaperItem], currentID: String, shuffle: Bool) -> String? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 {
            return items[0].id
        }
        if shuffle {
            let candidates = items.filter { $0.id != currentID }
            return candidates.randomElement()?.id ?? items[0].id
        }
        guard let idx = items.firstIndex(where: { $0.id == currentID }) else {
            return items[0].id
        }
        let nextIdx = (idx + 1) % items.count
        return items[nextIdx].id
    }
}
