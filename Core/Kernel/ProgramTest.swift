import Foundation

/// Tries a program out: compiles it, opens it, then presses, types and drags everything it shows.
/// Finds mistakes that only appear when code runs.
enum ProgramTest {
    /// `limit` is how long to keep pressing, in seconds.
    static func run(_ source: String, name: String, limit: Double = .infinity, patience: Double = Double(ProcessInfo.processInfo.environment["MLX_PATIENCE"] ?? "") ?? 5) throws -> [String] {
        do { _ = try Parser.parse(source, file: name) } catch let e as MLXError { return ["compile: \(e)"] }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mlx-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let k = try GridKernel(at: dir), h = HeadlessHost(k), end = Date().addingTimeInterval(min(limit, 86400))
        // A trial must not send anything anywhere.
        k.settings.offline = true
        defer { k.shutDown(); Thread.sleep(forTimeInterval: 0.05) }
        h.onPopup = { r in
            switch r.kind {
            case .alert, .confirm: return true
            case .prompt: return "7"
            case .choose: return r.options.isEmpty ? .null : 0
            }
        }
        for s in ["mic.start", "speak", "audio.play", "audio.stop", "files.export", "photos.export", "clipboard.get"] { h.deviceReplies[s] = { _ in .null } }
        h.deviceReplies["mic.level"] = { _ in 0.3 }
        h.deviceReplies["contacts.list"] = { _ in [["id": "1", "name": "Ann", "phones": ["555"], "emails": []]] }
        h.deviceReplies["messages.compose"] = { _ in "sent" }

        let ended = DispatchSemaphore(value: 0)
        var problems: [String] = [], failure: MLXError?
        func note(_ s: String) { if !problems.contains(s) { problems.append(s) } }
        guard let p = try k.runScript(name: name, source: source, folder: "/Home/Scripts", onOutput: { _ in }, onExit: { failure = $0; ended.signal() }) else { return ["refused"] }
        func collect() {
            // Having no network here is not the program's mistake.
            for o in p.output where o.hasPrefix("⚠️") && !o.contains("HTTPError") { note("runtime: " + o.dropFirst(3)) }
        }
        guard p.settle(patience) || p.isFinished else { p.kill(); return ["runtime: the program hangs"] }
        if h.frame(p) == nil {
            // Why it stopped is known a moment after it stopped.
            if p.isFinished { _ = ended.wait(timeout: .now() + 2) }
            p.kill()
            if let failure { return failure.kind == "HTTPError" ? [] : ["runtime: \(failure)"] }
            return source.contains("ui.") ? ["runtime: nothing is shown. ui.run is missing"] : []
        }
        func texts(_ n: ViewNode) -> Int { (n.text("value") ?? n.text("label") ?? n.text("title") ?? "").count + n.children.reduce(0) { $0 + texts($1) } }
        if let f = h.frame(p), texts(f.tree) == 0, f.tree.find({ $0.kind == "canvas" || $0.kind == "web" || $0.kind == "image" }) == nil { note("runtime: the screen is empty") }
        rounds: for round in 0..<4 {
            guard Date() < end, let tree = h.frame(p)?.tree else { break }
            var events: [(Int, [JSON])] = []
            func walk(_ n: ViewNode) {
                if n.kind == "failure" { note("screen: " + (n.text("text") ?? "")) }
                if let c = n.handlers["onChange"] {
                    switch n.kind {
                    case "toggle": events.append((c, [.bool(!n.flag("value"))]))
                    case "slider": events.append((c, [.num(n.num(round % 2 == 0 ? "max" : "min") ?? 1)]))
                    case "picker", "tabs":
                        let o = n.props[n.kind == "tabs" ? "items" : "options"]?.array ?? []
                        if !o.isEmpty { let x = o[round % o.count]; events.append((c, [x.object == nil ? x : x["value"]])) }
                    case "date": events.append((c, [.num(GridFS.now() + 86_400_000)]))
                    default: events.append((c, [["12", "Ann", "3.5", ""][round] as JSON]))
                    }
                }
                for e in ["onTap", "onSubmit"] { if let t = n.handlers[e], !n.flag("disabled") { events.append((t, [])) } }
                if let t = n.handlers["onTouch"] { for (k, x) in [("down", 20.0), ("move", 60.0), ("up", 90.0)] { events.append((t, [["type": .str(k), "x": .num(x), "y": .num(x)]])) } }
                for key in ["actions", "menu"] { for a in n.props[key]?.array ?? [] { if let t = a["handler"].number { events.append((t.safeInt, [])) } } }
                n.children.forEach(walk)
            }
            walk(tree)
            // The screen changes after every press, so look again each time and press the next thing that is there.
            for step in 0..<min(80, events.count) {
                guard Date() < end else { break rounds }
                events = []
                guard let now = h.frame(p)?.tree else { break }
                walk(now)
                guard !events.isEmpty else { break }
                let (e, a) = events[step % events.count]
                p.send(e, a)
                guard p.settle(patience) else { note(p.isFinished ? "runtime: \(failure.map { "\($0)" } ?? "closed itself")" : "runtime: an action hangs"); break rounds }
            }
            // Lets timers and loops run for a moment.
            Thread.sleep(forTimeInterval: round == 0 ? 1.1 : 0.1)
            if let f = h.frame(p)?.tree.find({ $0.kind == "failure" }) { note("screen: " + (f.text("text") ?? "")) }
        }
        collect()
        p.kill()
        return problems
    }
}
