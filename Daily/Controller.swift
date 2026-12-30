import Foundation
import Darwin

/// One serial, non-realtime executor. The menu and HAL listeners enqueue events.
/// Each start uses a fresh renderer and a new broker generation.
final class Controller {
    let queue: DispatchQueue
    private let plane: ControlPlane
    private let renderer: Renderer
    private let ledger: Ledger
    private let loginItem: LoginItem
    private var storage: StateStore
    private var saved: Saved
    private var policy: DailyPolicy
    private var selection = DisplaySelection()
    private var sleeping = false
    private var closing = false
    private var snapshot = MenuState()
    private var pending: DispatchWorkItem?
    private var persist: DispatchWorkItem?
    private var ticket: UInt64 = 0
    private var issueCount = 0
    private var interruptions = [Double]()
    private let lock: SessionLock
    var display: ((MenuState) -> Void)?
    var finished: (() -> Void)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var validStore: Bool
    private var chooseInitialAlerts: Bool
    private var alertCorrections = [Double]()
    private var alertFailures = 0
    init(queue: DispatchQueue, lock: SessionLock, plane: ControlPlane, renderer: Renderer,
         ledger: Ledger, loginItem: LoginItem) {
        self.lock = lock
        self.queue = queue
        self.plane = plane
        self.renderer = renderer
        self.ledger = ledger
        self.loginItem = loginItem
        storage = StateStore(directory: ledger.directory)
        let fresh = !ledger.value.approved && storage.isMissing
        chooseInitialAlerts = fresh
        let record = storage.load()
        let valid = record?.targetUID == plane.base.targetUID &&
                    record?.valid == true && ledger.value.approved
        validStore = valid
        saved = valid ? record! : Saved(schemaVersion: 1, targetUID: plane.base.targetUID,
                                       level: fresh ? ledger.initialLevel : .safe,
                                       resumeIntent: fresh, strict: true)
        if saved.pending { saved.level.muted = true; saved.pending = false }
        policy = DailyPolicy(wanted: saved.resumeIntent)
    }

    func begin() {
        queue.async { [self] in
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
        snapshot.automatic = ledger.automatic
        snapshot.active = policy.bound != nil && renderer.isRunning
        snapshot.first = !validStore && policy.wanted
        snapshot.bypass = !saved.strict &&
            (snapshot.alertsVirtual || (snapshot.alerts == .display && plane.directSession != nil))
        snapshot.stats = renderer.stats
        snapshot.physicalFrames = policy.bound?.frames ?? 0
        snapshot.canResume = ![.inactive, .working, .off].contains(snapshot.stage) &&
            (snapshot.active || snapshot.stage == .waiting || snapshot.stage == .other || snapshot.mediaReady)
        display?(snapshot)
    }

    private func live() {
        let state: Stage = saved.level.muted ? .muted : (saved.level.scalar == 0 ? .zero : .live)
        let info = saved.strict ? "媒体 · 48 kHz · 立体声" :
            (saved.level.quiet ? "系统提示音已随媒体静音" : "系统提示音直达戴尔 · 独立音量")
        publish(state, info)
    }

    private func updateRoutes(_ scene: Scene, snap: Inventory? = nil) {
        snapshot.usesVirtual = scene.routed || scene.alerts == .virtual
        snapshot.alerts = scene.alerts
        snapshot.alertName = scene.alertName
        let inv = snap ?? plane.hal.inventory()
        snapshot.alertUID = inv.sOut
        var items: [AlertDevice] = []
        var seen = Set<String>()
        for dev in inv.devices where dev.alive && dev.streams > 0 && !dev.uid.isEmpty && !seen.contains(dev.uid) {
            seen.insert(dev.uid)
            let kind: Destination
            let title: String
            if dev.uid == virtualUID {
                guard dev.isDriver else { continue }
                kind = .virtual
                title = "\(Build.targetName) (DellAudio)"
            } else if dev.uid == plane.base.targetUID {
                kind = .display
                title = dev.name.isEmpty ? Build.targetName : dev.name
            } else {
                kind = .foreign
                title = dev.name.isEmpty ? dev.uid : dev.name
            }
            items.append(AlertDevice(uid: dev.uid, name: title, kind: kind))
        }
        let rank: (Destination) -> Int = { kind in
            switch kind {
            case .virtual: return 0
            case .display: return 1
            default: return 2
            }
        }
        items.sort { lhs, rhs in
            let lr = rank(lhs.kind), rr = rank(rhs.kind)
            return lr != rr ? lr < rr : lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        snapshot.alertDevices = items
    }

    private func syncNotifications(_ link: Link) throws {
        guard !saved.strict else { return }
        try plane.notifications(link: link, level: saved.level)
        updateRoutes(plane.current())
    }

    // HAL cannot tell automatic fallback from a change in System Settings.
    // Only a DellAudio menu choice releases managed routing. Bound retries so
    // a disappearing endpoint or another audio manager can't spin the queue.
    private func recoverAlerts(_ scene: Scene, forwarding: Bool) throws {
        let at = now
        alertCorrections.removeAll { at - $0 >= 3 }
        try ensure(alertCorrections.count < 10, "系统提示音切换过快，请检查声音设置后重试")
        alertCorrections.append(at)
        if forwarding, let link = scene.link {
            try plane.notifications(link: link, level: saved.level)
        } else {
            try plane.parkManagedAlerts(session: scene.login)
        }
        updateRoutes(plane.current())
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
        if silence && plane.hal.login() != 0 &&
           plane.hal.inventory().dOut == virtualUID { try? plane.silence() }
        do { try plane.retractNotifications() }
        catch { snapshot.lastIssue = error.localizedDescription }
        if snapshot.bypass { updateRoutes(plane.current()) }
        renderer.stop()
    }

    private func lockDown(_ problem: String) {
        schedule(nil)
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
            stopOutput()
            policy.detached()
            if validStore { try? save(immediate: true) }
            publish(.inactive, "已暂停，等待唤醒")
            return
        case .restart, .wake, .session:
            sleeping = false
            plane.hal.reset()
            stopOutput()
            policy.detached()
            if validStore { try? save(immediate: true) }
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

    private func evaluate(explicit: Bool = false) {
        guard !closing && !sleeping else { return }
        schedule(nil)
        let h = plane.hal
        let login = h.login()
        if login == 0 {
            selection = DisplaySelection()
            policy.detached()
            stopOutput(silence: false)
            snapshot.alerts = .unknown
            snapshot.alertName = ""
            publish(.inactive, "只在已绑定用户的前台登录会话运行")
            schedule(now + 3)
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

        updateRoutes(scene, snap: snap)
        let canSwitch = ledger.automatic && scene.canTakeOver
        snapshot.mediaReady = scene.available || canSwitch
        let hint: String
        if scene.output == .display {
            hint = "戴尔正在直出，不受软件音量控制。请选择带 (DellAudio) 的输出。"
        } else if ledger.automatic && policy.wanted {
            hint = "请选择 \(Build.targetName) 或对应的 DellAudio 输出"
        } else {
            hint = "请在系统声音设置中选择 \(Build.targetName) (DellAudio) 作为输出"
        }
        guard policy.wanted else {
            if canSwitch { publish(.held, "戴尔正在直出，恢复转发后将切换到 DellAudio") }
            else if !scene.routed { publish(.off, hint) }
            else if !scene.available { publish(.off, "请连接原戴尔，并确认双声道 48 kHz 输出") }
            else if snapshot.stage == .error { publish() }
            else { publish(.held, "转发已暂停，可从菜单恢复") }
            return
        }
        // Retain the preference while the display is absent. A fallback may
        // arrive before, together with, or well after the detach notification.
        let forwarding = scene.available && policy.bound == scene.link && renderer.isRunning
        // A concurrent volume/mute change is reconciled by .keep below, not
        // counted as an external route change.
        let drifted = forwarding
            ? scene.controls == saved.level && (saved.level.quiet ? scene.alerts != .virtual : !scene.direct)
            : scene.alerts != .virtual
        if !saved.strict && scene.routed && drifted {
            do {
                try recoverAlerts(scene, forwarding: forwarding)
            } catch {
                policy.detached()
                stopOutput()
                alertFailures += 1
                if alertFailures >= 4 {
                    lockDown("无法收回系统提示音，已暂停转发。请检查系统声音设置后重试")
                } else {
                    publish(.working, "正在重试收回系统提示音")
                    schedule(now + 0.15 * Double(alertFailures))
                }
                return
            }
        }
        alertFailures = 0
        if ledger.automatic, let link = selection.observe(scene, explicit: explicit, at: now),
           ledger.installationComplete {
            // A rapid virtual → display → virtual transition must not reuse
            // the old renderer, or treat reset controls as the saved level.
            let wasBound = policy.bound != nil
            policy.detached()
            if wasBound {
                stopOutput(silence: false)
                do { try save(immediate: true) }
                catch { lockDown(error.localizedDescription); return }
            }
            do { try plane.takeOver(link) }
            catch { snapshot.lastIssue = error.localizedDescription }
            // Re-sample even if HAL rejected the write or another output won.
            evaluate()
            return
        }
        switch policy.observe(scene, at: now) {
        case .keep:
            if let link = policy.bound, link == scene.link, scene.routed, renderer.isRunning,
               let controls = scene.controls {
                guard controls != saved.level else { live(); return }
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
            if validStore {
                do { try save(immediate: true) }
                catch { lockDown(error.localizedDescription); return }
            }
            schedule(now + 0.05)
            publish(.working, "正在核对设备变化")
        case .bind(let link, let token):
            bind(link, token: token, expected: scene)
        case .wait(let reason, let at):
            switch reason {
            case .user: publish(.inactive, "等待前台登录会话")
            case .display:
                if validStore { publish(.waiting, "保持选中 DellAudio，原戴尔重连后自动恢复") }
                else { publish(.off, "请连接原戴尔显示器") }
            case .otherDevice:
                if ledger.automatic && selection.limited && scene.output == .display {
                    publish(.error, "输出切换过快，本次未接管。戴尔正在直出，请手动重试。")
                } else {
                    publish(validStore ? .other : .off, hint)
                }
            case .format: publish(.working, "等待原设备的双声道 48 kHz 输出")
            case .service: publish(.working, "等待虚拟声卡和系统音频")
            case .retry: publish(.working, "正在重新建立安全连接")
            case .failed:
                publish(.error, snapshot.lastIssue.isEmpty ? "设备未就绪，请检查连接后重试" : snapshot.lastIssue)
            default: publish(.working, "正在核对设备与路由")
            }
            schedule(at)
        }
    }

    private func bind(_ link: Link, token: UInt64, expected: Scene) {
        let goal = saved.level
        var applying = false
        publish(.working, "正在连接戴尔显示器")
        do {
            try ensure(goal.valid && (validStore || goal.scalar <= 0.05), "保存的音量无效")
            try plane.prepare(expected, link: link)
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
            try ensure(plane.current().sameMedia(as: armed) && renderer.isRunning, "放行前设备或音量已改变")
            try renderer.authorize(goal)
            // Keep controls disabled for the duration of the realtime guard.
            usleep(175_000)
            let final = plane.current()
            try ensure(renderer.isRunning && final.controls == goal &&
                       policy.established(link, token: token, scene: final, now: now),
                       "连接完成前设备已变化")
            saved.level = goal
            saved.resumeIntent = true
            if chooseInitialAlerts {
                // Don't adopt an independent output or override an existing
                // installation's saved choice. Only decide after binding.
                saved.strict = final.alerts != .display && final.alerts != .virtual
                chooseInitialAlerts = false
            }
            try syncNotifications(link)
            try save(immediate: true)
            try ledger.update { $0.approved = true }
            validStore = true
            snapshot.lastIssue = ""
            live()
        } catch {
            let failure = plane.current()
            let conflict = applying && failure.routed && failure.link == link && failure.controls != goal
            stopOutput()
            snapshot.lastIssue = error.localizedDescription
            // A detach in the middle of restoring direct alerts is still a
            // topology change. Keep managed intent for the next valid link.
            if failure.available && failure.link == link && error.localizedDescription.contains("提示音未受控") {
                saved.strict = true
                lockDown(error.localizedDescription)
            } else if conflict {
                if let new = failure.controls, new.quiet || new.scalar < goal.scalar {
                    saved.level.scalar = min(new.scalar,goal.scalar)
                    saved.level.muted = goal.muted || new.muted
                }
                lockDown("恢复时音量发生变化，转发已停止。请检查后重试")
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
                evaluate()
                publish()
                return
            case .bypass(let enabled):
                if !enabled && validStore {
                    if saved.strict {
                        // A macOS-selected physical output has no owned session.
                        // Don't let a stale menu click take over an independent device.
                        guard snapshot.alerts == .display, let link = policy.bound,
                              renderer.isRunning else { evaluate(); return }
                        do { try plane.retractNotifications(manual: link) }
                        catch {
                            updateRoutes(plane.current())
                            snapshot.lastIssue = "提示音切换失败，请检查系统声音设置"
                            publish(nil, snapshot.lastIssue)
                            return
                        }
                        evaluate()
                        return
                    }
                    saved.strict = true
                    try plane.retractNotifications()
                    updateRoutes(plane.current())
                    try save(immediate: true)
                    if policy.bound != nil && renderer.isRunning { live() } else { publish() }
                    return
                }
                guard let link = policy.bound, renderer.isRunning, validStore else { return }
                let scene = plane.current()
                guard scene.routed, scene.link == link, scene.alerts == .virtual, let level = scene.controls else {
                    evaluate()
                    return
                }
                saved.level = level
                saved.strict = !enabled
                try syncNotifications(link)
                try save(immediate: true)
                live()
            case .managedDirect(let enabled):
                guard !snapshot.unavailable, let link = policy.bound, renderer.isRunning, validStore else { return }
                let scene = plane.current()
                guard scene.routed, scene.link == link, let level = scene.controls else {
                    evaluate()
                    return
                }
                if enabled {
                    guard scene.alerts == .display || scene.alerts == .virtual else { return }
                    saved.level = level
                    saved.strict = false
                    try syncNotifications(link)
                } else {
                    saved.strict = true
                    try plane.releaseManagedDirect()
                }
                updateRoutes(plane.current())
                try save(immediate: true)
                live()
            case .selectAlertDevice(let uid):
                guard !snapshot.unavailable && ![.working, .inactive].contains(snapshot.stage) else { return }
                if uid == plane.base.targetUID {
                    if let link = policy.bound, renderer.isRunning, validStore {
                        let scene = plane.current()
                        if scene.routed, scene.link == link, let level = scene.controls {
                            if scene.alerts != .virtual && scene.alerts != .display {
                                try plane.selectAlertDevice(virtualUID)
                            }
                            saved.level = level
                            saved.strict = false
                            try syncNotifications(link)
                            try save(immediate: true)
                            live()
                            return
                        }
                    }
                    try plane.selectAlertDevice(uid)
                    chooseInitialAlerts = false
                    saved.strict = true
                    if validStore { try save(immediate: true) }
                    evaluate()
                    return
                }
                try plane.selectAlertDevice(uid)
                chooseInitialAlerts = false
                saved.strict = true
                updateRoutes(plane.current())
                if validStore { try save(immediate: true) }
                if policy.bound != nil && renderer.isRunning { live() } else { publish() }
            case .directReturn:
                try ensure(snapshot.usesVirtual && plane.hal.login() != 0, "请重新检查当前输出")
                try ledger.setAutomatic(false)
                let resume = policy.wanted
                try pause()
                try plane.restoreDisplay()
                // An explicit return to hardware is not a transient fallback.
                saved.strict = true
                chooseInitialAlerts = false
                if resume {
                    saved.resumeIntent = true
                    policy.request(true)
                }
                if validStore { try save(immediate: true) }
                snapshot.lastIssue = ""
                evaluate()
            case .automatic(let enabled):
                try ledger.setAutomatic(enabled)
                evaluate(explicit: enabled)
            case .startup(let enabled):
                if !enabled && validStore && (snapshot.usesVirtual || policy.wanted) { try pause() }
                try loginItem.set(enabled)
                snapshot.startup = enabled
                publish()
                return
            case .resume:
                guard !renderer.isRunning && !sleeping else { return }
                let s = plane.current()
                guard s.available || (ledger.automatic && s.canTakeOver) else { evaluate(); return }
                snapshot.lastIssue = ""
                issueCount = 0
                alertFailures = 0
                alertCorrections.removeAll()
                interruptions.removeAll()
                policy.request(true)
                evaluate(explicit: true)
            case .toggleMute, .level:
                guard let link = policy.bound, renderer.isRunning, validStore else { return }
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
            case .exit:
                if snapshot.usesVirtual || (validStore && policy.wanted) { try pause() }
                closing = true
                plane.hal.reset()
                finished?()
            }
        } catch {
            switch input {
            case .startup, .refresh, .automatic, .selectAlertDevice, .managedDirect:
                snapshot.lastIssue = error.localizedDescription
                publish(snapshot.active ? snapshot.stage : .error, error.localizedDescription)
            default:
                if case .bypass = input { saved.strict = true }
                lockDown(error.localizedDescription)
            }
        }
    }

    private func pause() throws {
        if policy.bound != nil, renderer.isRunning {
            let s = plane.current()
            if s.routed && s.link == policy.bound, let controls = s.controls { saved.level = controls }
        }
        schedule(nil)
        policy.request(false)
        saved.resumeIntent = false
        stopOutput()
        if validStore { try save(immediate: true) }
        if plane.hal.inventory().dOut == virtualUID { try plane.silence() }
        try plane.retractNotifications()
        evaluate()
    }

    // Logout is not a request to hand off audio. Keep the opt-in for the next
    // GUI login, flush the last verified level.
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
                if validStore { try? save(immediate: true) }
                plane.hal.reset()
            }
            completion()
        }
    }
}
