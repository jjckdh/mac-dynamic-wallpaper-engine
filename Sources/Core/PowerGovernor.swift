import AppKit
import CoreGraphics
import Foundation

struct GovernorEvaluation: Equatable {
    let state: PowerGovernorState
    let effectiveFPS: Int
    let reason: String
}

final class PowerGovernor {
    private var policy: PowerPolicy
    private let resourceMonitor: ResourceMonitor
    private var manualPaused = false
    private var screenLocked = false
    private var timer: Timer?
    private var currentEvaluation = GovernorEvaluation(
        state: .active,
        effectiveFPS: 30,
        reason: "正常工作负载"
    )
    private var currentOcclusionRatio: Double = 0.0

    var onPolicyChanged: ((GovernorEvaluation, Double) -> Void)?

    init(policy: PowerPolicy, resourceMonitor: ResourceMonitor) {
        self.policy = policy
        self.resourceMonitor = resourceMonitor
        self.currentEvaluation = GovernorEvaluation(
            state: .active,
            effectiveFPS: policy.targetFPS,
            reason: "渲染策略就绪"
        )
    }

    func updatePolicy(_ newPolicy: PowerPolicy) {
        policy = newPolicy
        reevaluate()
    }

    func setManualPaused(_ paused: Bool) {
        manualPaused = paused
        reevaluate()
    }

    func isManualPaused() -> Bool {
        manualPaused
    }

    func latestEvaluation() -> (evaluation: GovernorEvaluation, occlusionRatio: Double) {
        (currentEvaluation, currentOcclusionRatio)
    }

    func startMonitoring() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceEvent),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceEvent),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleScreenSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleScreenWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self,
            selector: #selector(handleScreenSleep),
            name: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        dnc.addObserver(
            self,
            selector: #selector(handleScreenWake),
            name: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.reevaluate()
        }
        reevaluate()
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func reevaluate() {
        let power = resourceMonitor.powerSourceStatus()
        let occlusion = measureMainScreenOcclusionRatio()
        currentOcclusionRatio = occlusion

        let next = PowerGovernor.evaluatePolicy(
            policy: policy,
            manualPaused: manualPaused,
            screenLocked: screenLocked,
            onBattery: power.onBattery,
            lowPowerMode: power.lowPowerMode,
            occlusionRatio: occlusion
        )

        if next != currentEvaluation {
            currentEvaluation = next
            onPolicyChanged?(next, occlusion)
        }
    }

    static func evaluatePolicy(
        policy: PowerPolicy,
        manualPaused: Bool,
        screenLocked: Bool,
        onBattery: Bool,
        lowPowerMode: Bool,
        occlusionRatio: Double
    ) -> GovernorEvaluation {
        if manualPaused {
            return GovernorEvaluation(
                state: .pausedManual,
                effectiveFPS: 0,
                reason: "用户手动暂停动态渲染（0% GPU）"
            )
        }
        if policy.pauseOnScreenLock && screenLocked {
            return GovernorEvaluation(
                state: .pausedLocked,
                effectiveFPS: 0,
                reason: "屏幕锁定/休眠自动释放渲染管线"
            )
        }
        if policy.pauseOnBattery && onBattery {
            return GovernorEvaluation(
                state: .pausedBattery,
                effectiveFPS: 0,
                reason: "电池供电模式下自动暂停以延长续航"
            )
        }
        if policy.pauseWhenOccluded && occlusionRatio >= policy.occlusionThreshold {
            let pct = Int((occlusionRatio * 100.0).rounded())
            return GovernorEvaluation(
                state: .pausedOccluded,
                effectiveFPS: 0,
                reason: "桌面已被前景全屏/最大化窗口遮挡（覆盖率 \(pct)%）"
            )
        }
        if policy.throttleOnLowPower && (lowPowerMode || onBattery) {
            let throttledFPS = min(policy.targetFPS, 15)
            let desc = lowPowerMode ? "系统低电量模式" : "电池供电"
            return GovernorEvaluation(
                state: .throttledBattery,
                effectiveFPS: throttledFPS,
                reason: "\(desc)，帧率自动限制为 \(throttledFPS) FPS"
            )
        }
        return GovernorEvaluation(
            state: .active,
            effectiveFPS: policy.targetFPS,
            reason: "桌面可见，按 \(policy.targetFPS) FPS（\(Int(policy.resolutionScale * 100))% 分辨率）运行"
        )
    }

    private func measureMainScreenOcclusionRatio() -> Double {
        guard let mainScreen = NSScreen.main ?? NSScreen.screens.first else {
            return 0.0
        }
        let screenFrame = mainScreen.frame
        let screenArea = screenFrame.width * screenFrame.height
        guard screenArea > 1.0 else { return 0.0 }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return 0.0
        }

        let visibleMainHeight = mainScreen.visibleFrame.height
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        var maxCoverage = 0.0

        for info in windowList {
            if let pid = info[kCGWindowOwnerPID as String] as? Int32, pid == ownPID {
                continue
            }
            if let layer = info[kCGWindowLayer as String] as? Int, layer != 0 {
                continue
            }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.85 {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if cgBounds.width < 200 || cgBounds.height < 200 {
                continue
            }
            // CGWindow bounds use top-left origin on primary display; convert to AppKit bottom-left
            let appKitRect = CGRect(
                x: cgBounds.origin.x,
                y: primaryScreenHeight - cgBounds.origin.y - cgBounds.height,
                width: cgBounds.width,
                height: cgBounds.height
            )
            let inter = appKitRect.intersection(screenFrame)
            if inter.isNull {
                continue
            }
            let ratio = (inter.width * inter.height) / screenArea
            if ratio > maxCoverage {
                maxCoverage = ratio
            }
            if inter.height >= visibleMainHeight * 0.94 && inter.width >= screenFrame.width * 0.94 {
                return min(1.0, max(maxCoverage, 0.95))
            }
        }
        return min(1.0, maxCoverage)
    }

    @objc private func handleWorkspaceEvent() {
        reevaluate()
    }

    @objc private func handleScreenSleep() {
        screenLocked = true
        reevaluate()
    }

    @objc private func handleScreenWake() {
        screenLocked = false
        reevaluate()
    }
}
