import SwiftUI

/// The multi-line editor behind `ui.editor` and `ui.code`.
struct EditorView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel

    var body: some View {
        let code = node.kind == "code"
        TextArea(value: node.text("value") ?? "", code: code, highlight: code && !node.flag("plain"), readonly: node.flag("readonly"), focus: node.flag("focus"), errorLine: node.num("errorLine")?.safeInt,
                 size: (code ? os.number("developer.fontSize") : 17) * os.number("accessibility.textScale"), tab: Int(os.number("developer.tabWidth")), numbers: code && os.flag("developer.lineNumbers")) { window.send(node, "onChange", [.str($0)]) }
            .overlay(alignment: .topLeading) {
                if let p = node.text("placeholder"), (node.text("value") ?? "").isEmpty { Text(p).font(os.font(17)).foregroundColor(.secondary).padding(.horizontal, 17).padding(.vertical, 12).allowsHitTesting(false) }
            }
            .frame(minHeight: 120)
    }
}

struct TextArea: UIViewRepresentable {
    let value: String
    let code: Bool, highlight: Bool, readonly: Bool, focus: Bool
    let errorLine: Int?
    let size: Double
    let tab: Int
    let numbers: Bool
    let changed: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> NumberedTextView {
        let v = NumberedTextView()
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.alwaysBounceVertical = true
        v.keyboardDismissMode = .interactive
        if code {
            v.autocorrectionType = .no
            v.autocapitalizationType = .none
            v.smartQuotesType = .no
            v.smartDashesType = .no
            v.smartInsertDeleteType = .no
            v.spellCheckingType = .no
            if !readonly { v.inputAccessoryView = context.coordinator.keyBar(v) }
        }
        v.text = value
        if focus { DispatchQueue.main.async { v.becomeFirstResponder() } }
        return v
    }

    func updateUIView(_ v: NumberedTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        v.isEditable = !readonly
        let font: UIFont = code ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
        let restyle = c.styled != value || c.size != size
        if v.text != value {
            // The same echo rule as single-line fields: only a value the program chose replaces what is typed.
            if let i = c.sent.firstIndex(of: value) { c.sent.removeFirst(i + 1) } else {
                c.sent = []
                let at = v.selectedRange
                v.text = value
                v.selectedRange = NSRange(location: min(at.location, (value as NSString).length), length: 0)
            }
        } else { c.sent = [] }
        v.numbers = numbers
        v.errorLine = errorLine
        v.numberFont = .monospacedDigitSystemFont(ofSize: size * 0.8, weight: .regular)
        v.textContainerInset = UIEdgeInsets(top: 12, left: numbers ? CGFloat(size * 2.6) : 12, bottom: 40, right: 12)
        if restyle {
            c.size = size
            c.style(v, font)
        }
        v.setNeedsDisplay()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TextArea?
        var sent: [String] = []
        var styled: String?
        var size = 0.0

        func textViewDidChange(_ v: UITextView) {
            guard let parent else { return }
            let t = v.text ?? ""
            sent.append(t)
            style(v, v.font ?? .systemFont(ofSize: parent.size))
            parent.changed(t)
        }
        func scrollViewDidScroll(_ s: UIScrollView) { s.setNeedsDisplay() }

        /// Return keeps the indentation of the line above, one step deeper after `{`.
        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", let parent, parent.code else { return true }
            let all = (v.text ?? "") as NSString
            let start = all.lineRange(for: NSRange(location: range.location, length: 0)).location
            let before = all.substring(with: NSRange(location: start, length: range.location - start))
            var indent = String(before.prefix { $0 == " " })
            if let last = before.trimmingCharacters(in: .whitespaces).last, "{([".contains(last) { indent += String(repeating: " ", count: parent.tab) }
            v.insertText("\n" + indent)
            return false
        }

        func keyBar(_ v: UITextView) -> UIView {
            let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 42))
            scroll.backgroundColor = .secondarySystemBackground
            scroll.autoresizingMask = .flexibleWidth
            scroll.showsHorizontalScrollIndicator = false
            var x: CGFloat = 4
            for key in ["⇥", "{", "}", "(", ")", "[", "]", "\"", "=>", "=", ":", ",", ".", "$", "!", "&&", "||", "<", ">", "⌄"] {
                let b = UIButton(type: .system, primaryAction: UIAction(title: key) { [weak v, weak self] _ in
                    switch key {
                    case "⇥": v?.insertText(String(repeating: " ", count: self?.parent?.tab ?? 4))
                    case "⌄": v?.resignFirstResponder()
                    default: v?.insertText(key)
                    }
                })
                b.titleLabel?.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
                b.frame = CGRect(x: x, y: 0, width: 42, height: 42)
                scroll.addSubview(b)
                x += 44
            }
            scroll.contentSize = CGSize(width: x, height: 42)
            return scroll
        }

        private static let apiPattern = "\\b(" + (APIRegistry.names.sorted() + APIRegistry.coreNames).joined(separator: "|") + ")(?=\\.)"
        private static let patterns: [(String, UIColor)] = [
            ("\\b\\d[\\d_]*(\\.\\d+)?\\b", .systemOrange),
            ("\\b(let|var|fn|view|type|if|else|for|in|while|match|return|break|continue|try|catch|finally|throw|use|import|as|is|and|or|not)\\b", .systemPink),
            ("\\b(true|false|null|self)\\b", .systemPurple),
            (apiPattern, .systemTeal),
            ("\\.[A-Za-z_]\\w*(?=\\()", .systemBlue),
            ("\"(\\\\.|[^\"\\\\\\n])*\"|`[^`]*`", .systemGreen),
            ("(?<!:)//[^\\n]*", .systemGray),
        ]
        private static let rules: [(NSRegularExpression, UIColor)] = patterns.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

        func style(_ v: UITextView, _ font: UIFont) {
            let text = v.text ?? "", all = NSRange(location: 0, length: (text as NSString).length)
            styled = text
            // Marked text belongs to an input method that is still composing a character.
            guard v.markedTextRange == nil else { return }
            v.textStorage.beginEditing()
            v.textStorage.setAttributes([.font: font, .foregroundColor: UIColor.label], range: all)
            if parent?.highlight ?? false, all.length < 60_000 {
                for (r, c) in Coordinator.rules { r.enumerateMatches(in: text, range: all) { m, _, _ in if let m { v.textStorage.addAttribute(.foregroundColor, value: c, range: m.range) } } }
            }
            v.textStorage.endEditing()
            v.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
        }
    }
}

final class NumberedTextView: UITextView {
    var numbers = false
    var errorLine: Int?
    var numberFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init() {
        // The older layout system gives exact line positions, which the numbers need.
        let storage = NSTextStorage(), layout = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        box.widthTracksTextView = true
        layout.addTextContainer(box)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: box)
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard numbers else { return }
        let text = (self.text ?? "") as NSString
        let visible = layoutManager.glyphRange(forBoundingRect: bounds.offsetBy(dx: 0, dy: -textContainerInset.top), in: textContainer)
        let chars = layoutManager.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        var line = 1
        text.enumerateSubstrings(in: NSRange(location: 0, length: min(chars.location, text.length)), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        func number(_ y: CGFloat, _ height: CGFloat) {
            let bad = line == errorLine
            if bad { UIColor.systemRed.withAlphaComponent(0.15).setFill(); UIRectFillUsingBlendMode(CGRect(x: 0, y: y, width: bounds.width, height: height), .normal) }
            let s = "\(line)" as NSString, a: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: bad ? UIColor.systemRed : UIColor.tertiaryLabel]
            s.draw(at: CGPoint(x: textContainerInset.left - 6 - s.size(withAttributes: a).width, y: y + (height - numberFont.lineHeight) / 2), withAttributes: a)
        }
        var at = text.lineRange(for: NSRange(location: min(chars.location, text.length), length: 0)).location
        while at < text.length, at <= NSMaxRange(chars) {
            let range = text.lineRange(for: NSRange(location: at, length: 0))
            let r = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: at), effectiveRange: nil)
            number(r.minY + textContainerInset.top, r.height)
            line += 1
            at = NSMaxRange(range)
        }
        let extra = layoutManager.extraLineFragmentRect
        if at >= text.length, extra.height > 0 { number(extra.minY + textContainerInset.top, extra.height) }
    }
}
