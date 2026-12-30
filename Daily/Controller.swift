import Foundation
import Darwin

/// One serial, non-realtime executor. The menu and HAL listeners enqueue events.
/// Each start uses a fresh renderer and a new broker generation.
final class Controller {
    let queue: DispatchQueue
    private let plane: ControlPlane
    private let renderer: Renderer
    private let legacy: Legacy
    private let ledger: Ledger
    private let loginItem: LoginItem
    private var storage: StateStore
    private var saved: Saved
    private var policy: DailyPolicy
    private var firstRequested = false
    private var firstExpires = 0.0
    private var sleeping = false
    private var closing = false
    private var snapshot = MenuState()
    private var pending: DispatchWorkItem?
    private var persist: DispatchWorkItem?
    private var ticket: UInt64 = 0
    private var issueCount = 0
    private var interruptions = [Double]()
    private var startupAt = 0.0
    private var lastLogin: UInt32 = 0
    private var checked: Link?
    private let lock: SessionLock
    var display: ((MenuState) -> Void)?
    var finished: (() -> Void)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var enrolled: Bool { ledger.value.approved && validStore }
    private var validStore: Bool
    private var independent: Bool {
        !legacy.canReturn || ledger.value.quitEQ == true ||
        (plane.base.directBaseline == true && ledger.value.eqReturn == nil)
    }

    init(queue: DispatchQueue, lock: SessionLock, plane: ControlPlane, renderer: Renderer,
         legacy: Legacy, ledger: Ledger, loginItem: LoginItem) {
        self.lock = lock
        self.queue = queue
        self.plane = plane
        self.renderer = renderer
        self.legacy = legacy
        self.ledger = ledger
        self.loginItem = loginItem
        storage = StateStore(directory: ledger.directory)
        let record = storage.load()
        let valid = record?.targetUID == plane.base.targetUID &&
                    record?.valid == true && ledger.value.approved
        validStore = valid
        saved = valid ? record! : Saved(schemaVersion: 1, targetUID: plane.base.targetUID,
                                       level: .safe, resumeIntent: false, strict: true)
        if saved.pending { saved.level.muted = true; saved.pending = false }
        if ledger.value.reverting { saved.resumeIntent = false }
        policy = DailyPolicy(wanted: saved.resumeIntent)
    }

    func begin() {
        queue.async { [self] in
            startupAt = now
            plane.hal.changed = { [weak self] event in self?.event(event) }
            renderer.interrupted = { [weak self] code in self?.interrupted(code) }
            do { snapshot.startup = try loginItem.enabled() }
            catch { snapshot.lastIssue = error.localizedDescription }
            evaluate()
        }
    }

    func post(_ event: AudioEvent) {
        queue.async { [weak self] in self?.event(event) }
    }
    func send(_ input: UserAction) {
        queue.async { [weak self] in self?.action(input) }
    }

    private func publish(_ stage: Stage? = nil, _ message: String? = nil) {
        if let stage { snapshot.stage = stage }
        if let message { snapshot.detail = message }
        snapshot.level = saved.level
        snapshot.active = policy.bound != nil && renderer.isRunning
        snapshot.first = !enrolled
        snapshot.bypass = !saved.strict
        snapshot.eqAvailable = legacy.canReturn
        snapshot.eqPaused = ledger.value.eq != nil
        snapshot.independent = independent
        snapshot.owns = ledger.value.ownsLegacy || ledger.value.helper || ledger.value.eq != nil
        snapshot.recover = ledger.value.reverting
        let back = ledger.value.eqReturn ?? plane.base.eqLevel
        snapshot.original = Int((back.scalar * 100).rounded())
        snapshot.originalMuted = back.muted
        snapshot.stats = renderer.stats
        snapshot.physicalFrames = policy.bound?.frames ?? 0
        snapshot.canResume = ![.inactive, .working].contains(snapshot.stage)
        display?(snapshot)
    }

    private func live() {
        let state: Stage = saved.level.muted ? .muted : (saved.level.scalar == 0 ? .zero : .live)
        let info = saved.strict ? "媒体与提示音 · 48 kHz · 立体声" :
            (saved.level.quiet ? "系统提示音已随媒体静音" : "系统提示音直达戴尔 · 独立音量")
        publish(state, info)
    }

    private func syncNotifications(_ link: Link) throws {
        try plane.notifications(direct: !saved.strict, link: link, level: saved.level)
        saved.lastAlert = plane.directSession == nil ? .virtual : .physical(plane.base.targetUID)
    }

    private func save(immediate: Bool) throws {
        persist?.cancel()
        persist = nil
        try storage.save(saved, at: now, offline: immediate)
        if storage.due != nil {
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.closing else { return }
                do { try self.storage.flush(at: self.now) }
                catch { self.lockDown("音量未能保存，请检查配置目录") }
            }
            persist = item
            queue.asyncAfter(deadline: .now() + .milliseconds(155), execute: item)
        }
    }

    private func schedule(_ at: Double?) {
        pending?.cancel()
        pending = nil
        ticket &+= 1
        guard let at else { return }
        let version = ticket
        let item = DispatchWorkItem { [weak self] in
            guard let self, version == self.ticket, !self.closing else { return }
            self.evaluate()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + max(0.025, at - now), execute: item)
    }

    private func stopOutput(silence: Bool = true) {
        if silence && ledger.value.ownsLegacy && plane.hal.login() != 0 &&
           plane.hal.inventory().dOut == virtualUID { try? plane.silence() }
        do { try plane.retractNotifications() }
        catch { snapshot.lastIssue = error.localizedDescription }
        renderer.stop()
    }

    private func lockDown(_ problem: String) {
        schedule(nil)
        checked = nil
        firstRequested = false
        policy.request(false)
        saved.resumeIntent = false
        stopOutput()
        if problem.contains("提示音未受控") { saved.strict = true }
        snapshot.lastIssue = problem
        if validStore { try? save(immediate: true) }
        publish(.error, problem)
    }

    private func event(_ event: AudioEvent) {
        guard !closing else { return }
        switch event {
        case .sleep:
            sleeping = true
            schedule(nil)
            checked = nil
            firstRequested = false
            if !enrolled { policy.request(false) }
            stopOutput()
            policy.detached()
            if enrolled { try? save(immediate: true) }
            publish(.inactive, "已暂停，等待唤醒")
            return
        case .restart, .wake, .session:
            sleeping = false
            checked = nil
            firstRequested = false
            if !enrolled { policy.request(false); snapshot.stage = .working }
            plane.hal.reset()
            stopOutput()
            policy.detached()
            if enrolled { try? save(immediate: true) }
        case .legacy:
            guard policy.wanted else { return }
            if now - startupAt < 15 && policy.bound != nil {
                stopOutput()
                policy.detached()
            }
        case .topology, .controls: break
        }
        evaluate()
    }

    private func interrupted(_ code: Int32) {
        guard !closing, policy.wanted else { return }
        snapshot.lastIssue = "转发已停止（\(code)）"
        let scene = plane.current()
        if policy.bound == scene.link && scene.routed && scene.available {
            let at = now
            interruptions.removeAll { at - $0 >= 12 }
            interruptions.append(at)
            if interruptions.count >= 4 {
                lockDown("播放组件反复停止，已暂停自动重试。请检查连接后恢复")
                return
            }
            policy.failed(at: now)
            stopOutput()
        }
        evaluate()
    }

    private func evaluate() {
        guard !closing && !sleeping else { return }
        schedule(nil)
        let h = plane.hal
        let login = h.login()
        if login != 0 && login != lastLogin {
            lastLogin = login
            startupAt = now
        }
        if login == 0 {
            checked = nil
            policy.detached()
            stopOutput(silence: false)
            firstRequested = false
            if !enrolled { policy.request(false) }
            publish(.inactive, "只在已绑定用户的前台登录会话运行")
            schedule(now + 3)
            return
        }
        guard policy.wanted else {
            if let link = checked {
                let s = plane.current()
                if s.link != link || !s.routed || s.controls != .safe || now >= firstExpires {
                    lockDown("检查已过期或设备发生变化，请重新进行静音检查")
                } else {
                    schedule(firstExpires)
                }
                return
            }
            if ledger.value.reverting {
                publish(.error, "上次切回尚未完成，请接回原戴尔后重试")
            } else if snapshot.stage == .working || snapshot.stage == .inactive {
                if !enrolled { publish(.available, "先验证静音连接，再由你开启声音") }
                else if ledger.value.ownsLegacy { publish(.held, "已停止转发，保留上次音量") }
                else { publish(.off, "未接管系统音频") }
            }
            return
        }
        if firstRequested && now > firstExpires {
            lockDown("首次启用已超时，请重新确认")
            return
        }
        let snap = h.inventory()
        let scene = plane.scene(snap, login: login)
        do {
            try h.updateListeners(snap, targetUID: plane.base.targetUID)
            issueCount = 0
        } catch {
            stopOutput()
            policy.detached()
            issueCount += 1
            if issueCount > 6 { lockDown(error.localizedDescription); return }
            publish(.working, "等待系统音频恢复")
            schedule(now + min(4.0, 0.25 * Double(1 << issueCount)))
            return
        }

        // A deliberate sOut change wins. In particular a manual switch
        // back to virtual must not be immediately undone by the next event.
        if let bound = policy.bound, scene.link == bound, scene.output == .virtual {
            if plane.directSession != nil && scene.alerts == .virtual {
                saved.strict = true
                saved.lastAlert = .virtual
                do { try plane.retractNotifications(); try save(immediate: true); live() }
                catch { lockDown(error.localizedDescription); return }
            } else if !scene.routed && scene.alerts != .unknown && scene.alerts != .quietBuiltin {
                saved.strict = true
                lockDown("提示音未受控，已保留手动选择。请检查后恢复")
                return
            }
        }
        switch policy.observe(scene, at: now) {
        case .keep:
            if let link = policy.bound, link == scene.link, scene.routed, renderer.isRunning,
               let controls = scene.controls, controls != saved.level {
                saved.level = controls
                do {
                    try syncNotifications(link)
                    try save(immediate: controls.quiet)
                    live()
                }
                catch { lockDown(error.localizedDescription) }
            }
        case .close:
            stopOutput()
            if enrolled {
                do { try save(immediate: true) }
                catch { lockDown(error.localizedDescription); return }
            }
            schedule(now + 0.05)
            publish(.working, "正在核对设备变化")
        case .bind(let link, let token):
            bind(link, token: token, expected: scene)
        case .wait(let reason, let at):
            if firstRequested && (reason == .display || reason == .user || reason == .failed) {
                lockDown("首次启用需要原戴尔在线，请重新确认")
                return
            }
            switch reason {
            case .user: publish(.inactive, "等待前台登录会话")
            case .display: publish(.waiting, "重新接入同一台戴尔后自动恢复")
            case .route: publish(.working, "等待 KVM 切换稳定")
            case .format: publish(.working, "等待原设备的双声道 48 kHz 输出")
            case .service: publish(.working, "等待虚拟声卡和系统音频")
            case .retry: publish(.working, "正在重新建立安全连接")
            case .failed:
                publish(.error, snapshot.lastIssue.isEmpty ? "设备未就绪，请检查连接后重试" : snapshot.lastIssue)
            default: publish(.working, "正在核对设备与路由")
            }
            schedule(at)
        case .relinquish:
            stopOutput()
            saved.resumeIntent = false
            firstRequested = false
            do { if enrolled { try save(immediate: true) } }
            catch { lockDown(error.localizedDescription); return }
            publish(.other, "保留你选择的设备，不自动抢回输出")
        }
    }

    private func bind(_ link: Link, token: UInt64, expected: Scene) {
        let first = firstRequested
        let goal = first ? Level(scalar: 0.05, muted: false) : saved.level
        var applying = false
        publish(.working, first ? "正在验证静音绑定和混音增益" : "正在静音恢复上次设置")
        do {
            try ensure(first || enrolled, "请先确认首次启用")
            try ensure(goal.valid && goal.scalar <= (first ? 0.15 : 1), "保存的音量无效")
            try ensure(plane.current() == expected, "输出在验证期间已改变")
            if !ledger.value.ownsLegacy && expected.output == .eqMac {
                let before = plane.hal.inventory()
                guard before.dOut == plane.base.eqUID, let level = before.unique(plane.base.eqUID)?.level else {
                    throw DailyFailure.reason("无法记录 eqMac 的音量")
                }
                try ledger.update { $0.eqReturn = level; $0.quitEQ = false }
            }
            if !ledger.value.ownsLegacy {
                let alerts = plane.hal.inventory().sOut
                saved.previousAlert = alerts == virtualUID ? .virtual :
                    (alerts == plane.base.targetUID ? .physical(alerts) : .other(alerts))
            }
            try legacy.claim(session: link.session)
            try plane.take(expected, link: link)
            if first && checked == nil {
                try renderer.initialCheck()
                let safe = plane.current()
                try ensure(policy.accepts(link, token: token, scene: safe) && safe.controls == .safe,
                           "静音检查后设备或音量发生变化")
                checked = link
                firstExpires = now + 300
                firstRequested = false
                policy.request(false)
                schedule(firstExpires)
                publish(.ready, "已绑定原戴尔，当前静音且增益为零")
                return
            } else if first {
                try ensure(checked == link && now < firstExpires, "请重新进行静音检查")
                firstRequested = false
                checked = nil
            }
            let ready = plane.current()
            try ensure(policy.accepts(link, token: token, scene: ready) && ready.controls == .safe,
                       "静音绑定已变化")
            try renderer.openSilent()
            let silent = plane.current()
            try ensure(policy.accepts(link, token: token, scene: silent) && silent.controls == .safe,
                       "启动期间设备已变化")
            applying = true
            try plane.apply(goal, to: link, replacing: .safe)
            let armed = plane.current()
            try ensure(policy.accepts(link, token: token, scene: armed) && armed.controls == goal,
                       "音量恢复期间设备已变化")
            // Allow late HAL initialization notifications to settle while the
            // gate is closed. Never unlock using the values of a new endpoint.
            usleep(120_000)
            try ensure(plane.current() == armed && renderer.isRunning, "放行前设备或音量已改变")
            try renderer.authorize(goal)
            // Keep controls disabled for the duration of the realtime guard.
            usleep(175_000)
            let final = plane.current()
            try ensure(renderer.isRunning && final.controls == goal &&
                       policy.established(link, token: token, scene: final, now: now),
                       "连接完成前设备已变化")
            saved.level = goal
            saved.resumeIntent = true
            try syncNotifications(link)
            try save(immediate: true)
            try ledger.update { $0.approved = true; $0.reverting = false }
            validStore = true
            snapshot.lastIssue = ""
            live()
        } catch {
            let failure = plane.current()
            let conflict = applying && failure.routed && failure.link == link && failure.controls != goal
            stopOutput()
            snapshot.lastIssue = error.localizedDescription
            if error.localizedDescription.contains("提示音未受控") {
                saved.strict = true
                lockDown(error.localizedDescription)
            } else if conflict {
                if !first, let new = failure.controls, new.quiet || new.scalar < goal.scalar {
                    saved.level.scalar = min(new.scalar,goal.scalar)
                    saved.level.muted = goal.muted || new.muted
                }
                lockDown("恢复时音量发生变化，转发已停止。请检查后重试")
            } else if first {
                lockDown(error.localizedDescription)
            } else {
                policy.failed(at: now)
                publish(.working, "静音等待设备稳定")
                schedule(now + 0.25)
            }
        }
    }


    private func action(_ input: UserAction) {
        guard !closing else { return }
        do {
            switch input {
            case .refresh:
                snapshot.startup = try loginItem.enabled()
                if policy.wanted || checked != nil { evaluate() }
                publish()
                return
            case .bypass(let enabled):
                if !enabled && enrolled {
                    saved.strict = true
                    try plane.retractNotifications()
                    saved.lastAlert = .virtual
                    try save(immediate: true)
                    if policy.bound != nil && renderer.isRunning { live() } else { publish() }
                    return
                }
                guard let link = policy.bound, renderer.isRunning, enrolled else { return }
                let scene = plane.current()
                guard scene.routed, scene.link == link, let level = scene.controls else {
                    evaluate()
                    return
                }
                saved.level = level
                saved.strict = !enabled
                try syncNotifications(link)
                try save(immediate: true)
                live()
            case .quitEQ:
                guard ledger.value.eq != nil && policy.bound != nil && renderer.isRunning else { return }
                try pause()
                try plane.prepareLegacy()
                try legacy.quitPaused()
                try ledger.update { $0.quitEQ = true }
                publish(.held, "eqMac 已退出。确认音箱音量后恢复 DellAudio")
            case .directReturn:
                try ensure(!legacy.canReturn && plane.hal.login() != 0, "请重新检查当前输出")
                try pause()
                try legacy.resumePaused()
                try plane.restoreDisplay()
                try legacy.resumeHelper()
                try ledger.update { $0.reverting = false; $0.returnOutput = nil; $0.returnAlerts = nil }
                plane.hal.reset()
                snapshot.lastIssue = ""
                publish(.other, "已交还输出，戴尔直出不受软件音量控制")
            case .startup(let enabled):
                if !enabled && (snapshot.owns || snapshot.recover || policy.wanted) {
                    if !independent { try rollback() } else { try pause() }
                }
                try loginItem.set(enabled)
                snapshot.startup = enabled
                publish()
                return
            case .firstUse, .audition, .resume:
                guard !renderer.isRunning && !ledger.value.reverting && !sleeping else { return }
                let s = plane.current()
                try ensure(s.login != 0 && s.available,
                           "请连接原戴尔，并先断开或手动切离其他输出")
                if case .audition = input {
                    try ensure(!enrolled && checked == s.link && now < firstExpires &&
                               s.routed && s.controls == .safe, "请重新进行静音检查")
                    firstRequested = true
                } else if case .firstUse = input {
                    try ensure(!enrolled, "已经完成首次启用")
                    checked = nil
                    firstRequested = true
                    firstExpires = now + 12
                } else {
                    try ensure(enrolled, "请先完成首次启用")
                }
                snapshot.lastIssue = ""
                issueCount = 0
                interruptions.removeAll()
                policy.request(true)
                evaluate()
            case .toggleMute, .level:
                guard let link = policy.bound, renderer.isRunning, enrolled else { return }
                let s = plane.current()
                guard s.link == link, s.routed, let prior = s.controls else {
                    evaluate()
                    return
                }
                var next = prior
                if case .level(let level) = input {
                    guard level.isFinite, (0...1).contains(level) else { return }
                    next.scalar = level
                } else {
                    next.muted.toggle()
                }
                try plane.apply(next, to: link, replacing: prior)
                saved.level = next
                try syncNotifications(link)
                try save(immediate: next.quiet)
                live()
            case .pause:
                try pause()
            case .rollback:
                try rollback()
            case .exit:
                if ledger.value.ownsLegacy || ledger.value.helper || ledger.value.eq != nil ||
                   ledger.value.reverting || policy.wanted {
                    if !independent { try rollback() }
                    else { try pause(); try legacy.resumePaused() }
                }
                closing = true
                plane.hal.reset()
                finished?()
            }
        } catch {
            switch input {
            case .startup, .refresh:
                snapshot.lastIssue = error.localizedDescription
                publish(snapshot.active ? snapshot.stage : .error, error.localizedDescription)
            default:
                if case .bypass = input { saved.strict = true }
                lockDown(error.localizedDescription)
            }
        }
    }

    private func pause() throws {
        checked = nil
        if policy.bound != nil, renderer.isRunning {
            let s = plane.current()
            if s.routed && s.link == policy.bound, let controls = s.controls { saved.level = controls }
        }
        schedule(nil)
        firstRequested = false
        policy.request(false)
        saved.resumeIntent = false
        stopOutput()
        if enrolled { try save(immediate: true) }
        if ledger.value.ownsLegacy && plane.hal.inventory().dOut == virtualUID { try plane.silence() }
        try plane.retractNotifications()
        publish(.held, "转发已停止，保留音量和静音设置")
    }

    private func rollback() throws {
        try ensure(plane.hal.login() != 0, "请回到原登录用户后再切换")
        try ensure(legacy.canReturn, "请先确认恢复戴尔直出，或手动选择其他输出")
        let original = plane.hal.inventory()
        // pause() retracts our own bypass before eqMac can reclaim both
        // defaults. Preserve ownership through that intermediate route.
        let direct = plane.directSession == plane.hal.login() && original.sOut == plane.base.targetUID
        try ledger.update {
            if !$0.reverting {
                $0.returnOutput = original.dOut == virtualUID
                $0.returnAlerts = original.sOut == virtualUID || direct
            }
            $0.reverting = true
        }
        try pause()
        publish(.working, "正在恢复原 eqMac 设置")
        let start = plane.hal.inventory()
        let ours = start.dOut == virtualUID || start.sOut == virtualUID
        if ours {
            try ensure(start.unique(plane.base.targetUID)?.eligible == true,
                       "接回原戴尔后再切回 eqMac。转发已停止")
        }
        do {
            if start.dOut == virtualUID && ledger.value.eq != nil { try plane.prepareLegacy() }
            try legacy.resumeEQ(openIfMissing: start.dOut == virtualUID)
            if start.dOut == virtualUID {
                for _ in 0..<80 {
                    if plane.hal.inventory().unique(plane.base.eqUID) != nil { break }
                    usleep(100_000)
                }
            }
            try plane.restoreLegacy(level: ledger.value.eqReturn,
                                    ownedMedia: ledger.value.returnOutput == true,
                                    ownedAlerts: ledger.value.returnAlerts == true)
        } catch {
            try? legacy.resumeHelper()
            throw error
        }
        try legacy.resumeHelper()
        let final = plane.hal.inventory()
        try ensure(final.dOut != virtualUID && final.sOut != virtualUID,
                   "请检查原输出，恢复尚未完成")
        if start.dOut == virtualUID {
            try ensure(final.dOut == plane.base.eqUID, "eqMac 未接回输出")
        }
        try ledger.update { $0.reverting = false; $0.returnOutput = nil; $0.returnAlerts = nil; $0.quitEQ = false }
        snapshot.lastIssue = ""
        plane.hal.reset()
        publish(final.dOut == plane.base.eqUID ? .off : .other,
                final.dOut == plane.base.eqUID ? "已恢复 eqMac 和旧登录服务" : "已恢复旧程序并保留手动输出")
    }

    // Logout is not a request to hand off audio. Keep the opt-in for the next
    // GUI login, flush the last verified level, and never strand a stopped app.
    func systemExit(completion: @escaping () -> Void) {
        queue.async { [self] in
            if !closing {
                closing = true
                schedule(nil)
                if let bound = policy.bound, renderer.isRunning {
                    let s = plane.current()
                    if s.link == bound && s.routed, let value = s.controls { saved.level = value }
                }
                stopOutput()
                if enrolled { try? save(immediate: true) }
                try? legacy.resumePaused()
                plane.hal.reset()
            }
            completion()
        }
    }
}
