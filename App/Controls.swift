import SwiftUI

/// A program's value for a control, and how much input it had seen when it chose it. Controls watch this pair and
/// read it from the closure's parameter: SwiftUI runs `onChange` closures with the previous view's properties, so
/// reading `node` there would give the value from one frame ago.
private struct Told<T: Equatable>: Equatable { let value: T, handled: Int }

/// Text being typed travels to the program and comes back in a later frame. The program's value replaces what is
/// in the field only once the program has dealt with everything typed so far, so newer letters are never undone.
struct FieldView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel
    @State private var text = ""
    @State private var known = ""      // What the program has been told.
    @State private var lastInput = 0
    @FocusState private var focused: Bool

    private var value: String { node.text("value") ?? "" }

    var body: some View {
        let plain = node.flag("plain"), glass = node.flag("glass")
        HStack(spacing: 8) {
            if let s = node.text("symbol") { Image(systemName: symbol(s)).foregroundColor(glass ? .white.opacity(0.7) : .secondary) }
            Group {
                if node.flag("secure") { SecureField("", text: $text, prompt: prompt(glass)) } else { TextField("", text: $text, prompt: prompt(glass)) }
            }
            .font(os.font(node.num("size") ?? 16, nil, mono: node.flag("mono")))
            .foregroundColor(glass ? .white : os.color(node.text("color")) ?? .primary)
            .focused($focused)
            .keyboardType(keyboard)
            .textInputAutocapitalization(literal ? .never : .sentences)
            .autocorrectionDisabled(literal)
            .submitLabel(node.handlers["onSubmit"] == nil ? .done : .go)
            .onSubmit {
                tell(text) // Return can arrive before the last letter was reported.
                window.send(node, "onSubmit")
                if node.text("keyboard") == "code" { focused = true }
            }
            if !text.isEmpty, !plain, focused {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }.buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, plain ? 0 : 12)
        .padding(.vertical, plain ? 0 : 10)
        .frame(maxWidth: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: max(8, os.radius - 2), style: .continuous)
            if glass { shape.fill(.ultraThinMaterial) } else if !plain { shape.fill(Color(uiColor: .tertiarySystemFill)) }
        }
        .onAppear { known = value; text = value; if node.flag("focus") { focused = true } }
        .onChange(of: text) { tell($0) }
        .onChange(of: Told(value: value, handled: node.handled)) { now in
            guard text == known, now.handled >= lastInput, now.value != text else { return }
            known = now.value
            text = now.value
        }
    }
    private func tell(_ new: String) {
        guard new != known else { return }
        known = new
        lastInput = window.send(node, "onChange", [.str(new)])
    }
    private var literal: Bool { ["url", "email", "code", "number"].contains(node.text("keyboard") ?? "") || node.flag("secure") }
    private var keyboard: UIKeyboardType {
        switch node.text("keyboard") {
        case "number": return .decimalPad
        case "url": return .webSearch
        case "email": return .emailAddress
        case "code": return .asciiCapable
        default: return .default
        }
    }
    private func prompt(_ glass: Bool) -> Text { Text(node.text("placeholder") ?? "").foregroundColor(glass ? .white.opacity(0.6) : .secondary) }
}

struct SwitchView: View {
    let node: ViewNode
    let window: GridWindow
    @State private var on = false
    @State private var lastInput = 0
    var body: some View {
        Toggle(node.text("label") ?? "", isOn: Binding(get: { on }, set: { on = $0; lastInput = window.send(node, "onChange", [.bool($0)]) }))
            .modifier(HideLabel(on: node.text("label") == nil))
            .onAppear { on = node.flag("value") }
            .onChange(of: Told(value: node.flag("value"), handled: node.handled)) { if $0.handled >= lastInput { on = $0.value } }
    }
    private struct HideLabel: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View { if on { content.labelsHidden() } else { content } }
    }
}

struct SliderView: View {
    let node: ViewNode
    let window: GridWindow
    @State private var value = 0.0
    @State private var dragging = false
    @State private var lastInput = 0
    var body: some View {
        let lo = node.num("min") ?? 0, hi = max(lo + 0.0001, node.num("max") ?? 1), step = max(0.0001, node.num("step") ?? 0.01)
        Slider(value: Binding(get: { max(lo, min(hi, value)) }, set: { v in
            // Rounded so steps like 0.05 do not pick up floating point dust.
            let clean = (v * 10000).rounded() / 10000
            if clean != value { value = clean; lastInput = window.send(node, "onChange", [.num(clean)]) }
        }), in: lo...hi, step: min(step, hi - lo)) { dragging = $0 }
            .onAppear { value = node.num("value") ?? lo }
            .onChange(of: Told(value: node.num("value") ?? lo, handled: node.handled)) { if !dragging, $0.handled >= lastInput { value = $0.value } }
    }
}

struct PickerView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel

    private var options: [(JSON, String)] {
        (node.props["options"]?.array ?? []).map { o in
            if o.object != nil { return (o["value"], o["label"].string ?? o["value"].string ?? "") }
            return (o, o.string ?? o.number.map(formatNumber) ?? "")
        }
    }
    var body: some View {
        let list = options, at = list.firstIndex { $0.0 == node.props["value"] ?? .null }
        let choice = Binding(get: { at ?? -1 }, set: { i in if i >= 0, i < list.count { window.send(node, "onChange", [list[i].0]) } })
        if node.text("style") == "segments" {
            Picker("", selection: choice) { ForEach(list.indices, id: \.self) { Text(list[$0].1).tag($0) } }.pickerStyle(.segmented).labelsHidden()
        } else {
            Menu {
                Picker("", selection: choice) { ForEach(list.indices, id: \.self) { Text(list[$0].1).tag($0) } }
            } label: {
                HStack(spacing: 4) {
                    Text(at.map { list[$0].1 } ?? "Choose").font(os.font(15)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                }
            }
        }
    }
}

struct DateView: View {
    let node: ViewNode
    let window: GridWindow
    var body: some View {
        let mode = node.text("mode") ?? "both"
        let when = Binding<Date>(get: { Date(timeIntervalSince1970: (node.num("value") ?? 0) / 1000) }, set: { window.send(node, "onChange", [.num(($0.timeIntervalSince1970 * 1000).rounded())]) })
        let parts: DatePickerComponents = mode == "date" ? .date : mode == "time" ? .hourAndMinute : [.date, .hourAndMinute]
        if node.flag("wheel") { DatePicker("", selection: when, displayedComponents: parts).datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity) } else { DatePicker("", selection: when, displayedComponents: parts).labelsHidden() }
    }
}

struct TabsView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array((node.props["items"]?.array ?? []).enumerated()), id: \.offset) { _, t in
                let on = t["value"] == node.props["value"] ?? .null
                Button { window.send(node, "onChange", [t["value"]]) } label: {
                    VStack(spacing: 3) {
                        if let s = t["symbol"].string { Image(systemName: symbol(s)).font(.system(size: 21)) }
                        Text(t["label"].string ?? "").font(os.font(11, "medium")).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 7).contentShape(Rectangle())
                    .foregroundColor(on ? os.accent : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct PictureView: View {
    let node: ViewNode
    let window: GridWindow
    @State private var zoom: CGFloat = 1
    @State private var kept: CGFloat = 1

    var body: some View {
        let cover = node.text("fit") == "cover", thumb = node.flag("thumb")
        let base = GridImage(src: node.text("src") ?? "", cover: cover, maxPixels: thumb ? 420 : 2400)
        if node.flag("zoom") {
            base.frame(maxWidth: .infinity, maxHeight: .infinity).scaleEffect(zoom).contentShape(Rectangle())
                .gesture(MagnificationGesture().onChanged { zoom = max(1, min(6, kept * $0)) }.onEnded { _ in kept = zoom })
                .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { v in
                    if zoom < 1.05, abs(v.translation.width) > abs(v.translation.height) { window.send(node, "onSwipe", [v.translation.width < 0 ? "left" : "right"]) }
                })
                .onTapGesture(count: 2) { withAnimation { zoom = zoom > 1 ? 1 : 2.5; kept = zoom } }
        } else { base }
    }
}

/// Plays back the drawing commands a canvas recorded.
struct CanvasView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel
    @State private var down = false

    var body: some View {
        let w = max(1, node.num("width") ?? 300), h = max(1, node.num("height") ?? 300)
        GeometryReader { g in
            let scale = g.size.width / w
            Canvas { c, _ in
                c.scaleBy(x: scale, y: scale)
                for cmd in node.props["commands"]?.array ?? [] { draw(cmd, &c, w, h) }
            }
            .contentShape(Rectangle())
            .modifier(Touch(on: node.handlers["onTouch"] != nil, down: $down) { type, p in
                window.send(node, "onTouch", [["type": .str(type), "x": .num(p.x / scale), "y": .num(p.y / scale)]])
            })
        }
        .aspectRatio(w / h, contentMode: .fit)
        .frame(maxWidth: w)
        .frame(maxWidth: node.text("width") == "fill" ? .infinity : nil)
        .accessibilityLabel(node.text("label") ?? "Drawing")
    }

    private struct Touch: ViewModifier {
        let on: Bool
        @Binding var down: Bool
        let send: (String, CGPoint) -> Void
        func body(content: Content) -> some View {
            if on {
                content.gesture(DragGesture(minimumDistance: 0).onChanged { send(down ? "move" : "down", $0.location); down = true }.onEnded { send("up", $0.location); down = false })
            } else { content }
        }
    }

    private func draw(_ o: JSON, _ c: inout GraphicsContext, _ w: Double, _ h: Double) {
        func n(_ k: String, _ d: Double = 0) -> Double { let v = o[k].number ?? d; return v.isFinite ? max(-1e6, min(1e6, v)) : d }
        let color = GraphicsContext.Shading.color(os.color(o["color"].string) ?? .primary)
        func paint(_ p: Path) {
            if let s = o["stroke"].number { c.stroke(p, with: color, style: StrokeStyle(lineWidth: s, lineCap: .round, lineJoin: .round)) } else { c.fill(p, with: color) }
        }
        switch o["op"].string {
        case "clear": c.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: color)
        case "rect": paint(Path(roundedRect: CGRect(x: n("x"), y: n("y"), width: max(0, n("width")), height: max(0, n("height"))), cornerRadius: max(0, n("radius"))))
        case "circle": let r = max(0, n("radius")); paint(Path(ellipseIn: CGRect(x: n("x") - r, y: n("y") - r, width: r * 2, height: r * 2)))
        case "line":
            var p = Path()
            p.move(to: CGPoint(x: n("x1"), y: n("y1")))
            p.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
            c.stroke(p, with: color, style: StrokeStyle(lineWidth: n("width", 1), lineCap: .round))
        case "path":
            var p = Path()
            for (i, pt) in (o["points"].array ?? []).enumerated() {
                let q = CGPoint(x: pt.array?.first?.number ?? 0, y: pt.array?.last?.number ?? 0)
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
            if o["closed"].bool == true { p.closeSubpath() }
            paint(p)
        case "arc":
            var p = Path()
            let center = CGPoint(x: n("x"), y: n("y"))
            if o["stroke"].isNull { p.move(to: center) }
            p.addArc(center: center, radius: max(0, n("radius")), startAngle: .degrees(n("start")), endAngle: .degrees(n("end")), clockwise: false)
            paint(p)
        case "text":
            let t = c.resolve(Text(o["value"].string ?? o["value"].number.map(formatNumber) ?? "").font(os.font(n("size", 16) / os.number("accessibility.textScale"), o["weight"].string)).foregroundColor(os.color(o["color"].string) ?? .primary))
            let a = o["align"].string
            c.draw(t, at: CGPoint(x: n("x"), y: n("y")), anchor: a == "center" ? .center : a == "right" ? .trailing : .leading)
        case "gradient":
            let r = CGRect(x: n("x"), y: n("y"), width: max(0, n("width")), height: max(0, n("height")))
            c.fill(Path(r), with: .linearGradient(Gradient(colors: [os.color(o["from"].string) ?? .clear, os.color(o["to"].string) ?? .clear]), startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY)))
        case "image":
            if let i = os.images.cached(o["src"].string ?? "", os.kernel) { c.draw(Image(uiImage: i), in: CGRect(x: n("x"), y: n("y"), width: max(0, n("width")), height: max(0, n("height")))) }
        default: break
        }
    }
}
