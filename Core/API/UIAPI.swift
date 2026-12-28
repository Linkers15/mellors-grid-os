import Foundation

enum UIAPI {
    /// name, positional parameters, whether it holds children, description.
    static let elements: [(String, [String], Bool, String)] = [
        ("screen", ["title"], true, "A full screen with a title bar. Takes `actions` (a list of `{symbol, title, action}`), `scroll`, `back`, `search` and `onSearch`."),
        ("column", [], true, "Stacks children top to bottom. `gap`, `align`."), ("row", [], true, "Places children side by side. `gap`, `align`."), ("stack", [], true, "Layers children on top of each other. `align`."),
        ("scroll", [], true, "Scrolls its children. `horizontal`."), ("grid", ["columns"], true, "Equal columns. `gap`."), ("section", ["title"], true, "A titled group of rows. `footer`."), ("card", [], true, "A rounded box."),
        ("text", ["value"], false, "Text. `size`, `weight`, `color`, `align`, `lines`, `mono`, `italic`, `strike`."), ("title", ["value"], false, "Large bold text."), ("markdown", ["value"], false, "Text with simple Markdown."),
        ("button", ["label", "onTap"], false, "A button. `symbol`, `kind` (`filled`, `tinted`, `plain`), `danger`, `disabled`."), ("item", ["title", "onTap"], true, "A row in a section. `subtitle`, `value`, `symbol`, `color`, `app`, `chevron`, `danger`. Children appear on the right."),
        ("image", ["src"], false, "A picture from Grid OS files, the app folder, or an https address. `fit` (`contain`, `cover`)."), ("icon", ["name"], false, "An SF Symbol. `size`, `color`."), ("appIcon", ["app"], false, "An installed app's icon. `size`, `badge`, `label`."),
        ("input", ["value", "onChange"], false, "One line of text. `placeholder`, `secure`, `keyboard` (`text`, `number`, `url`, `email`, `code`), `onSubmit`, `focus`."), ("editor", ["value", "onChange"], false, "Many lines of text. `placeholder`."),
        ("code", ["value", "onChange"], false, "A Mellorix code editor. `errorLine`, `readonly`."), ("toggle", ["value", "onChange"], false, "A switch. `label`."), ("slider", ["value", "onChange"], false, "A slider. `min`, `max`, `step`."),
        ("picker", ["value", "options", "onChange"], false, "A choice. Options are text or `{value, label}`. `style` (`menu`, `segments`)."), ("date", ["value", "onChange"], false, "A date or time picker. `mode` (`date`, `time`, `both`), `wheel`."),
        ("tabs", ["value", "items", "onChange"], false, "A tab bar. Items are `{value, label, symbol}`."), ("progress", ["value"], false, "A progress bar from 0 to 1."), ("spinner", [], false, "Shows that work is going on."),
        ("spacer", ["size"], false, "Empty space. Without a size it takes all that is left."), ("divider", [], false, "A thin line."), ("empty", ["symbol", "title", "message"], false, "What to show when there is nothing to show."),
    ]

    static func props(_ names: [String], _ a: Args) -> [String: Value] {
        var p = a.named
        for (i, n) in names.enumerated() where i < a.pos.count && !a.pos[i].isNull { p[n] = a.pos[i] }
        return p
    }

    static func register(_ b: inout APIRegistry.Builder) {
        for (name, params, container, doc) in elements {
            let list = params + (container ? ["children"] : [])
            b.add("ui", "\(name)(\(list.joined(separator: "?, "))\(list.isEmpty ? "" : "?"))", .ui, doc) { vm, a in
                var p = props(params, a)
                let given = p.removeValue(forKey: "children") ?? (container && a.pos.count > params.count ? a.pos[params.count] : nil)
                if name == "image", case .str(let s)? = p["src"] { p["src"] = .str(try resolveImage(vm.proc, s)) }
                var kids = container ? try vm.build(a.block) : []
                if case .str(let s)? = given { kids.append(NodeObj("text", ["value": .str(s)])) } else if let given { kids += given.isCallable ? try vm.build(given) : VM.nodes(given) }
                if !container, a.block != nil { throw MLXError("ui.\(name) cannot hold other elements", kind: "UIError") }
                return .node(NodeObj(name, p, kids))
            }
        }
        b.add("ui", "run(view)", .ui, "Shows a view as the program's window. The view runs again after every event.") { vm, a in
            guard vm.proc.screens.isEmpty else { throw MLXError("ui.run was already called. Use ui.push to open another screen", kind: "UIError") }
            vm.proc.setRoot(try a.fn(0))
            return .null
        }
        b.add("ui", "push(view)", .ui, "Opens another screen on top, with a Back button.") { vm, a in try vm.proc.push(try a.fn(0)); return .null }
        b.add("ui", "pop()", .ui, "Closes the top screen.") { vm, _ in vm.proc.pop(toRoot: false); return .null }
        b.add("ui", "popToRoot()", .ui, "Goes back to the first screen.") { vm, _ in vm.proc.pop(toRoot: true); return .null }
        b.add("ui", "depth()", .ui, "How many screens are open.") { vm, _ in .num(Double(vm.proc.screens.count)) }
        b.add("ui", "redraw()", .ui, "Updates the screen now, for use in the middle of long work.") { vm, _ in try vm.proc.redrawNow(); return .null }
    }

    /// Pictures follow the same rules as reading the file or address directly.
    static func resolveImage(_ p: GridProcess, _ src: String) throws -> String {
        if src.hasPrefix("http://") || src.hasPrefix("https://") { try p.require(.http, for: "ui.image"); return src }
        if src.isEmpty { return "" }
        if !src.hasPrefix("/") {
            let own = GridFS.normalize(src, base: p.home)
            if GridFS.contains(p.home, own), p.kernel.fs.exists(own) { return own }
            let asset = GridFS.normalize(src, base: p.folder)
            if GridFS.contains(p.folder, asset) { return asset }
        }
        let q = GridFS.normalize(src)
        if GridFS.contains(p.home, q) || GridFS.contains(p.folder, q) { return q }
        if GridFS.contains("/Home/Photos", q) { try p.require(.photosRead, for: "ui.image"); return q }
        try p.require(.fsRead, for: "ui.image")
        return try p.kernel.authorize(p, q, write: false)
    }
}

enum GraphicsAPI {
    /// Runs a canvas's draw function and returns what it drew.
    static func record(_ f: Value, _ vm: VM, width: Value?, height: Value?) throws -> [JSON] {
        let outer = vm.canvas
        vm.canvas = []
        defer { vm.canvas = outer }
        _ = try vm.call(f, Args(pos: [.map(MapObj([("width", width ?? .num(300)), ("height", height ?? .num(300))]))]))
        return vm.canvas ?? []
    }

    static func register(_ b: inout APIRegistry.Builder) {
        b.add("gfx", "canvas(width, height, draw, onTouch?)", .gfx, "A drawing area. `draw` runs on every update. `onTouch` gets `{type, x, y}` where type is `down`, `move` or `up`.") { _, a in
            _ = try a.fn(2)
            var p = UIAPI.props(["width", "height", "draw", "onTouch"], a)
            // A canvas needs to know where it was tapped, so `onTap` gets the event of the first touch.
            if p["onTouch"] == nil, let tap = p.removeValue(forKey: "onTap"), tap.isCallable {
                p["onTouch"] = .native(NativeFn("onTap", ["event"]) { vm, a in
                    if case .map(let m) = a[0], case .str("down")? = m["type"] { return try vm.call(tap, a) }
                    return .null
                })
            }
            return .node(NodeObj("canvas", p))
        }
        b.add("gfx", "loop(fps, action)", .gfx, "Runs a function many times a second while the app is on screen, passing the seconds since the last time.") { vm, a in vm.proc.setLoop(try a.num(0), try a.fn(1)); return .null }
        b.add("gfx", "stop()", .gfx, "Ends the loop.") { vm, _ in vm.proc.setLoop(0, nil); return .null }
        b.add("gfx", "rgb(red, green, blue, alpha?)", .gfx, "A color from parts between 0 and 255, and alpha from 0 to 1.") { _, a in
            func h(_ v: Double) -> String { String(format: "%02X", Int(max(0, min(255, v.isNaN ? 0 : v)))) }
            return .str("#" + h(try a.num(0)) + h(try a.num(1)) + h(try a.num(2)) + h((try a.optNum(3) ?? 1) * 255))
        }
        b.add("gfx", "hsl(hue, saturation, lightness)", .gfx, "A color from a hue in degrees and two values between 0 and 1.") { _, a in
            let h = (try a.num(0)).truncatingRemainder(dividingBy: 360), s = max(0, min(1, try a.num(1))), l = max(0, min(1, try a.num(2)))
            func f(_ n: Double) -> String { let k = (n + (h < 0 ? h + 360 : h) / 30).truncatingRemainder(dividingBy: 12); return String(format: "%02X", ((l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))) * 255).safeInt) }
            return .str("#" + f(0) + f(8) + f(4))
        }
        for (name, params, doc) in [
            ("clear", ["color"], "Fills the whole canvas."), ("rect", ["x", "y", "width", "height", "color"], "A rectangle. `radius`, `stroke`."), ("circle", ["x", "y", "radius", "color"], "A circle. `stroke`."),
            ("line", ["x1", "y1", "x2", "y2", "color"], "A line. `width`."), ("path", ["points", "color"], "A shape through `[[x, y], …]`. `stroke` draws only the outline, `closed`."), ("text", ["value", "x", "y", "color"], "Text at a point. `size`, `weight`, `align`."),
            ("arc", ["x", "y", "radius", "start", "end", "color"], "Part of a circle, in degrees. `stroke`."), ("image", ["src", "x", "y", "width", "height"], "A picture."), ("gradient", ["x", "y", "width", "height", "from", "to"], "A rectangle fading between two colors, top to bottom."),
        ] as [(String, [String], String)] {
            b.add("gfx", "\(name)(\(params.joined(separator: ", ")))", .gfx, doc) { vm, a in
                guard vm.canvas != nil else { throw MLXError("gfx.\(name) only works inside a canvas's draw function", kind: "GraphicsError") }
                guard vm.canvas!.count < 20_000 else { throw MLXError("Too much is being drawn at once", kind: "GraphicsError") }
                var o: [String: JSON] = ["op": .str(name)]
                for (k, v) in UIAPI.props(params, a) { o[k] = try v.json() }
                if name == "image", let s = o["src"]?.string { o["src"] = .str(try UIAPI.resolveImage(vm.proc, s)) }
                vm.canvas!.append(.obj(o))
                return .null
            }
        }
    }
}
