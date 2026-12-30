import Foundation

/// Fixes the mistakes AI models and newcomers make most: words from other languages, a missing `use`, a `let`
/// that changes. It only makes changes that have one sensible meaning, and says what it did. Mistakes in what a
/// program does are left alone.
enum Repair {
    struct Result { let source: String; let changes: [String]; let error: MLXError? }

    /// Finds the code in an AI model's answer, which may talk before and after it and forget a ``` mark.
    static func extract(_ answer: String) -> String {
        var clean = answer.replacingOccurrences(of: "\r\n", with: "\n")
        // Some models think aloud first, between marks that are not part of the answer.
        for (a, b) in [("<|channel>", "<channel|>"), ("<think>", "</think>")] { if let end = clean.range(of: b, options: .backwards) { clean = String(clean[end.upperBound...]) } else if let start = clean.range(of: a) { clean.removeSubrange(start) } }
        let text = clean, parts = text.components(separatedBy: "```")
        func body(_ s: String) -> String { s.replacingOccurrences(of: "^[a-zA-Z]*[ \\t]*\\n", with: "", options: .regularExpression) }
        if parts.count >= 3 { return parts.enumerated().filter { $0.offset % 2 == 1 }.map { body($0.element) }.max { $0.count < $1.count }!.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" }
        // One mark, or none: start at the first line that looks like code.
        var lines = text.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { $0.range(of: "^\\s*(use\\s+[a-z]+(\\s*,|\\s*$)|import\\s+\"|(let|var|const)\\s+\\w+\\s*=|(fn|view|function)\\s+\\w+\\s*[({]|ui\\.run|//|\\{\\s*$|\\{\\s*\")", options: .regularExpression) != nil }) { lines.removeFirst(first) }
        if let end = lines.firstIndex(where: { $0.hasPrefix("```") }) { lines = Array(lines[..<end]) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func fix(_ source: String, file: String = "") -> Result {
        var changes: [String] = []
        func note(_ s: String) { if !changes.contains(s) { changes.append(s) } }
        func settle(_ start: String) -> (String, MLXError?) {
            var text = start, last: MLXError?, seen: Set<String> = []
            for _ in 0..<80 {
                do {
                    _ = try Parser.parse(text, file: file)
                    return (text, nil)
                } catch let e as MLXError {
                    last = e
                    // Indentation shows where each bracket was meant to close.
                    if let next = closeByIndent(text), better(next, than: e) { note("Put right brackets that did not match"); text = next; continue }
                    guard seen.insert(text).inserted, let next = repair(text, e, note), next != text else { break }
                    text = next
                } catch { break }
            }
            return (text, last)
        }
        var (text, last) = settle(translate(source, note))
        // What nothing else could mend is left out, piece by piece, as long as nearly all of the program remains.
        if last != nil {
            let size = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            var out: [String] = [], attempt = text, error = last
            while let e = error, let (next, gone) = leaveOut(attempt, e) {
                out += gone
                guard out.count <= size / 8 + (size > 10 ? 1 : 0) else { break }
                (attempt, error) = settle(next)
            }
            if error == nil {
                text = attempt; last = nil
                for l in out { note("Left out a line that makes no sense: \(l.prefix(70))") }
            }
        }
        if last == nil {
            if let main = missingRun(text) { text += "\nui.run(\(main))\n"; note("Added ui.run(\(main)), which shows the app") }
            for improve in [callByName, askInFunctions, openScreens, screenParts, loopToCanvas, drawOnCanvas, giveBack, removeByPosition, pushFromButtons, oneRun, handArguments, loadSaved, guardReads, drawOnlyOnCanvas] {
                let better = improve(text, note)
                if better != text, (try? Parser.parse(better, file: file)) != nil { text = better }
            }
            // An answer that stopped halfway can compile, but it is not an app.
            if text.range(of: "\\bui\\.|(?m)^\\s*use\\b.*\\bui\\b", options: .regularExpression) != nil, text.range(of: "\\bui\\.run\\b", options: .regularExpression) == nil {
                last = MLXError("This program never shows a screen. The model stopped before it was done, so ask it to write the whole program again", kind: "SyntaxError", line: text.components(separatedBy: "\n").count, file: file)
            }
        }
        return Result(source: text, changes: changes, error: last)
    }

    private static func better(_ text: String, than e: MLXError) -> Bool {
        do { _ = try Parser.parse(text, file: ""); return true } catch let n as MLXError { return n.line > e.line } catch { return false }
    }

    /// Rewrites lines that hold nothing but closing brackets so that they close what was opened at the same indentation.
    /// Nil if nothing changes or the brackets inside lines make no sense.
    private static func closeByIndent(_ text: String) -> String? {
        var lines = text.components(separatedBy: "\n"), open: [(Character, Int)] = []
        let pair: [Character: Character] = ["{": "}", "(": ")", "[": "]"]
        for i in lines.indices {
            let l = bare(lines[i]), t = l.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            let indent = l.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if t.allSatisfy({ "})],;".contains($0) }) {
                var close = ""
                while let o = open.last, o.1 >= indent { close.append(pair[o.0]!); open.removeLast() }
                let tail = t.hasSuffix(",") ? "," : ""
                lines[i] = close.isEmpty ? "" : String(repeating: " ", count: indent) + close + tail
                continue
            }
            for ch in l {
                if pair[ch] != nil { open.append((ch, indent)) } else if "})]".contains(ch) {
                    guard let o = open.last, pair[o.0] == ch else { return nil }
                    open.removeLast()
                }
            }
        }
        let out = lines.joined(separator: "\n")
        return out == text || !open.isEmpty ? nil : out
    }

    /// Turns the smallest piece around an error into comments. Returns the new text and the lines that went.
    private static func leaveOut(_ text: String, _ e: MLXError) -> (String, [String])? {
        let lines = text.components(separatedBy: "\n"), at = min(max(0, e.line - 1), lines.count - 1)
        func depth(_ l: String) -> Int { let c = bare(l); return c.filter { "{([".contains($0) }.count - c.filter { "})]".contains($0) }.count }
        // A line on its own, then everything up to where its brackets close, for this line and the one before.
        var pieces: [ClosedRange<Int>] = []
        for i in [at, at - 1] where i >= 0 && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("//") {
            pieces.append(i...i)
            var d = 0, j = i
            repeat { d += depth(lines[j]); j += 1 } while d > 0 && j < lines.count
            if d == 0, j - 1 > i { pieces.append(i...(j - 1)) }
        }
        var best: (String, [String])?, reach = e.line
        for p in pieces {
            var l = lines
            for i in p { l[i] = "// " + l[i].trimmingCharacters(in: .whitespaces) }
            let t = l.joined(separator: "\n"), gone = lines[p].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            do { _ = try Parser.parse(t, file: ""); return (t, gone) } catch let n as MLXError { if n.line > reach { reach = n.line; best = (t, gone) } } catch {}
        }
        return best
    }

    /// Where a function that starts on line `i` ends.
    private static func end(_ lines: [String], _ i: Int) -> Int {
        var depth = 0, j = i
        repeat { let l = bare(lines[j]); depth += l.filter { $0 == "{" }.count - l.filter { $0 == "}" }.count; j += 1 } while depth > 0 && j < lines.count
        return j
    }

    /// `restart` alone on a line, or `fn() { restart }`, is meant to call it.
    private static func callByName(_ text: String, _ note: (String) -> Void) -> String {
        var out = text
        for m in groups("(?m)^(?:fn|view)\\s+(\\w+)\\s*(?:\\(\\s*\\))?\\s*(?:\\{|=>)", text) {
            for p in ["(?m)^([ \\t]+)\(m[1])([ \\t]*)$", "(fn\\(\\)\\s*\\{\\s*)\(m[1])(\\s*\\})"] {
                let next = out.replacingOccurrences(of: p, with: "$1\(m[1])()$2", options: .regularExpression)
                if next != out { out = next; note("Added () where '\(m[1])' should run") }
            }
        }
        return out
    }

    /// An input only works on the screen. In a function that goes on to use the answer, asking for it is what is meant.
    private static func askInFunctions(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n"), i = 0, n = 0
        while i < lines.count {
            guard lines[i].range(of: "^fn\\s+\\w+\\([^\\n]*\\{\\s*$", options: .regularExpression) != nil else { i += 1; continue }
            var stop = end(lines, i)
            let body = lines[(i + 1)..<max(i + 1, stop)].map(bare)
            // Leave functions alone that make a screen, or open one.
            if !body.contains(where: { $0.range(of: "ui\\.(?:screen|section|push|run|row|column|card)\\b", options: .regularExpression) != nil }) {
                var j = i + 1
                while j < stop {
                    if let m = groups("^(\\s*)ui\\.input\\(\\s*[^,]+,\\s*fn\\((\\w+)\\)\\s*\\{\\s*(.*?)\\s*\\}\\s*(?:,(.*))?\\)\\s*$", lines[j]).first {
                        n += 1
                        let title = groups("placeholder:\\s*(\"[^\"]*\")", m[4]).first?[1] ?? "\"Type here\""
                        let set = m[3].replacingOccurrences(of: "(?<![\\w.])\(m[2])\\b(?!\\s*:)", with: "answer\(n)", options: .regularExpression)
                        lines.replaceSubrange(j...j, with: ["\(m[1])let answer\(n) = popups.prompt(\(title))", "\(m[1])if answer\(n) == null { return }", m[1] + set])
                        stop += 2; j += 2
                        note("Changed an input inside a function to a question, because it would never show up there")
                    }
                    j += 1
                }
            }
            i = max(i + 1, stop)
        }
        return lines.joined(separator: "\n")
    }

    /// A function with a whole screen in it that a button calls has to open that screen.
    private static func openScreens(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n"), i = 0
        while i < lines.count {
            guard let name = groups("^fn\\s+(\\w+)\\([^\\n]*\\{\\s*$", lines[i]).first?[1] else { i += 1; continue }
            let stop = end(lines, i), body = Array(lines[(i + 1)..<max(i + 1, stop - 1)])
            let first = body.firstIndex { bare($0).range(of: "^\\s{1,8}ui\\.screen\\(", options: .regularExpression) != nil }
            let opens = body.contains { bare($0).range(of: "ui\\.(?:push|run)\\b", options: .regularExpression) != nil }
            // From a button or a row, not as a part of another screen.
            let used = text.range(of: "(?:ui\\.(?:button|item)\\([^\\n]*?,\\s*|(?:onTap|action|onSubmit):\\s*)(?:\(name)\\s*[,)]|fn\\(\\)\\s*\\{\\s*\(name)\\()", options: .regularExpression) != nil
            if let first, !opens, used {
                let wrapped = body[..<first] + ["    ui.push(view() {"] + body[first...].map { $0.isEmpty ? $0 : "    " + $0 } + ["    })"]
                lines.replaceSubrange((i + 1)..<(stop - 1), with: wrapped)
                note("Made '\(name)' open its screen")
                i = stop + 2
            } else { i = max(i + 1, stop) }
        }
        return lines.joined(separator: "\n")
    }

    /// `list.remove(index)` looks for the number itself in the list. With a position, `removeAt` is meant.
    private static func removeByPosition(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n"), i = 0
        while i < lines.count {
            guard let m = groups("^fn\\s+\\w+\\(([^()]*)\\)\\s*(?:\\{|=>)", lines[i]).first else { i += 1; continue }
            let stop = end(lines, i)
            for p in m[1].split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where isPosition(p) {
                for j in i..<stop {
                    let new = lines[j].replacingOccurrences(of: "(\\w)\\.remove\\(\(p)\\)", with: "$1.removeAt(\(p))", options: .regularExpression)
                    if new != lines[j] { lines[j] = new; note("Changed 'remove(\(p))' to 'removeAt(\(p))'") }
                }
            }
            i = max(i + 1, stop)
        }
        return lines.joined(separator: "\n")
    }

    /// A screen cannot open another one while it is being drawn. A button can.
    private static func pushFromButtons(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n"), opens: [String: String] = [:], i = 0
        while i < lines.count {
            guard let m = groups("^fn\\s+(\\w+)\\(\\s*\\)", lines[i]).first else { i += 1; continue }
            let stop = end(lines, i), body = lines[i..<stop].joined(separator: "\n")
            if body.contains("ui.push(") { opens[m[1]] = groups("ui\\.screen\\((\"[^\"$]*\")", body).first?[1] ?? "\"More\"" }
            i = max(i + 1, stop)
        }
        guard !opens.isEmpty, let run = lines.firstIndex(where: { $0.hasPrefix("ui.run(") }) else { return text }
        var inner = 0, depth = 0
        for j in run..<lines.count {
            let l = bare(lines[j])
            if inner == 0, let m = groups("^(\\s+)(\\w+)\\(\\)\\s*$", lines[j]).first, let title = opens[m[2]] {
                lines[j] = "\(m[1])ui.button(\(title), \(m[2]))"
                note("Added a button that opens \(title), because a screen cannot open another by itself")
            }
            if j > run, inner == 0, l.range(of: "\\bfn\\s*\\(", options: .regularExpression) != nil { inner = depth + 1 }
            depth += l.filter { $0 == "{" }.count - l.filter { $0 == "}" }.count
            if inner > 0, depth < inner { inner = 0 }
        }
        return lines.joined(separator: "\n")
    }

    /// Reading a file that is not there yet is an error, and the first time an app opens none of them are.
    private static func guardReads(_ text: String, _ note: (String) -> Void) -> String {
        var out = text
        for m in groups("\\bfiles\\.read\\((\"[^\"$]+\")\\)", text) {
            let file = m[1], safe = NSRegularExpression.escapedPattern(for: file)
            guard !text.contains("files.exists(\(file))"), !text.contains("try {") else { continue }
            // A variable gets the kind of value the program expects of it, anything else gets null.
            for v in groups("(?m)^(?:var|let)\\s+(\\w+)\\s*=\\s*json\\.parse\\(files\\.read\\(\(safe)\\)\\)", out) {
                out = out.replacingOccurrences(of: "\(v[1]) = json.parse(files.read(\(file)))", with: "\(v[1]) = files.exists(\(file)) ? json.parse(files.read(\(file))) : \(startValue(v[1], out.replacingOccurrences(of: v[0], with: "")))")
            }
            if !out.contains("files.exists(\(file))") {
                out = out.replacingOccurrences(of: "json.parse(files.read(\(file)))", with: "(files.exists(\(file)) ? json.parse(files.read(\(file))) : null)")
                if !out.contains("files.exists(\(file))") { out = out.replacingOccurrences(of: "files.read(\(file))", with: "(files.exists(\(file)) ? files.read(\(file)) : null)") }
            }
            note("Checked that \(file) exists before reading it")
        }
        return out
    }

    /// Drawing straight from `gfx.loop` does nothing. The canvas draws by itself each time something changes.
    private static func drawOnlyOnCanvas(_ text: String, _ note: (String) -> Void) -> String {
        guard text.contains("gfx.canvas") else { return text }
        var lines = text.components(separatedBy: "\n"), i = 0
        while i < lines.count {
            guard lines[i].hasPrefix("gfx.loop(") else { i += 1; continue }
            let stop = end(lines, i)
            for j in i..<stop where lines[j].range(of: "^\\s+gfx\\.(?:rect|circle|line|text|clear)\\(.*\\)\\s*$", options: .regularExpression) != nil { lines[j] = ""; note("Removed drawing outside the canvas, which draws by itself") }
            i = stop
        }
        return lines.joined(separator: "\n")
    }

    /// `list.map(fn(n) { str(n) })` works something out and throws it away.
    private static func giveBack(_ text: String, _ note: (String) -> Void) -> String {
        let out = text.replacingOccurrences(of: "\\.(map|filter|find|some|every|sort|flatMap)\\(fn\\(([\\w, ]*)\\)\\s*\\{\\s*(?!return\\b|if\\b|let\\b|var\\b|for\\b|match\\b)((?:[^{}\\n=]|==|!=|<=|>=|\\$\\{[^{}\\n]*\\})+?)\\s*\\}\\)", with: ".$1(fn($2) => $3)", options: .regularExpression)
        if out != text { note("Gave back the result of a function that forgot to") }
        return out
    }

    /// Drawing written straight into `gfx.loop`, with no canvas anywhere, moves to a canvas with what it needs.
    private static func loopToCanvas(_ text: String, _ note: (String) -> Void) -> String {
        guard !text.contains("gfx.canvas") else { return text }
        var lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("gfx.loop(") && $0.hasSuffix("{") }) else { return text }
        let stop = end(lines, start), pattern = "^    gfx\\.(?:rect|circle|line|text|clear)\\(.*\\)\\s*$"
        let drawn = (start..<stop).filter { lines[$0].range(of: pattern, options: .regularExpression) != nil }
        guard !drawn.isEmpty else { return text }
        let art = (start..<stop).filter { drawn.contains($0) || lines[$0].range(of: "^    let .*[^{(\\[,]$", options: .regularExpression) != nil }.map { "        " + lines[$0] }
        for i in drawn { lines[i] = "" }
        guard let run = lines.firstIndex(where: { $0.hasPrefix("ui.run(") }), let screen = lines[run...].firstIndex(where: { $0.contains("ui.screen(") && $0.hasSuffix("{") }) else { return text }
        lines.insert(contentsOf: ["        gfx.canvas(340, 400, draw: fn(c) {"] + art + ["        })"], at: screen + 1)
        note("Moved the drawing to a canvas, because nothing can be drawn without one")
        return lines.joined(separator: "\n")
    }

    /// Drawing only works on a canvas. A program that draws but has none gets one.
    private static func drawOnCanvas(_ text: String, _ note: (String) -> Void) -> String {
        guard !text.contains("gfx.canvas"), text.range(of: "\\bgfx\\.(?:rect|circle|line|text|clear)\\(", options: .regularExpression) != nil else { return text }
        var lines = text.components(separatedBy: "\n"), names: [String] = [], i = 0
        while i < lines.count {
            guard let m = groups("^fn\\s+(\\w+)\\(\\s*\\)", lines[i]).first else { i += 1; continue }
            let stop = end(lines, i)
            if lines[i..<stop].contains(where: { bare($0).range(of: "\\bgfx\\.(?:rect|circle|line|text|clear)\\(", options: .regularExpression) != nil }) { names.append(m[1]) }
            i = max(i + 1, stop)
        }
        // The one that draws everything is the one the others are not called from.
        guard let main = names.last(where: { n in !names.contains { o in o != n && text.range(of: "(?s)fn\\s+\(o)\\(\\s*\\).*?\\n\\}", options: .regularExpression).map { text[$0].contains(n + "()") } ?? false } }) else { return text }
        lines = lines.map { $0.range(of: "^\\s+\(main)\\(\\)\\s*$", options: .regularExpression) != nil ? "" : $0 }
        guard let run = lines.firstIndex(where: { $0.hasPrefix("ui.run(") }), let screen = lines[run...].firstIndex(where: { $0.contains("ui.screen(") && $0.hasSuffix("{") }) else { return text }
        lines.insert("        gfx.canvas(340, 400, draw: fn(c) { \(main)() })", at: screen + 1)
        note("Added a canvas, because nothing can be drawn without one")
        return lines.joined(separator: "\n")
    }

    /// Screen parts only show up when a `view` makes them. Models often write `fn` instead.
    private static func screenParts(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n"), i = 0
        while i < lines.count {
            guard let name = groups("^fn\\s+(\\w+)\\([^\\n]*\\{", lines[i]).first?[1] else { i += 1; continue }
            var depth = 0, j = i, inner = 0, shows = false // `inner` is the depth at which another view or action starts.
            repeat {
                let l = bare(lines[j])
                if j > i, inner == 0, l.range(of: "^\\s*ui\\.(?:screen|section|text|title|button|item|row|column|card|grid|input|toggle|slider|picker|image|icon|list|divider|spacer|scroll|empty)\\b", options: .regularExpression) != nil { shows = true }
                if j > i, inner == 0, l.range(of: "\\b(?:view|fn)\\s*\\w*\\(", options: .regularExpression) != nil { inner = depth + 1 }
                depth += l.filter { $0 == "{" }.count - l.filter { $0 == "}" }.count
                if inner > 0, depth < inner { inner = 0 }
                j += 1
            } while depth > 0 && j < lines.count
            if shows { lines[i] = lines[i].replacingOccurrences(of: "^fn", with: "view", options: .regularExpression); note("Changed 'fn \(name)' to 'view \(name)', because it makes parts of the screen") }
            i = max(i + 1, j)
        }
        return lines.joined(separator: "\n")
    }

    /// `ui.run` replaces the first screen. In a function it is meant to open another one, which Back should leave.
    private static func oneRun(_ text: String, _ note: (String) -> Void) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.contains(where: { $0.hasPrefix("ui.run(") }) else { return text }
        for i in lines.indices where lines[i].range(of: "^\\s+ui\\.run\\(", options: .regularExpression) != nil {
            lines[i] = lines[i].replacingOccurrences(of: "ui.run(", with: "ui.push(")
            note("Changed 'ui.run' to 'ui.push' where another screen opens, so Back works")
        }
        return lines.joined(separator: "\n")
    }

    /// A program that saves a variable but never reads it back would start empty every time.
    private static func loadSaved(_ text: String, _ note: (String) -> Void) -> String {
        guard text.range(of: "\\bfiles\\.read\\(", options: .regularExpression) == nil else { return text }
        var out = text
        for m in groups("\\bfiles\\.write\\((\"[^\"$]+\"),\\s*(json\\.stringify\\()?(\\w+)\\)", text) {
            let (file, asJSON, name) = (m[1], !m[2].isEmpty, m[3])
            guard groups("\\bfiles\\.write\\(\(NSRegularExpression.escapedPattern(for: file)),", text).count == groups("\\bfiles\\.write\\(\(NSRegularExpression.escapedPattern(for: file)),\\s*(?:json\\.stringify\\()?\(name)\\)", text).count,
                  let found = out.range(of: "(?m)^(?:var|let)\\s+\(name)\\s*=\\s*(?:\\[[^\\n]*\\]|\\{[^\\n]*\\}|\"[^\"\\n]*\"|-?[\\d.]+|true|false|null)[ \\t]*$", options: .regularExpression) else { continue }
            let line = String(out[found]), start = line[line.index(after: line.firstIndex(of: "=")!)...].trimmingCharacters(in: .whitespaces)
            out.replaceSubrange(found, with: "var \(name) = files.exists(\(file)) ? \(asJSON ? "json.parse(files.read(\(file)))" : "files.read(\(file))") : \(start)")
            note("Loaded '\(name)' when the app starts, because it was only ever saved")
        }
        return out
    }

    /// Code without what is in quotes or comments.
    private static func bare(_ s: String) -> String {
        s.replacingOccurrences(of: "\"(?:[^\"\\\\]|\\\\.)*\"", with: "\"\"", options: .regularExpression).replacingOccurrences(of: "//.*", with: "", options: .regularExpression)
    }

    /// `ui.button("Delete", remove)` calls `remove` without saying what to remove. When the row makes that clear, it is
    /// passed along: `fn() { remove(i) }`.
    private static func isPosition(_ n: String) -> Bool { ["i", "index", "idx", "position", "n"].contains(n.lowercased()) || n.lowercased().hasSuffix("index") }
    private static func handArguments(_ text: String, _ note: (String) -> Void) -> String {
        var needs: [String: [String]] = [:]
        for m in groups("(?m)^fn\\s+(\\w+)\\(([^()=]+)\\)", text) { needs[m[1]] = m[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        guard !needs.isEmpty else { return text }
        var out: [String] = [], scopes: [[String: String]] = [] // What a name stands for: "index", "item" or "given".
        for raw in text.components(separatedBy: "\n") {
            var line = raw, seen: [String: String] = [:]
            for s in scopes { seen.merge(s) { $1 } }
            let code = bare(raw)
            var opened: [String: String] = [:]
            if let m = groups("\\bfor\\s+(\\w+)\\s*,\\s*(\\w+)\\s+in\\b", code).first { opened = [m[1]: "index", m[2]: "item"] } else if let m = groups("\\bfor\\s+(\\w+)\\s+in\\s+(.*)", code).first { opened = [m[1]: m[2].contains("..") ? "index" : "item"] }
            if let m = groups("\\bview\\s+\\w+\\(([^()]*)\\)", code).first { for p in m[1].split(separator: ",") { let q = p.split(separator: "=")[0].trimmingCharacters(in: .whitespaces); opened[q] = isPosition(q) ? "index" : "item" } }
            seen.merge(opened) { $1 }
            for (name, params) in needs {
                let p = "((?:ui\\.(?:button|item)\\((?:\"(?:[^\"\\\\]|\\\\.)*\"|[\\w.]+),\\s*)|(?:\\b(?:onTap|action|onSubmit):\\s*))\(name)(?=\\s*[,)}])"
                guard let found = line.range(of: p, options: .regularExpression) else { continue }
                let args: [String] = params.compactMap { q in
                    if seen[q] != nil { return q }
                    let fits = seen.filter { $0.value == (isPosition(q) ? "index" : "item") }
                    return fits.count == 1 ? fits.first!.key : nil
                }
                guard args.count == params.count else { continue }
                line = line.replacingCharacters(in: found, with: String(line[found].dropLast(name.count)) + "fn() { \(name)(\(args.joined(separator: ", "))) }")
                note("Told '\(name)' which one was tapped")
            }
            out.append(line)
            for ch in code { if ch == "{" { scopes.append(opened); opened = [:] } else if ch == "}" { _ = scopes.popLast() } }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Words from other languages

    private static let words: [(String, String, String)] = [
        ("\\bfunction\\s+(\\w+)\\s*\\(", "fn $1(", "Changed 'function' to 'fn'"), ("\\bfunction\\s*\\(", "fn(", "Changed 'function' to 'fn'"),
        ("\\b(?:def|func|fun)\\s+(\\w+)\\s*\\(", "fn $1(", "Changed other words for a function to 'fn'"),
        ("\\bconst\\s+(?=\\w)", "let ", "Changed 'const' to 'let'"), ("\\basync\\s+(?=fn\\b|function\\b|\\()", "", "Removed 'async', which Mellorix does not need"), ("\\bawait\\s+", "", "Removed 'await', which Mellorix does not need"),
        ("\\belif\\b", "else if", "Changed 'elif' to 'else if'"), ("\\b(?:undefined|None|nil)\\b", "null", "Changed other words for nothing to 'null'"), ("\\bTrue\\b", "true", "Changed 'True' to 'true'"), ("\\bFalse\\b", "false", "Changed 'False' to 'false'"),
        ("\\bthis\\.", "self.", "Changed 'this' to 'self'"), ("===", "==", "Changed '===' to '=='"), ("!==", "!=", "Changed '!==' to '!='"),
        ("(\\w[\\w.]*(?:\\[[^\\]\\n]*\\])?)\\+\\+", "$1 += 1", "Changed '++' to '+= 1'"), ("(\\w[\\w.]*(?:\\[[^\\]\\n]*\\])?)--(?!\\w)", "$1 -= 1", "Changed '--' to '-= 1'"),
        ("\\bfor\\s*\\(\\s*(?:let|var)\\s+(\\w+)\\s*=\\s*([^;\\n]+?)\\s*;\\s*\\1\\s*<\\s*([^;\\n]+?)\\s*;[^)\\n]*\\)", "for $1 in ($2)..($3)", "Changed a counting loop to 'for x in a..b'"),
        ("\\bfor\\s*\\(\\s*(?:(?:let|var)\\s+)?(\\w+)\\s+(?:of|in)\\s+([^\\n{]+?)\\)\\s*\\{", "for $1 in $2 {", "Removed parentheses around a loop"),
        ("(?<![\\w)])\\(((?:\\s*\\w+\\s*(?:,\\s*\\w+\\s*)*)?)\\)\\s*=>\\s*\\{", "fn($1) {", "Wrote functions as 'fn(x) { }'"), ("(?<![\\w)])\\(((?:\\s*\\w+\\s*(?:,\\s*\\w+\\s*)*)?)\\)\\s*=>", "fn($1) =>", "Wrote functions as 'fn(x) => …'"),
        ("(fn\\([^()\\n]*\\))\\s*=>\\s*\\{(?=\\s*\\n)", "$1 {", "Removed '=>' before a function's braces"),
        ("\\.length\\(\\)", ".length", "Removed () after 'length'"), ("\\.toFixed\\(", ".fixed(", "Changed 'toFixed' to 'fixed'"), ("\\.(?:forEach)\\(", ".each(", "Changed 'forEach' to 'each'"), ("\\.(?:toUpperCase|toUpper|uppercased|uppercase)\\(", ".upper(", "Changed other words for capitals to 'upper'"),
        ("\\.(?:toLowerCase|toLower|lowercased|lowercase)\\(", ".lower(", "Changed other words for small letters to 'lower'"), ("\\.includes\\(", ".contains(", "Changed 'includes' to 'contains'"), ("\\.append\\(", ".push(", "Changed 'append' to 'push'"), ("(\\w[\\w.]*)\\.toString\\(\\)", "str($1)", "Changed 'toString' to 'str'"),
        ("\\.splice\\(([^,()\\n]+),\\s*1\\)", ".removeAt($1)", "Changed 'splice' to 'removeAt'"), ("\\bMath\\.", "math.", "Changed 'Math' to 'math'"), ("\\bJSON\\.", "json.", "Changed 'JSON' to 'json'"), ("\\bconsole\\.log\\(", "print(", "Changed 'console.log' to 'print'"),
        ("\\bmath\\.random\\(\\)", "random.float()", "Changed 'math.random' to 'random.float'"), ("\\bmath\\.randomInt\\(", "random.int(", "Changed 'math.randomInt' to 'random.int'"), ("\\bDate\\.now\\(\\)", "time.now()", "Changed 'Date.now' to 'time.now'"), ("\\b(?:parseInt|parseFloat|Number|Int|Float)\\(", "num(", "Used 'num' to read numbers"), ("\\bString\\(", "str(", "Used 'str' to make text"),
        ("(\\w[\\w.]*)\\.(?:toJSON|toJson)\\(\\)", "json.stringify($1)", "Changed 'toJSON' to 'json.stringify'"), ("\\.isEmpty\\b(?!\\()", ".isEmpty()", "Added () after 'isEmpty'"), ("\\.strip\\(\\)", ".trim()", "Changed 'strip' to 'trim'"), ("\\.(?:substring|substr)\\(", ".slice(", "Changed 'substring' to 'slice'"),
        ("(?m)^([ \\t]*)@\\w+\\s+(?=(?:var|let|private|public)\\b)", "$1", "Removed marks from another language"), ("(?m)^([ \\t]*)(?:private|public|export|static|final)\\s+(?=(?:var|let|fn|view|func|function|const)\\b)", "$1", "Removed words from another language"),
        ("(?<=[\\w)\\]])\\s+as\\s+(?:text|string|number|int|float|str|num|String|Int|Double)\\b(?!\\s*[.(])", "", "Removed 'as text', which Mellorix does not need"),
        // An input on the screen gives nothing back. Asking for something does.
        ("(=\\s*)ui\\.(?:input|prompt)\\(", "$1popups.prompt(", "Changed an input that should give an answer to popups.prompt"),
        // `view Row(item)` where the view should only be used.
        ("(?m)^([ \\t]+)view\\s+(\\w+\\([^\\n]*\\))[ \\t]*$", "$1$2", "Removed 'view' where a view is only used"),
        // These return a new list, so on a line of their own they would do nothing.
        ("(?m)^([ \\t]*)(\\w+)\\.(sort|reverse|filter|map|concat)\\((.*)\\)[ \\t]*$", "$1$2 = $2.$3($4)", "Kept the result of sort, filter and similar calls"),
    ]

    /// Splits off strings and comments, so only real code is rewritten.
    private static func translate(_ source: String, _ note: (String) -> Void) -> String {
        let c = Array(source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\""))
        var code = "", kept: [String] = [], i = 0
        func keep(_ s: String) { code += "\u{E000}\(kept.count)\u{E001}"; kept.append(s) }
        while i < c.count {
            let start = i
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count, c[i] != "\n" { i += 1 }
                keep(String(c[start..<i]))
            } else if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                i += 2
                while i < c.count, !(c[i] == "*" && i + 1 < c.count && c[i + 1] == "/") { i += 1 }
                if i < c.count { i += 2; keep(String(c[start..<i])) } else {
                    // Never closed, so only this line can be meant.
                    i = start
                    while i < c.count, c[i] != "\n" { i += 1 }
                    keep("//" + String(c[(start + 2)..<max(start + 2, i)]))
                    note("Closed a comment that was left open")
                }
            } else if c[i] == "<", c[i...].starts(with: Array("<!--")) {
                while i < c.count, !c[i...].starts(with: Array("-->")) { i += 1 }
                i = min(c.count, i + 3)
                keep(String(c[start..<i]).replacingOccurrences(of: "<!--", with: "").replacingOccurrences(of: "-->", with: "").components(separatedBy: "\n").map { "// " + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
                note("Changed comments to start with //")
            } else if c[i] == "#" {
                var n = i + 1
                while n < c.count, c[n].isHexDigit { n += 1 }
                let before = code.reversed().first { !$0.isWhitespace || $0 == "\n" }
                if [3, 6, 8].contains(n - i - 1), n >= c.count || !c[n].isLetter, let before, "(,:=[?".contains(before) {
                    i = n
                    keep("\"" + String(c[start..<n]) + "\"")
                    note("Put quotes around a color")
                } else {
                    while i < c.count, c[i] != "\n" { i += 1 }
                    keep("//" + String(c[(start + 1)..<i]))
                    note("Changed comments to start with //")
                }
            } else if c[i] == "-", i + 2 < c.count, c[i + 1] == "-", c[i + 2] == " ", code.reversed().first(where: { $0 != " " && $0 != "\t" }) ?? "\n" == "\n" {
                while i < c.count, c[i] != "\n" { i += 1 }
                keep("//" + String(c[(start + 2)..<i]))
                note("Changed comments to start with //")
            } else if c[i] == "\"", i + 2 < c.count, c[i + 1] == "\"", c[i + 2] == "\"" {
                i += 3
                while i < c.count, !(c[i] == "\"" && i + 2 < c.count && c[i + 1] == "\"" && c[i + 2] == "\"") { i += 1 }
                i = min(c.count, i + 3)
                keep(String(c[start..<i]))
            } else if c[i] == "\"" || c[i] == "'" || c[i] == "`" {
                let q = c[i]
                var depth = 0
                i += 1
                while i < c.count, depth > 0 || c[i] != q, q == "`" || c[i] != "\n" {
                    if c[i] == "\\" { i += 1 } else if c[i] == "$", i + 1 < c.count, c[i + 1] == "{" { depth += 1; i += 1 } else if depth > 0, c[i] == "{" { depth += 1 } else if depth > 0, c[i] == "}" { depth -= 1 }
                    i += 1
                }
                let closed = i < c.count && c[i] == q
                i = min(c.count, closed ? i + 1 : i)
                var s = String(c[start..<i])
                if closed, q == "'" {
                    s = "\"" + s.dropFirst().dropLast().replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\"", with: "\\\"") + "\""
                    note("Changed 'single quotes' to \"double quotes\"")
                } else if closed, q == "`", s.contains("${"), !s.contains("\n"), !s.contains("\"") {
                    s = "\"" + s.dropFirst().dropLast() + "\""
                    note("Changed `backticks` with ${ } to \"double quotes\"")
                }
                keep(s)
            } else { code.append(c[i]); i += 1 }
        }
        // `{/* a comment */}` and `...` for "the rest goes here" come from other places too.
        for (p, r, why) in [("(?m)^([ \\t]*)\\{\\s*(\u{E000}\\d+\u{E001})\\s*\\}[ \\t]*$", "$1$2", "Took a comment out of its braces"), ("(?m)^[ \\t]*(?:\\.\\.\\.|…)[ \\t]*$", "", "Removed '...', where the model left something out"), ("\\*/", "", "Removed the end of a comment that never started")] + words {
            let new = code.replacingOccurrences(of: p, with: r, options: .regularExpression)
            if new != code { code = new; note(why) }
        }
        for (n, s) in kept.enumerated().reversed() { code = code.replacingOccurrences(of: "\u{E000}\(n)\u{E001}", with: s) }
        return code
    }

    // MARK: Mistakes the compiler points at

    private static func quoted(_ m: String) -> String? { m.split(separator: "'", omittingEmptySubsequences: false).dropFirst().first.map(String.init) }

    private static func repair(_ text: String, _ e: MLXError, _ note: (String) -> Void) -> String? {
        var lines = text.components(separatedBy: "\n")
        let at = min(max(0, e.line - 1), lines.count - 1), m = e.message, name = quoted(m) ?? ""
        func swap(_ i: Int, _ p: String, _ r: String) -> Bool {
            guard let found = lines[i].range(of: p, options: .regularExpression) else { return false }
            lines[i] = lines[i].replacingCharacters(in: found, with: lines[i][found].replacingOccurrences(of: p, with: r, options: .regularExpression))
            return true
        }
        let word = "(?<![\\w.])" + NSRegularExpression.escapedPattern(for: name) + "\\b"

        if m.hasPrefix("Add 'use ") {
            let api = String(name.dropFirst(4))
            if let u = lines.firstIndex(where: { $0.range(of: "^\\s*use\\s+\\w", options: .regularExpression) != nil }) { _ = swap(u, "^(\\s*use\\s+)", "$1\(api), ") } else { lines.insert("use \(api)", at: 0) }
            note("Added '\(api)' to the use line")
        } else if m.hasPrefix("There is no API called") {
            let left = lines[at].replacingOccurrences(of: "^\\s*use\\s+", with: "", options: .regularExpression).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0 != name }
            lines[at] = left.isEmpty ? "" : "use " + left.joined(separator: ", ")
            note("Removed '\(name)' from the use line. There is no such API")
        } else if m.contains("cannot change. Declare it with 'var'") || m.hasSuffix("needs a value") {
            let n = m.hasSuffix("needs a value") ? name.replacingOccurrences(of: "let ", with: "") : name
            // The declaration closest above the line that changes it.
            guard let d = lines[...at].lastIndex(where: { $0.range(of: "\\blet\\s+\(n)\\b", options: .regularExpression) != nil }) ?? lines.firstIndex(where: { $0.range(of: "\\blet\\s+\(n)\\b", options: .regularExpression) != nil }) else { return nil }
            _ = swap(d, "\\blet(\\s+\(n)\\b)", "var$1")
            note("Changed 'let \(n)' to 'var \(n)', because it changes")
        } else if m.contains("is already declared") {
            guard swap(at, "\\b(?:let|var)\\s+(\(name)\\s*=)", "$1") else { return nil }
            note("Removed a second declaration of '\(name)'")
        } else if m.hasPrefix("The "), m.contains(" API has no ") {
            let api = String(m.split(separator: " ")[1]), known = Array((APIRegistry.table[api] ?? [:]).keys) + Array((APIRegistry.constants[api] ?? [:]).keys)
            let same = ["label": "text", "heading": "title", "header": "title", "h1": "title", "textfield": "input", "textField": "input", "textInput": "input", "field": "input", "textarea": "editor", "list": "section", "vstack": "column", "hstack": "row", "zstack": "stack", "box": "card", "container": "column", "view": "column", "switch": "toggle", "checkbox": "toggle", "select": "picker", "dropdown": "picker", "separator": "divider", "space": "spacer", "loading": "spinner", "show": "run", "render": "run", "img": "image", "line": "divider",
                        "set": "every", "interval": "every", "setInterval": "every", "setTimeout": "after", "timeout": "after", "delay": "after", "vibrate": "haptic", "stop": "cancel", "clear": "cancel", "input": "prompt", "ask": "confirm", "message": "alert", "notify": "toast", "save": "write", "load": "read", "delete": "remove", "open": "read", "encode": "stringify", "decode": "parse", "choice": "pick", "choose": "pick", "range": "int", "integer": "int", "number": "int"]
            guard let right = same[name].flatMap({ known.contains($0) ? $0 : nil }) ?? closest(name, known), swap(at, "\\b\(api)\\s*\\.\\s*\(name)\\b", "\(api).\(right)") else { return nil }
            note("Changed \(api).\(name) to \(api).\(right)")
        } else if m.hasPrefix("Unknown name") {
            let isCall = text.range(of: "(?<![\\w.])\(name)\\s*\\(", options: .regularExpression) != nil
            // `alert("Hi")` for `popups.alert("Hi")`.
            if isCall, let api = ["ui", "popups", "math", "system", "files", "gfx", "json", "random", "http", "time"].first(where: { APIRegistry.lookup($0, name) != nil || APIRegistry.lookup($0, name.lowercased()) != nil }) {
                let real = APIRegistry.lookup(api, name) != nil ? name : name.lowercased()
                guard swap(at, word + "\\s*\\(", "\(api).\(real)(") else { return nil }
                note("Changed \(name) to \(api).\(real)")
                return lines.joined(separator: "\n")
            }
            // A color, symbol or other word that should be in quotes.
            if lines[at].range(of: "\\b(?:color|bg|weight|align|kind|keyboard|style|symbol|fit)\\s*:\\s*\(name)\\b(?!\\s*[.(\\[])", options: .regularExpression) != nil, matches("(?:let|var)\\s+(\(name))\\b", text).isEmpty {
                guard swap(at, "(:\\s*)\(name)\\b", "$1\"\(name)\"") else { return nil }
                note("Put quotes around '\(name)'")
                return lines.joined(separator: "\n")
            }
            let after = (lines.lastIndex { $0.range(of: "^\\s*(use|import)\\b", options: .regularExpression) != nil } ?? -1) + 1
            let assigned = text.range(of: "(?m)(?<![\\w.])\(name)\\s*[-+*/]?=[^=>]", options: .regularExpression) != nil
            let inner = lines.indices.filter { lines[$0].range(of: "^\\s+(?:let|var)\\s+\(name)\\s*=", options: .regularExpression) != nil }
            let declared = matches("(?:let|var|fn|view|type)\\s+(\\w+)", text).filter { $0 != name }
            if !inner.isEmpty {
                // Declared inside one function and used in another, so it has to live outside both.
                let value = startValue(name, text)
                for i in inner { _ = swap(i, "\\b(?:let|var)\\s+(\(name)\\s*=)", "$1") }
                lines.insert("var \(name) = \(value)", at: after)
                note("Moved '\(name)' to the top, because more than one part uses it")
            } else if !assigned, name.count > 3, let right = closest(name, declared), swap(at, word, right) {
                note("Changed '\(name)' to '\(right)'")
            } else if isCall {
                lines.append("\nfn \(name)() { popups.toast(\"\(name) is missing from this program\") }")
                note("⚠️ The program uses '\(name)', but the model never wrote it. That part does nothing yet")
            } else {
                lines.insert("var \(name) = \(startValue(name, text))", at: after)
                note(assigned ? "Declared '\(name)' with var" : "⚠️ '\(name)' was used but never given a value, so it starts as \(startValue(name, text))")
            }
        } else if m.hasPrefix("Unexpected character"), !name.isEmpty, let i = lines[at].range(of: name) {
            lines[at].removeSubrange(i)
            note("Removed a stray '\(name)'")
        } else if m.hasPrefix("Expected a new line"), let i = lines[at].range(of: "\\s*;\\s*$", options: .regularExpression) {
            lines[at].removeSubrange(i)
        } else if m.contains("is never closed with '}'") || (m.hasSuffix("the end of the file") && m.hasPrefix("Expected")) {
            guard let tokens = try? Lexer.lex(text, file: "") else { return nil }
            var open: [String] = []
            for t in tokens { if case .op(let o) = t.tok { if ["{", "(", "["].contains(o) { open.append(o) } else if ["}", ")", "]"].contains(o) { _ = open.popLast() } } }
            guard !open.isEmpty, open.count < 12 else { return nil }
            note("Closed brackets that were left open at the end")
            return text + "\n" + open.reversed().map { ["{": "}", "(": ")", "[": "]"][$0]! }.joined() + "\n"
        } else { return nil }
        return lines.joined(separator: "\n")
    }

    /// A sensible first value for a variable, from how the program uses it.
    private static func startValue(_ n: String, _ text: String) -> String {
        func has(_ p: String) -> Bool { text.range(of: p.replacingOccurrences(of: "NAME", with: "(?<![\\w.])\(n)\\b"), options: .regularExpression) != nil }
        if let m = groups("(?<![\\w.])\(n)\\s*=\\s*(\"[^\"$]*\"|-?\\d+(?:\\.\\d+)?|true|false|\\[\\]|\\{\\})\\s*(?:\\n|\\}|$)", text).first { return m[1] }
        if has("ui\\.(input|editor)\\(NAME") || has("NAME\\s*\\.\\s*(trim|upper|lower|split|startsWith|endsWith)\\b") || has("NAME\\s*[=!]=\\s*\"") { return "\"\"" }
        if has("NAME\\s*\\.\\s*(push|length|map|filter|find|removeAt|sort|sum|join|first|last|contains|slice|some|every|each)\\b") || has("\\bin\\s+NAME") { return "[]" }
        if has("ui\\.toggle\\(NAME") || has("!NAME") || has("\\bif\\s+NAME\\s*(\\{|&&|\\|\\||and|or)") || has("NAME\\s*\\?[^?.]") { return "false" }
        if has("NAME\\s*(\\+=|-=|\\*|/|<|>|%|-)") || has("[-*/<>+]\\s*NAME") || has("ui\\.(slider|progress)\\(NAME") { return "0" }
        if has("NAME\\s*(\\.\\w|\\[)") { return "{}" }
        return "null"
    }

    private static func groups(_ p: String, _ s: String) -> [[String]] {
        let ns = s as NSString
        return (try? NSRegularExpression(pattern: p))?.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) } } ?? []
    }
    private static func matches(_ p: String, _ s: String) -> [String] {
        let ns = s as NSString
        return (try? NSRegularExpression(pattern: p))?.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) } ?? []
    }

    /// The only candidate one or two letters away, or nil if none or several fit.
    static func closest(_ s: String, _ options: [String]) -> String? {
        let limit = s.count < 5 ? 1 : 2
        let near = Set(options).map { ($0, distance(s.lowercased(), $0.lowercased())) }.filter { $0.1 <= limit }.sorted { $0.1 < $1.1 }
        guard let first = near.first, near.count == 1 || near[1].1 > first.1 else { return nil }
        return first.0
    }
    private static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return max(x.count, y.count) }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let up = row[j]
                row[j] = min(up + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = up
            }
        }
        return row[y.count]
    }

    /// A program that describes its screen in a view but never shows it.
    private static func missingRun(_ text: String) -> String? {
        guard text.range(of: "\\bui\\.run\\b", options: .regularExpression) == nil, text.contains("ui.screen") else { return nil }
        let views = matches("(?m)^view\\s+(\\w+)\\s*(?:\\(\\s*\\))?\\s*\\{", text)
        return views.first { ["Main", "App", "Home", "Root", "MainView", "Screen"].contains($0) } ?? (views.count == 1 ? views[0] : nil)
    }
}
