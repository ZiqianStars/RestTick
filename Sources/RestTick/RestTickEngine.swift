import AppKit
import RestTickCore
import SwiftUI

enum RestPhase: Equatable {
    case counting
    case resting(end: Date)
    case paused(until: Date)
}

enum EngineNote: Equatable {
    case locked
    case breakSkipped
    case breakCompleted
    case paused(minutes: Int)
    case pausedToday
    case resumed
}

/// 计时与调度中枢。
/// 计时以“累计清醒活跃时间”为准：键鼠空闲超阈值、锁屏、屏保时都不计时；
/// 但有媒体播放（其他进程持有防熄屏断言）时视为仍在使用电脑，空闲也不暂停计时。
/// 计时使用不含休眠的单调时钟（`mach_absolute_time`），因此休眠时长天然不计入用眼时长；
/// 休眠或长时间离开屏幕后从新一轮计时开始，避免带着睡前的累计在刚唤醒时就弹出休息遮罩。
@MainActor
final class RestTickEngine: ObservableObject {
    static let shared = RestTickEngine()

    private enum Keys {
        static let focus = "focusMinutes"
        static let breakTime = "breakMinutes"
    }

    /// 计时器的运行模式：暂停阶段只在恢复时刻唤醒一次。
    private enum TimerMode: Equatable {
        case running
        case paused(until: Date)
    }

    @Published var focusMinutes: Double = 45 {
        didSet {
            UserDefaults.standard.set(focusMinutes, forKey: Keys.focus)
            guard case .counting = phase else { return }
            recomputeRemaining()
            if remaining > prewarnLead { prewarned = false }
        }
    }

    @Published var breakMinutes: Double = 5 {
        didSet { UserDefaults.standard.set(breakMinutes, forKey: Keys.breakTime) }
    }

    @Published private(set) var phase: RestPhase = .counting
    @Published private(set) var remaining: TimeInterval = 45 * 60
    @Published private(set) var isIdle = false
    @Published private(set) var mediaActive = false
    @Published private(set) var note: EngineNote?
    @Published private(set) var completedBreaks = 0
    @Published private(set) var skippedBreaks = 0

    let prewarnLead: TimeInterval = 45
    let idleThreshold: TimeInterval = 90

    private var accumulated: TimeInterval = 0
    private var prewarned = false
    private var pausedForToday = false
    private var timer: Timer?
    private var scheduledMode: TimerMode?
    private var activityToken: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var languageObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var screensaverActive = false
    private var screenLocked = false
    private var lastSessionCheck = 0.0
    private var lastMediaCheck = 0.0
    private var started = false
    private let overlay = OverlayController()
    private let toast = PrewarnToastController()

    private var lastAwake = 0.0
    private var lastContinuous = 0.0
    private var wasIdle = false
    /// 锁屏/屏保开始的时刻（continuous 时钟，含休眠），用于判断这次离开了屏幕多久。
    private var awaySinceContinuous: Double?

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.focus) != nil {
            focusMinutes = defaults.double(forKey: Keys.focus)
        }
        if defaults.object(forKey: Keys.breakTime) != nil {
            breakMinutes = defaults.double(forKey: Keys.breakTime)
        }
        remaining = max(60, focusMinutes * 60)
    }

    // MARK: - 派生状态

    var focusSeconds: TimeInterval { max(60, focusMinutes * 60) }
    var breakSeconds: TimeInterval { max(10, breakMinutes * 60) }
    var isResting: Bool { if case .resting = phase { return true }; return false }
    var isPaused: Bool { if case .paused = phase { return true }; return false }

    var clockText: String {
        if case .paused = phase { return "--:--" }
        return RestTickRules.clockText(seconds: remaining)
    }

    var progress: Double {
        switch phase {
        case .resting(let end):
            let elapsed = breakSeconds - max(0, end.timeIntervalSinceNow)
            return RestTickRules.fraction(elapsed: elapsed, total: breakSeconds)
        case .counting, .paused:
            return RestTickRules.fraction(elapsed: accumulated, total: focusSeconds)
        }
    }

    var statusText: String {
        switch phase {
        case .counting:
            if isIdle { return L10n.t("已离开电脑，计时自动暂停") }
            if remaining <= prewarnLead && remaining > 0 { return L10n.t("即将开始休息，请保存手头工作") }
            if mediaActive { return L10n.t("检测到媒体播放，继续计时") }
            return L10n.t("距离休息还有 %@", clockText)
        case .resting:
            return L10n.t("休息中，看看远处放松一下")
        case .paused(let until):
            if pausedForToday { return L10n.t("今天不再提醒") }
            let time = DateFormatter.localizedString(from: until, dateStyle: .none, timeStyle: .short)
            return L10n.t("已暂停，将于 %@ 恢复", time)
        }
    }

    var statusBadge: String {
        switch phase {
        case .resting: return L10n.t("休息中")
        case .paused: return L10n.t("已暂停")
        case .counting:
            if isIdle { return L10n.t("空闲") }
            return L10n.t("计时中")
        }
    }

    var menuBarText: String {
        switch phase {
        case .resting:
            return clockText
        case .paused:
            return L10n.t("暂停")
        case .counting:
            if isIdle { return L10n.t("空闲") }
            return "\(Int(ceil(remaining / 60)))m"
        }
    }

    var noteText: String? {
        switch note {
        case .locked: return L10n.t("屏幕已锁定，计时暂停")
        case .breakSkipped: return L10n.t("本次休息已跳过")
        case .breakCompleted: return L10n.t("休息完成，继续加油")
        case .paused(let minutes): return L10n.t("已暂停 %d 分钟", minutes)
        case .pausedToday: return L10n.t("今天不再提醒")
        case .resumed: return L10n.t("已恢复计时")
        case nil: return nil
        }
    }

    var menuBarSymbol: String {
        switch phase {
        case .resting: return "cup.and.saucer.fill"
        case .paused: return "pause.circle"
        case .counting:
            if isIdle { return "leaf" }
            return "timer"
        }
    }

    // MARK: - 生命周期

    func start() {
        guard !started else { return }
        started = true
        Log.engine.notice("开始计时：专注 \(Int(self.focusMinutes)) 分钟，休息 \(Int(self.breakMinutes)) 分钟")

        // 阻止 App Nap 合并计时器，同时允许系统正常休眠。
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "RestTick 连续使用计时"
        )

        lastAwake = MonotonicClock.awakeNow()
        lastContinuous = MonotonicClock.continuousNow()

        languageObserver = NotificationCenter.default.addObserver(
            forName: .restTickLanguageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }

        // 打开菜单或从休眠回到前台时再核对一次离开时长，作为定时器之外的兜底。
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWake() }
        }

        registerSystemObservers()
        configureTimer()
        tick()

        // 稍后在空闲时预生成/解码第一张护眼图，避免第一次休息时临时处理。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            WallpaperStore.shared.prewarm()
        }
    }

    func shutdown() {
        Log.engine.notice("停止计时")
        timer?.invalidate()
        timer = nil
        scheduledMode = nil
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()
        for observer in observers {
            workspaceCenter.removeObserver(observer)
            distributedCenter.removeObserver(observer)
        }
        observers.removeAll()
        if let languageObserver {
            NotificationCenter.default.removeObserver(languageObserver)
            self.languageObserver = nil
        }
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        overlay.dismissImmediately()
        toast.dismissImmediately()
    }

    private func registerSystemObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()

        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in wakeNames {
            let observer = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleWake() }
            }
            observers.append(observer)
        }

        // 显示器休眠但系统仍醒（不锁屏）时同样算离开屏幕，记录起点供唤醒后判断。
        let screensSleep = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.markAway() }
        }
        observers.append(screensSleep)

        let lockObserver = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.markAway()
                self.note = .locked
            }
        }
        observers.append(lockObserver)

        let unlockObserver = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.note == .locked { self.note = nil }
                self.handleWake()
            }
        }
        observers.append(unlockObserver)

        let screensaverStart = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screensaver.didstart"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.markAway()
                self.screensaverActive = true
            }
        }
        observers.append(screensaverStart)

        let screensaverStop = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screensaver.didstop"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.screensaverActive = false
                self.handleWake()
            }
        }
        observers.append(screensaverStop)
    }

    // MARK: - 主循环

    private func tick() {
        let nowAwake = MonotonicClock.awakeNow()
        let nowContinuous = MonotonicClock.continuousNow()
        let awakeDelta = max(0, nowAwake - lastAwake)
        let continuousDelta = max(0, nowContinuous - lastContinuous)

        lastAwake = nowAwake
        lastContinuous = nowContinuous

        // 休眠期间 awake 时钟停走、continuous 时钟继续走：这一 tick 的增量差就是睡眠时长。
        // 睡眠时长既不能计入用眼时长，也不能让上一轮的累计跨过睡眠继续生效。
        if RestTickRules.didSleep(awakeDelta: awakeDelta, continuousDelta: continuousDelta) {
            Log.engine.notice("检测到系统休眠 \(Int(continuousDelta)) 秒，重新开始本轮计时")
            returnFromAway(systemSlept: true, awaySeconds: continuousDelta)
            return
        }

        refreshSystemState(now: nowAwake)

        switch phase {
        case .counting:
            let systemIdle = ActivityMonitor.idleSeconds >= idleThreshold
            let idle = RestTickRules.isIdle(
                systemIdle: systemIdle,
                mediaActive: mediaActive,
                screenLocked: screenLocked,
                screensaverActive: screensaverActive
            )
            setIdle(idle)
            if idle {
                wasIdle = true
            } else if wasIdle {
                // 用户回到电脑前：若此时已进入预告窗口，重新给一次预告。
                wasIdle = false
                if remaining > 0, remaining <= prewarnLead { prewarned = false }
            }
            if !idle {
                accumulated = RestTickRules.accumulate(
                    accumulated,
                    awakeDelta: awakeDelta,
                    focusSeconds: focusSeconds
                )
            }
            updateRemaining(max(0, focusSeconds - accumulated))
            if remaining <= prewarnLead { prewarnIfNeeded() }
            // 结束判定直接用累计时长，不依赖倒计时显示值的刷新阈值。
            if accumulated >= focusSeconds { beginBreak() }

        case .resting(let end):
            setIdle(false)
            updateRemaining(max(0, end.timeIntervalSinceNow))
            // 结束判定用墙钟截止时刻，避免显示值刷新阈值影响收尾。
            if Date() >= end { finishBreak(skipped: false) }

        case .paused(let until):
            setIdle(false)
            updateRemaining(max(0, until.timeIntervalSinceNow))
            if RestTickRules.pauseHasExpired(now: Date(), until: until) { resumeFromPause() }
        }
    }

    /// 锁屏与媒体断言不需要每秒查询：锁屏每 2 秒、媒体每 5 秒检查一次，其余 tick 复用结果。
    /// 锁屏状态的变化同时作为“离开/返回”的兜底信号，通知偶尔缺失时也能校准。
    private func refreshSystemState(now: Double) {
        if now - lastSessionCheck >= 2 {
            lastSessionCheck = now
            let locked = ActivityMonitor.screenIsLocked
            if locked != screenLocked {
                screenLocked = locked
                if locked {
                    markAway()
                } else {
                    handleWake()
                }
            }
        }
        if now - lastMediaCheck >= 5 {
            lastMediaCheck = now
            let active = ActivityMonitor.hasDisplaySleepAssertion()
            if mediaActive != active { mediaActive = active }
        }
    }

    private func setIdle(_ value: Bool) {
        if isIdle != value { isIdle = value }
    }

    private func updateRemaining(_ value: TimeInterval) {
        let next = RestTickRules.refreshedRemaining(current: remaining, target: value)
        if remaining != next { remaining = next }
    }

    /// 休眠唤醒、解锁、会话恢复的统一入口：先算出离开时长与是否休眠，再决定重开还是继续这一轮。
    private func handleWake() {
        let nowAwake = MonotonicClock.awakeNow()
        let nowContinuous = MonotonicClock.continuousNow()
        let awakeDelta = max(0, nowAwake - lastAwake)
        let continuousDelta = max(0, nowContinuous - lastContinuous)

        lastAwake = nowAwake
        lastContinuous = nowContinuous

        // continuous 与 awake 的增量差就是这段时间里的系统休眠时长。
        let slept = RestTickRules.didSleep(awakeDelta: awakeDelta, continuousDelta: continuousDelta)
        let away = consumeAwayInterval()
        if slept {
            Log.engine.notice("唤醒时检测到休眠 \(Int(continuousDelta)) 秒")
        }
        returnFromAway(systemSlept: slept, awaySeconds: max(continuousDelta, away))
    }

    /// 记录离开屏幕的起点（锁屏 / 屏保开始时调用），重复通知不覆盖最早的时刻。
    private func markAway() {
        if awaySinceContinuous == nil {
            awaySinceContinuous = MonotonicClock.continuousNow()
        }
    }

    /// 取出并清空离开起点，返回这次离开屏幕的时长；没有记录时返回 0。
    private func consumeAwayInterval() -> TimeInterval {
        guard let since = awaySinceContinuous else { return 0 }
        awaySinceContinuous = nil
        return max(0, MonotonicClock.continuousNow() - since)
    }

    /// 回到电脑前的处理：
    /// - 系统休眠过：休眠不算用眼时长，从新一轮计时开始；
    /// - 仅锁屏/屏保：离开时长够一次休息才算已经休息过并重开，不够则保留进度继续倒计时；
    /// - 休息中：离开屏幕本身就算休息过了，直接收尾；暂停则按到期时间判断是否恢复。
    private func returnFromAway(systemSlept: Bool, awaySeconds: TimeInterval) {
        switch phase {
        case .counting:
            guard RestTickRules.shouldRestartRoundAfterAway(
                systemSlept: systemSlept,
                awaySeconds: awaySeconds,
                breakSeconds: breakSeconds
            ) else {
                // 离开时间不够一次休息：保留进度，但允许重新预告，避免回来后错过提醒。
                if remaining > 0, remaining <= prewarnLead { prewarned = false }
                return
            }
            Log.engine.notice("离开 \(Int(awaySeconds)) 秒后重新开始本轮计时")
            toast.dismiss()
            accumulated = 0
            prewarned = false
            wasIdle = false
            isIdle = false
            note = nil
            remaining = focusSeconds
            lastAwake = MonotonicClock.awakeNow()
            lastContinuous = MonotonicClock.continuousNow()

        case .resting(let end):
            if systemSlept || Date() >= end {
                finishBreak(skipped: false)
            }

        case .paused(let until):
            if RestTickRules.pauseHasExpired(now: Date(), until: until) {
                resumeFromPause()
            }
        }
    }

    private func prewarnIfNeeded() {
        guard !prewarned, remaining > 0 else { return }
        prewarned = true
        guard !ActivityMonitor.screenIsLocked, !screensaverActive else { return }
        toast.show(seconds: Int(ceil(remaining)))
    }

    // MARK: - 计时器

    /// 按状态切换计时器频率：计时/休息每秒一次；暂停时每 5 秒检查一次是否到期。
    /// 暂停不依赖一次性 Timer：系统休眠、RunLoop 模式切换或定时器被合并时，
    /// 单次唤醒可能丢失，重复检查可以兜底。
    private func configureTimer() {
        let mode: TimerMode
        switch phase {
        case .counting, .resting: mode = .running
        case .paused(let until): mode = .paused(until: until)
        }
        guard mode != scheduledMode || timer?.isValid != true else { return }

        timer?.invalidate()
        timer = nil
        scheduledMode = mode

        let timer: Timer
        switch mode {
        case .running:
            timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        case .paused:
            timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - 休息流程

    private func beginBreak() {
        Log.engine.notice("开始休息：\(Int(self.breakSeconds)) 秒")
        note = nil
        accumulated = focusSeconds
        phase = .resting(end: Date().addingTimeInterval(breakSeconds))
        remaining = breakSeconds
        isIdle = false
        toast.dismiss()
        configureTimer()
        overlay.show(engine: self)
        // 图库扫描在后台完成，遮罩先弹出；扫描结束后再让轮换使用最新图片。
        WallpaperStore.shared.reload { [weak self] in
            self?.overlay.wallpapersDidUpdate()
        }
    }

    private func finishBreak(skipped: Bool) {
        Log.engine.notice("休息结束：skipped=\(skipped)")
        overlay.dismiss()
        if skipped {
            skippedBreaks += 1
            note = .breakSkipped
        } else {
            completedBreaks += 1
            note = .breakCompleted
        }
        accumulated = 0
        prewarned = false
        pausedForToday = false
        phase = .counting
        remaining = focusSeconds
        lastAwake = MonotonicClock.awakeNow()
        lastContinuous = MonotonicClock.continuousNow()
        configureTimer()
    }

    // MARK: - 用户操作

    func startBreakNow() {
        beginBreak()
    }

    func skipBreak() {
        guard case .resting = phase else { return }
        finishBreak(skipped: true)
    }

    func pause(minutes: Int) {
        Log.engine.notice("暂停 \(minutes) 分钟")
        overlay.dismiss()
        toast.dismiss()
        // 休息中暂停：恢复后应重新开始一个完整的计时周期，而不是立刻再弹遮罩。
        accumulated = RestTickRules.accumulatedAfterPausing(
            isResting: isResting,
            accumulated: accumulated
        )
        pausedForToday = false
        let until = Date().addingTimeInterval(Double(minutes) * 60)
        phase = .paused(until: until)
        remaining = max(0, until.timeIntervalSinceNow)
        prewarned = false
        note = .paused(minutes: minutes)
        configureTimer()
    }

    func pauseToday() {
        Log.engine.notice("今天不再提醒")
        overlay.dismiss()
        toast.dismiss()
        accumulated = RestTickRules.accumulatedAfterPausing(
            isResting: isResting,
            accumulated: accumulated
        )
        pausedForToday = true
        let tomorrow = RestTickRules.tomorrowStart(from: Date())
        phase = .paused(until: tomorrow)
        remaining = max(0, tomorrow.timeIntervalSinceNow)
        prewarned = false
        note = .pausedToday
        configureTimer()
    }

    func resumeNow() {
        guard isPaused else { return }
        resumeFromPause()
    }

    private func resumeFromPause() {
        Log.engine.notice("恢复计时")
        accumulated = RestTickRules.accumulatedAfterResuming(
            accumulated,
            focusSeconds: focusSeconds
        )
        pausedForToday = false
        phase = .counting
        prewarned = false
        note = .resumed
        isIdle = false
        remaining = max(0, focusSeconds - accumulated)
        // 暂停期间计时器是停的，恢复时重置基准，避免把暂停时长算进使用时间。
        lastAwake = MonotonicClock.awakeNow()
        lastContinuous = MonotonicClock.continuousNow()
        configureTimer()
    }

    func restart() {
        Log.engine.notice("重新计时")
        overlay.dismiss()
        toast.dismiss()
        accumulated = 0
        prewarned = false
        pausedForToday = false
        phase = .counting
        remaining = focusSeconds
        note = nil
        isIdle = false
        lastAwake = MonotonicClock.awakeNow()
        lastContinuous = MonotonicClock.continuousNow()
        configureTimer()
    }

    private func recomputeRemaining() {
        remaining = max(0, focusSeconds - accumulated)
    }
}
