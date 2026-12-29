import Foundation

enum SystemAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        let null = Value.null
        func num(_ d: Double) -> Value { .num(d) }

        // MARK: System
        b.add("system", "info()", .systemInfo, "Device name, model, OS versions, battery, screen size and network state.") { vm, _ in
            guard case .map(let m) = try vm.device("info") else { return null }
            m["name"] = .str(vm.kernel.settings.str("system.name")); m["version"] = .str(GridKernel.version); m["uptime"] = num(GridFS.now() - vm.kernel.bootTime)
            m["instance"] = .str(vm.kernel.instanceName); m["safeMode"] = .bool(vm.kernel.safeMode)
            m["runner"] = .str(vm.proc.runner.rawValue); m["appId"] = .str(vm.proc.appID)
            return .map(m)
        }
        b.add("system", "memory()", .systemInfo, "Memory of this Grid OS instance in bytes: `{limit, used}`. Counts the data Mellorix programs hold, not web pages.") { vm, _ in
            Value(["limit": JSON(vm.kernel.limits.memory << 20), "used": JSON(vm.kernel.memoryUsed)])
        }
        b.add("system", "args()", .systemInfo, "What the program was started with.") { vm, _ in Value(vm.proc.args) }
        b.add("system", "log(message)", .systemInfo, "Writes to the system log.") { vm, a in vm.kernel.log("normal", vm.proc, a[0].display()); return null }
        b.add("system", "on(event, action)", .systemInfo, "Runs a function on `foreground`, `background`, `settings`, `files`, `apps`, `notifications`, `home`, `front`, `processes`, `permissions`, `open` or `back`. For `back`, return true to stop the screen from closing.") { vm, a in vm.proc.listen(try a.str(0), try a.fn(1)); return null }
        b.add("system", "after(ms, action)", .systemInfo, "Runs a function once, later. Returns an ID for cancel.") { vm, a in num(Double(vm.proc.addTimer(try a.num(0), repeats: false, try a.fn(1)))) }
        b.add("system", "every(ms, action)", .systemInfo, "Runs a function repeatedly. Returns an ID for cancel.") { vm, a in num(Double(vm.proc.addTimer(try a.num(0), repeats: true, try a.fn(1)))) }
        b.add("system", "cancel(id)", .systemInfo, "Stops a timer.") { vm, a in if !a[0].isNull { vm.proc.cancelTimer(try a.int(0)) }; return null }
        b.add("system", "sleep(ms)", .systemInfo, "Pauses the program.") { vm, a in
            let end = Date(timeIntervalSinceNow: max(0, min(3_600_000, try a.num(0))) / 1000)
            while Date() < end { if vm.isStopped { throw MLXError.killed }; Thread.sleep(forTimeInterval: min(0.05, max(0, end.timeIntervalSinceNow))) }
            return null
        }
        b.add("system", "exit()", .systemInfo, "Ends the program.") { vm, _ in vm.stop(); throw MLXError.killed }
        b.add("system", "haptic(style?)", .systemInfo, "A tap: `light`, `medium`, `heavy`, `success`, `warning`, `error` or `select`.") { vm, a in vm.kernel.settings.bool("sound.haptics") ? try vm.device("haptic", ["style": .str(try a.optStr(0) ?? "light")]) : null }
        b.add("system", "sound(name?)", .systemInfo, "A short sound: `tap`, `alert`, `success`, `lock` or `camera`.") { vm, a in try vm.device("sound", ["name": .str(try a.optStr(0) ?? "tap")]) }
        b.add("system", "speak(text)", .systemInfo, "Reads text aloud.") { vm, a in try vm.device("speak", ["text": .str(try a.str(0))]) }
        b.add("system", "access()", .systemInfo, "The full table of what each kind of program may do.") { _, _ in
            Value(.arr(Capability.allCases.map { c in
                var o: [String: JSON] = ["capability": .str(c.rawValue), "title": .str(c.title), "risk": JSON(c.risk.rawValue), "warning": .str(c.warning)]
                for r in Runner.allCases { o[r.rawValue] = .str(c.access(r).rawValue) }
                return .obj(o)
            }))
        }
        b.add("system", "copy(text)", .systemClipboard, "Puts text on the clipboard.") { vm, a in try vm.device("clipboard.set", ["text": .str(try a.str(0))]) }
        b.add("system", "paste()", .systemClipboard, "Text on the clipboard, or null.") { vm, _ in try vm.device("clipboard.get") }
        b.add("system", "lock()", .systemPower, "Shows the Lock Screen.") { vm, _ in vm.kernel.lockScreen(); return null }
        b.add("system", "restart()", .systemPower, "Closes everything and starts Grid OS again.") { vm, _ in let k = vm.kernel; DispatchQueue.global().async { k.restart() }; return null }
        b.add("system", "erase(passcode?)", .systemAdmin, "Deletes all apps, files and settings. Needs the passcode if there is one.") { vm, a in
            guard try vm.kernel.checkPasscode(try a.optStr(0) ?? "") else { throw MLXError("The passcode is wrong", kind: "PasscodeError") }
            let k = vm.kernel
            DispatchQueue.global().async { try? k.erase() }
            return null
        }
        b.add("system", "hasPasscode()", .systemAdmin, "Whether a passcode is set.") { vm, _ in .bool(vm.kernel.hasPasscode) }
        b.add("system", "setPasscode(old, new)", .systemAdmin, "Changes the passcode. An empty new one removes it.") { vm, a in try vm.kernel.setPasscode(old: try a.str(0), new: try a.str(1)); return null }
        b.add("system", "logs()", .systemAdmin, "Recent log entries, newest first.") { vm, _ in Value(.arr(vm.kernel.logList())) }
        b.add("system", "audit()", .systemAdmin, "Which apps used sensitive APIs, newest first.") { vm, _ in Value(.arr(vm.kernel.auditLog())) }
        b.add("system", "storage()", .systemAdmin, "Disk size, space used, and a breakdown.") { vm, _ in
            let fs = vm.kernel.fs
            return Value(["quota": JSON(fs.quota), "used": JSON(fs.used), "parts": .arr([("System", "/System"), ("Apps", "/Apps"), ("App data", "/Data"), ("Photos", "/Home/Photos"), ("Trash", "/Home/.Trash"), ("Temporary", "/tmp")].map { ["name": .str($0.0), "size": JSON(fs.stat($0.1)?.size ?? 0)] })])
        }
        b.add("system", "clearTemp()", .systemAdmin, "Deletes temporary files.") { vm, _ in for i in try vm.kernel.fs.list("/tmp") where !i.name.hasPrefix("script-") { try vm.kernel.fs.remove(i.path) }; return null }
        b.add("system", "start(program)", .systemKernel, "Starts a kernel program.") { vm, a in try vm.kernel.startKernelProgram(try a.str(0)); return null }
        b.add("system", "unlock(passcode)", .systemKernel, "Unlocks the device. Returns `{ok, wait}`.") { vm, a in Value(["ok": .bool(try vm.kernel.unlock(try a.str(0))), "wait": JSON(vm.kernel.lockoutSeconds)]) }
        b.add("system", "lockState()", .systemKernel, "Whether the device is locked and has a passcode.") { vm, _ in Value(["locked": .bool(vm.kernel.locked), "passcode": .bool(vm.kernel.hasPasscode), "wait": JSON(vm.kernel.lockoutSeconds)]) }
        b.add("system", "closePanel()", .systemKernel, "Hides the notification and control panel.") { vm, _ in try vm.device("panel.close") }

        // MARK: Settings
        b.add("settings", "get(key)", .settingsRead, "The value of a setting.") { vm, a in
            let k = try a.str(0)
            guard SettingsStore.byKey[k] != nil else { throw MLXError("There is no setting called '\(k)'", kind: "SettingsError") }
            return Value(vm.kernel.settings[k])
        }
        b.add("settings", "all()", .settingsRead, "Every setting and its value.") { vm, _ in Value(.obj(vm.kernel.settings.all)) }
        b.add("settings", "set(key, value)", .settingsWrite, "Changes a setting. Protected settings need `settings.admin`.") { vm, a in try vm.kernel.settings.set(try a.str(0), try a[1].json(), protected: vm.proc.canUse(.settingsAdmin)); return null }
        b.add("settings", "schema()", .settingsRead, "Describes every setting: section, title, kind, limits and options.") { vm, _ in
            Value(["sections": .arr(SettingsStore.sections.map { ["id": .str($0.0), "title": .str($0.1), "symbol": .str($0.2), "color": .str($0.3)] }),
                   "settings": .arr(SettingsStore.schema.map { s in var o = s.json.object!; o["managed"] = .bool(vm.kernel.settings.forced[s.key] != nil); return .obj(o) })])
        }
        b.add("settings", "reset()", .settingsAdmin, "Puts every setting back to its default.") { vm, _ in try vm.kernel.settings.reset(); return null }
        b.add("settings", "permissions(app)", .settingsAdmin, "What an app may use and what was decided.") { vm, a in Value(.arr(vm.kernel.permissionsFor(try a.str(0)))) }
        b.add("settings", "setPermission(app, capability, allowed)", .settingsAdmin, "Changes a decision. Null means ask again.") { vm, a in try vm.kernel.setPermission(try a.str(0), try a.str(1), a[2].isNull ? nil : a[2].truthy); return null }

        // MARK: Home Screen
        b.add("home", "badge(count)", .homeOwn, "Sets the number on this app's icon. 0 removes it.") { vm, a in let n = try a.int(0); try vm.kernel.setHomeValue("badge:" + vm.proc.appID, n > 0 ? JSON(n) : .null); return null }
        b.add("home", "widget(title, value, symbol?)", .homeOwn, "Shows a widget for this app on the Home Screen. A null title removes it.") { vm, a in
            try vm.kernel.setHomeValue("widget:" + vm.proc.appID, a[0].isNull ? .null : ["title": .str(try a.str(0)), "value": .str(a[1].display()), "symbol": .str(try a.optStr(2) ?? "")])
            return null
        }
        b.add("home", "get(key)", .homeLayout, "Reads saved layout data.") { vm, a in Value(vm.kernel.homeValue(try a.str(0))) }
        b.add("home", "set(key, value)", .homeLayout, "Saves layout data.") { vm, a in try vm.kernel.setHomeValue(try a.str(0), try a[1].json()); return null }
        b.add("home", "badges()", .homeLayout, "Every app's badge.") { vm, _ in Value(.obj(vm.kernel.homeValues(prefix: "badge:"))) }
        b.add("home", "widgets()", .homeLayout, "Every app's widget.") { vm, _ in Value(.obj(vm.kernel.homeValues(prefix: "widget:"))) }

        // MARK: Popups
        func ask(_ vm: VM, _ r: PopupRequest) throws -> Value {
            // Show pending changes first, such as "Loading…" being replaced, since this waits for an answer.
            try vm.proc.redrawNow()
            guard let h = vm.kernel.host else { throw MLXError("Popups are not available", kind: "DeviceError") }
            let v = h.popup(r, vm.proc)
            if vm.isStopped { throw MLXError.killed }
            return Value(v)
        }
        b.add("popups", "alert(title, message?)", .popups, "Shows a message and waits for OK.") { vm, a in _ = try ask(vm, .init(from: vm.proc.name, kind: .alert, title: a[0].display(), message: a[1].isNull ? "" : a[1].display())); return null }
        b.add("popups", "confirm(title, message?, ok?, cancel?, danger?)", .popups, "Asks a yes or no question. Returns true or false.") { vm, a in
            .bool(try ask(vm, .init(from: vm.proc.name, kind: .confirm, title: a[0].display(), message: a[1].isNull ? "" : a[1].display(), ok: try a.optStr(2) ?? "OK", cancel: try a.optStr(3) ?? "Cancel", danger: a[4].truthy)).truthy)
        }
        b.add("popups", "prompt(title, message?, value?, placeholder?, secure?)", .popups, "Asks for text. Returns null if cancelled.") { vm, a in
            try ask(vm, .init(from: vm.proc.name, kind: .prompt, title: a[0].display(), message: a[1].isNull ? "" : a[1].display(), value: try a.optStr(2) ?? "", placeholder: try a.optStr(3) ?? "", secure: a[4].truthy))
        }
        b.add("popups", "choose(title, options, message?)", .popups, "Shows a list. Returns the chosen position, or null.") { vm, a in
            try ask(vm, .init(from: vm.proc.name, kind: .choose, title: a[0].display(), message: a[2].isNull ? "" : a[2].display(), options: try a.list(1).map { $0.display() }))
        }
        b.add("popups", "toast(message)", .popups, "Shows a short message that goes away by itself.") { vm, a in vm.kernel.host?.toast(a[0].display(), from: vm.proc.name); return null }

        // MARK: Notifications
        func noteID(_ vm: VM, _ a: Value) -> String { vm.proc.appID + "/" + (a.isNull ? UUID().uuidString : a.display()) }
        b.add("notifications", "post(title, body?, id?)", .notificationsPost, "Shows a notification now. Reusing an ID replaces the earlier one.") { vm, a in
            let id = noteID(vm, a[2])
            vm.kernel.post(Note(id: id, app: vm.proc.appID, appName: vm.proc.name, title: a[0].display(), body: a[1].isNull ? "" : a[1].display(), time: GridFS.now()))
            return .str(id)
        }
        b.add("notifications", "schedule(title, body, at, id?, repeats?)", .notificationsPost, "Shows a notification at a time in milliseconds, even if Grid OS is closed. `repeats` is `daily` or `weekly`.") { vm, a in
            let id = noteID(vm, a[3]), rule = try a.optStr(4)
            guard rule == nil || rule == "daily" || rule == "weekly" else { throw MLXError("repeats must be \"daily\" or \"weekly\"", kind: "ValueError") }
            guard vm.kernel.scheduledList(vm.proc.appID).count < 64 else { throw MLXError("An app can schedule at most 64 notifications", kind: "ValueError") }
            vm.kernel.schedule(Note(id: id, app: vm.proc.appID, appName: vm.proc.name, title: a[0].display(), body: a[1].isNull ? "" : a[1].display(), time: try a.num(2), rule: rule))
            return .str(id)
        }
        b.add("notifications", "cancel(id)", .notificationsPost, "Cancels a scheduled notification of this app.") { vm, a in
            let id = try a.str(0)
            vm.kernel.cancelNote(id.hasPrefix(vm.proc.appID + "/") ? id : vm.proc.appID + "/" + id)
            return null
        }
        b.add("notifications", "mine()", .notificationsPost, "This app's delivered and scheduled notifications.") { vm, _ in Value(["delivered": .arr(vm.kernel.noteList(vm.proc.appID).map(\.json)), "scheduled": .arr(vm.kernel.scheduledList(vm.proc.appID).map(\.json))]) }
        b.add("notifications", "all()", .notificationsManage, "Every app's delivered notifications.") { vm, _ in Value(.arr(vm.kernel.noteList(nil).map(\.json))) }
        b.add("notifications", "clear(app?, id?)", .notificationsManage, "Removes delivered notifications.") { vm, a in vm.kernel.clearNotes(try a.optStr(0), id: try a.optStr(1)); return null }
        b.add("notifications", "mute(app, muted)", .notificationsManage, "Turns an app's notifications off or on.") { vm, a in try vm.kernel.setHomeValue("mute:" + (try a.str(0)), a[1].truthy ? true : .null); return null }
        b.add("notifications", "isMuted(app)", .notificationsManage, "Whether an app's notifications are off.") { vm, a in .bool(vm.kernel.muted(try a.str(0))) }

        // MARK: MDM
        b.add("mdm", "status()", .mdmStatus, "Whether Grid OS is managed, by whom, and what the rules do.") { vm, _ in
            let p = vm.kernel.mdm.current
            return Value(["managed": .bool(!p.isNull), "organization": p["organization"], "message": p["message"], "rules": JSON(MDM.summary(p)), "needsPasscode": .bool(vm.kernel.mustSetPasscode), "canSync": .bool(p["url"].string != nil), "needsCode": .bool(p["removalCode"].string != nil)])
        }
        b.add("mdm", "enroll(profile)", .mdmManage, "Shows what a JSON profile would do and applies it if the user agrees.") { vm, a in
            let text = try a.str(0), j = try MDM.validate(text)
            let rules = MDM.summary(j)
            let ok = try ask(vm, .init(from: "Grid OS", kind: .confirm, title: "Let \(j["organization"].string ?? "") manage Grid OS?", message: (rules.isEmpty ? ["This profile sets no rules."] : rules).joined(separator: "\n"), ok: "Allow Management", danger: true))
            guard ok.truthy else { return .bool(false) }
            try vm.kernel.mdm.enroll(text)
            return .bool(true)
        }
        b.add("mdm", "check(profile)", .mdmStatus, "Checks a JSON profile without using it, and fixes small mistakes. Returns `{ok, error, rules, profile, changes}`, where rules says in words what it would do.") { _, a in
            let r = MDM.repair(try a.str(0))
            func reply(_ ok: Bool, _ error: JSON, _ rules: [String]) -> Value { Value(["ok": .bool(ok), "error": error, "rules": JSON(rules), "profile": .str(r.text), "changes": JSON(r.changes)]) }
            do { return reply(true, .null, MDM.summary(try MDM.validate(r.text))) } catch let e as MLXError where e.kind == "PolicyError" { return reply(false, .str(e.message), []) }
        }
        b.add("mdm", "unenroll(code?)", .mdmManage, "Removes management.") { vm, a in try vm.kernel.mdm.unenroll(try a.optStr(0) ?? ""); return null }
        b.add("mdm", "sync()", .mdmManage, "Fetches the newest profile from its address.") { vm, _ in .bool(try vm.kernel.mdm.sync()) }
        b.add("mdm", "policy()", .mdmManage, "The full profile.") { vm, _ in Value(vm.kernel.mdm.current) }
        b.add("mdm", "iosManaged()", .mdmStatus, "Configuration an iOS MDM server sent to this app, if any.") { vm, _ in try vm.device("mdm.ios") }
    }
}
