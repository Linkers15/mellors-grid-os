import Foundation

/// Fixes the mistakes AI models and newcomers make most: words from other languages, a missing `use`, a `let`
/// that changes. It only makes changes that have one sensible meaning, and says what it did. Mistakes in what a
/// program does are left alone.
enum Repair {
    struct Result { let source: String; let changes: [String]; let error: MLXError? }

    /// Finds the code in an AI model's answer, which may talk before and after it and forget a ``` mark.
    static func extract(_ answer: String) -> String {
        let text = answer.replacingOccurrences(of: "\r\n", with: "\n"), parts = text.components(separatedBy: "```")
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
        var text = translate(source, note)
        var last: MLXError?, seen: Set<String> = []
        for _ in 0..<60 {
            do {
                _ = try Parser.parse(text, file: file)
                last = nil
                break
            } catch let e as MLXError {
                last = e
                guard seen.insert(text).inserted, let next = repair(text, e, note), next != text else { break }
                text = next
            } catch { break }
        }
        if last == nil, let main = missingRun(text) { text += "\nui.run(\(main))\n"; note("Added ui.run(\(main)), which shows the app") }
        return Result(source: text, changes: changes, error: last)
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
                i = min(c.count, i + 2)
                keep(String(c[start..<i]))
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
        for (p, r, why) in words {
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
            if text.range(of: "(?m)^\\s*\(name)\\s*[-+*/]?=[^=]", options: .regularExpression) != nil {
                let after = (lines.lastIndex { $0.range(of: "^\\s*(use|import)\\b", options: .regularExpression) != nil } ?? -1) + 1
                lines.insert("var \(name) = null", at: after)
                note("Declared '\(name)' with var")
            } else {
                // A misspelling of something the program declares.
                let declared = matches("(?:let|var|fn|view|type)\\s+(\\w+)", text)
                guard name.count > 3, let right = closest(name, declared), swap(at, word, right) else { return nil }
                note("Changed '\(name)' to '\(right)'")
            }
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
