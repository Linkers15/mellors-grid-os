import SwiftUI

private struct Kid: Identifiable { let id: String; let node: ViewNode }

/// Children with stable identities. Repeated keys are numbered so SwiftUI never sees the same one twice.
private func kids(_ n: ViewNode) -> [Kid] {
    var seen: [String: Int] = [:]
    return n.children.map { c in
        let count = seen[c.key, default: 0]
        seen[c.key] = count + 1
        return Kid(id: count == 0 ? c.key : "\(c.key)#\(count)", node: c)
    }
}

/// Draws one Mellorix element and everything inside it.
struct NodeView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel

    private var n: ViewNode { node }
    private func send(_ e: String, _ a: JSON...) { window.send(node, e, a) }
    private func color(_ k: String) -> Color? { os.color(n.text(k)) }
    private var gap: CGFloat? { n.num("gap").map { CGFloat($0) } }

    var body: some View {
        styled(element)
    }

    @ViewBuilder private var children: some View { ForEach(kids(n)) { NodeView(node: $0.node, window: window) } }

    // MARK: Elements

    @ViewBuilder private var element: some View {
        switch n.kind {
        case "screen": ScreenView(node: n, window: window) { children }
        case "column": VStack(alignment: horizontal, spacing: gap ?? 8) { children }
        case "row": HStack(alignment: n.text("align") == "top" ? .top : .center, spacing: gap ?? 8) { children }
        case "stack": ZStack(alignment: alignment) { children }
        case "scroll": scroll
        case "grid":
            let count = Int(max(1, min(20, n.num("columns") ?? 2)))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap ?? 8), count: count), spacing: gap ?? 8) { children }
        case "section": SectionView(node: n, window: window)
        case "card": VStack(alignment: horizontal, spacing: gap ?? 8) { children }
        case "text": text(n.text("value") ?? "", size: 16)
        case "title": Text(n.text("value") ?? "").font(os.font(n.num("size") ?? 24, "bold")).foregroundColor(color("color") ?? .primary)
        case "markdown": MarkdownView(source: n.text("value") ?? "")
        case "button": button
        case "item": ItemView(node: n, window: window) { children }
        case "image": PictureView(node: n, window: window)
        case "icon": Image(systemName: symbol(n.text("name") ?? "")).font(os.font(n.num("size") ?? 18)).foregroundColor(color("color") ?? .primary)
        case "appIcon": appIcon
        case "input": FieldView(node: n, window: window)
        case "editor", "code": EditorView(node: n, window: window)
        case "toggle": SwitchView(node: n, window: window)
        case "slider": SliderView(node: n, window: window)
        case "picker": PickerView(node: n, window: window)
        case "date": DateView(node: n, window: window)
        case "tabs": TabsView(node: n, window: window)
        case "progress": ProgressView(value: max(0, min(1, n.num("value") ?? 0)))
        case "spinner": ProgressView().frame(maxWidth: .infinity).padding()
        case "spacer": if let s = n.num("size") { Color.clear.frame(width: CGFloat(s), height: CGFloat(s)) } else { Spacer(minLength: 0) }
        case "divider": Divider()
        case "empty": empty
        case "canvas": CanvasView(node: n, window: window)
        case "web": WebNodeView(node: n, window: window)
        case "camera": CameraNodeView(node: n)
        case "failure":
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundColor(.orange)
                Text("\(window.process.name) has a problem").font(.headline)
                Text(n.text("text") ?? "").font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                Button("Close") { window.process.kill() }.buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default: EmptyView()
        }
    }

    private var horizontal: HorizontalAlignment {
        switch n.text("align") {
        case "center": return .center
        case "right": return .trailing
        default: return .leading
        }
    }
    private var alignment: Alignment {
        switch n.text("align") {
        case "left": return .leading
        case "right": return .trailing
        case "top": return .top
        case "bottom": return .bottom
        default: return .center
        }
    }

    private func text(_ s: String, size: Double) -> some View {
        Text(s)
            .font(os.font(n.num("size") ?? size, n.text("weight"), mono: n.flag("mono")))
            .italic(n.flag("italic"))
            .strikethrough(n.flag("strike"))
            .foregroundColor(color("color") ?? .primary)
            .multilineTextAlignment(n.text("align") == "center" ? .center : n.text("align") == "right" ? .trailing : .leading)
            .lineLimit(n.num("lines").map { max(1, $0.safeInt) })
            .fixedSize(horizontal: false, vertical: n.num("lines") == nil)
            .modifier(Selectable(on: n.flag("select")))
    }

    @ViewBuilder private var scroll: some View {
        if n.flag("horizontal") {
            ScrollView(.horizontal, showsIndicators: false) { children }
        } else {
            ScrollViewReader { r in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { children; Color.clear.frame(height: 1).id("end") }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { if n.flag("bottom") { r.scrollTo("end") } }
                .onChange(of: window.tick) { _ in if n.flag("bottom") { r.scrollTo("end") } }
            }
        }
    }

    private var button: some View {
        let kind = n.text("kind") ?? "filled", small = n.flag("small"), base = n.flag("danger") ? Color.red : color("color") ?? os.accent
        let label = n.text("label") ?? ""
        return Button { send("onTap") } label: {
            HStack(spacing: 6) {
                if let s = n.text("symbol") { Image(systemName: symbol(s)) }
                if !label.isEmpty { Text(label).lineLimit(1) }
            }
            .font(os.font(small ? 14 : 16, "semibold"))
            .frame(maxWidth: n.text("width") == "fill" ? .infinity : nil)
            .padding(.horizontal, kind == "plain" ? 6 : small ? 12 : 18)
            .padding(.vertical, kind == "plain" ? 6 : small ? 7 : 12)
            .foregroundColor(kind == "filled" || kind == "glass" ? .white : base)
            .background {
                let shape = RoundedRectangle(cornerRadius: small ? 10 : max(8, os.radius), style: .continuous)
                if kind == "filled" { shape.fill(base) } else if kind == "tinted" { shape.fill(base.opacity(0.16)) } else if kind == "glass" { shape.fill(.ultraThinMaterial) }
                if os.flag("accessibility.buttonShapes") { shape.stroke(base, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(n.flag("disabled"))
        .opacity(n.flag("disabled") ? 0.4 : 1)
        .accessibilityLabel(label.isEmpty ? n.text("symbol") ?? "Button" : label)
    }

    private var appIcon: some View {
        let size = n.num("size") ?? os.number("home.iconSize")
        return VStack(spacing: 6) {
            AppIcon(app: n.text("app") ?? "", size: size)
                .modifier(Placed(app: n.text("app") ?? "", on: size > 30 && window.process.appID == "grid.kernel.home"))
                .overlay(alignment: .topTrailing) {
                    if let b = n.num("badge"), b > 0 {
                        Text(b > 99 ? "99+" : formatNumber(b)).font(.system(size: 12, weight: .bold)).foregroundColor(.white).padding(.horizontal, 6).frame(minWidth: 21, minHeight: 21).background(Capsule().fill(.red)).offset(x: 8, y: -8)
                    }
                }
            if let l = n.text("label") { Text(l).font(os.font(12)).foregroundColor(.white).lineLimit(1).shadow(radius: 2) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(n.text("label") ?? os.kernel?.manifest(n.text("app") ?? "")?.name ?? "App")
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if let s = n.text("symbol") { Image(systemName: symbol(s)).font(.system(size: 42)).foregroundColor(.secondary) }
            if let t = n.text("title") { Text(t).font(os.font(18, "semibold")) }
            if let m = n.text("message") { Text(m).font(os.font(15)).foregroundColor(.secondary).multilineTextAlignment(.center) }
        }
        .padding(36)
        .frame(maxWidth: .infinity)
    }

    // MARK: Style that every element shares

    // Sizes are worked out first, with their types written down, to keep the compiler's work small.
    private func styled<V: View>(_ v: V) -> some View {
        let isCard = n.kind == "card", grow = n.flag("grow")
        let own = n.kind == "screen" || n.kind == "button" // These use color, width and bg themselves.
        let fill = n.text("width") == "fill" || (isCard && n.num("width") == nil)
        let radius: CGFloat = CGFloat(n.num("radius") ?? (isCard ? os.radius + 2 : 0))
        let padding: CGFloat = own ? 0 : CGFloat(n.num("padding") ?? (isCard ? 14 : 0))
        let margin: CGFloat = CGFloat(n.num("margin") ?? 0)
        let width: CGFloat? = own || n.kind == "canvas" ? nil : n.num("width").map { CGFloat(max(0, $0)) }
        let height: CGFloat? = n.kind == "canvas" ? nil : n.num("height").map { CGFloat(max(0, $0)) }
        let maxWidth: CGFloat? = grow || (fill && !own) ? .infinity : nil
        let maxHeight: CGFloat? = grow ? .infinity : nil
        let opacity: Double = own ? 1 : n.num("opacity") ?? 1
        let tappable = !own && n.kind != "item" && n.handlers["onTap"] != nil
        let framed = v.padding(padding)
            .frame(width: width, height: height, alignment: inner)
            .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: inner)
            .modifier(Square(on: n.flag("square")))
        let painted = framed
            .background { backdrop(own: own, card: isCard) }
            .modifier(Rounded(radius: radius, border: color("border")))
            .overlay { if os.flag("developer.bounds") { Rectangle().stroke(Color.pink.opacity(0.5), lineWidth: 0.5).allowsHitTesting(false) } }
            .opacity(opacity)
        return painted
            .modifier(Tappable(node: n, window: window, on: tappable))
            .modifier(Menued(node: n, window: window))
            .padding(margin)
    }
    private var inner: Alignment {
        switch n.kind {
        case "stack": return alignment
        case "text": return n.text("align") == nil ? .leading : alignment
        case "column": return Alignment(horizontal: horizontal, vertical: n.flag("grow") ? .top : .center)
        default: return Alignment(horizontal: horizontal, vertical: .center)
        }
    }
    @ViewBuilder private func backdrop(own: Bool, card: Bool) -> some View {
        if own { EmptyView() } else if n.flag("glass") && n.kind != "input" { Rectangle().fill(.ultraThinMaterial) } else if let g = gradient { g } else if let c = color("bg") { c } else if card { Color(uiColor: .secondarySystemGroupedBackground) }
    }
    private var gradient: LinearGradient? {
        let c = n.props["gradient"]?.strings.compactMap { os.color($0) } ?? []
        return c.count > 1 ? LinearGradient(colors: c, startPoint: .top, endPoint: .bottom) : nil
    }
}

private struct Selectable: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { if on { content.textSelection(.enabled) } else { content } }
}
private struct Square: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { if on { Color.clear.aspectRatio(1, contentMode: .fit).overlay { content }.clipped().contentShape(Rectangle()) } else { content } }
}
private struct Rounded: ViewModifier {
    let radius: CGFloat, border: Color?
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Clipping is skipped when it changes nothing, so badges and shadows can reach outside.
        if radius > 0 { content.clipShape(shape).overlay { if let border { shape.strokeBorder(border, lineWidth: 1.5) } } } else if let border { content.border(border) } else { content }
    }
}
struct Tappable: ViewModifier {
    let node: ViewNode, window: GridWindow, on: Bool
    func body(content: Content) -> some View {
        if on, node.flag("press") {
            Button { window.send(node, "onTap") } label: { content.contentShape(Rectangle()) }
                .buttonStyle(PressStyle())
                .accessibilityLabel(node.text("label") ?? "Button")
                .accessibilityIdentifier("press-" + (node.text("label") ?? ""))
        } else if on { content.contentShape(Rectangle()).onTapGesture { window.send(node, "onTap") }.accessibilityAddTraits(.isButton) } else { content }
    }
}
/// Shrinks and lights up under the finger.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.78 : 1)
            .background { Capsule().fill(Color.gray.opacity(configuration.isPressed ? 0.35 : 0)).scaleEffect(configuration.isPressed ? 1 : 0.4).padding(4) }
            .animation(.spring(response: 0.26, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
/// Remembers where an icon of the Home Screen is.
struct Placed: ViewModifier {
    let app: String, on: Bool
    @EnvironmentObject var os: OSModel
    func body(content: Content) -> some View {
        if on {
            content.background {
                GeometryReader { g in
                    let f = g.frame(in: .global)
                    Color.clear.onAppear { if os.front == nil { os.iconFrames[app] = f } }.onChange(of: f) { v in if os.front == nil { os.iconFrames[app] = v } }
                }
            }
        } else { content }
    }
}
struct Menued: ViewModifier {
    let node: ViewNode, window: GridWindow
    func body(content: Content) -> some View {
        if let m = node.props["menu"]?.array, !m.isEmpty {
            content.contextMenu {
                ForEach(Array(m.enumerated()), id: \.offset) { _, e in
                    Button(role: e["danger"].bool == true ? .destructive : nil) { if let h = e["handler"].number { window.process.send(h.safeInt) } } label: { Label(e["title"].string ?? "", systemImage: symbol(e["symbol"].string ?? "circle")) }
                }
            }
        } else { content }
    }
}

// MARK: Containers

struct ScreenView<Content: View>: View {
    let node: ViewNode
    let window: GridWindow
    @ViewBuilder let content: Content
    @EnvironmentObject var os: OSModel

    var body: some View {
        let depth = window.frame?.depth ?? 1, large = node.flag("large"), dark = node.text("bg") == "black"
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if depth > 1 && node.props["back"] != .bool(false) {
                    Button { window.process.post(.back) } label: { Image(systemName: "chevron.backward").font(.system(size: 19, weight: .semibold)).frame(width: 38, height: 38).contentShape(Rectangle()) }
                        .accessibilityLabel("Back")
                }
                if !large { Text(node.text("title") ?? "").font(os.font(18, "semibold")).lineLimit(1) }
                Spacer(minLength: 8)
                ForEach(Array((node.props["actions"]?.array ?? []).enumerated()), id: \.offset) { _, a in
                    Button { if let h = a["handler"].number { window.process.send(h.safeInt) } } label: {
                        Group { if let s = a["symbol"].string { Image(systemName: symbol(s)).font(.system(size: 18)) } else { Text(a["title"].string ?? "").font(os.font(16, "semibold")) } }
                            .padding(.horizontal, 7).frame(minHeight: 38).contentShape(Rectangle())
                    }
                    .accessibilityLabel(a["title"].string ?? "")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .foregroundColor(dark ? .white : nil)
            if large { Text(node.text("title") ?? "").font(os.font(32, "bold")).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 8).accessibilityAddTraits(.isHeader) }
            if node.handlers["onSearch"] != nil {
                FieldView(node: ViewNode(kind: "input", props: ["value": node.props["search"] ?? "", "placeholder": "Search", "symbol": "magnifyingglass"], handlers: ["onChange": node.handlers["onSearch"]!], children: [], key: "search", handled: node.handled), window: window)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if node.props["scroll"] == .bool(false) {
                VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { content }.padding(16).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((os.color(node.text("bg")) ?? Color(uiColor: .systemGroupedBackground)).ignoresSafeArea(edges: .bottom))
        // Swiping in from the left edge goes back.
        .overlay(alignment: .leading) {
            if depth > 1 { Color.clear.frame(width: 16).contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.width > 60 { window.process.post(.back) } }) }
        }
    }
}

struct SectionView: View {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel

    var body: some View {
        let list = kids(node)
        VStack(alignment: .leading, spacing: 7) {
            if let t = node.text("title") { Text(t).font(os.font(14, "semibold")).foregroundColor(os.color("muted")).padding(.leading, 6).accessibilityAddTraits(.isHeader) }
            if !list.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { k in
                        NodeView(node: k.node, window: window).frame(maxWidth: .infinity, alignment: .leading)
                        if k.id != list.last?.id { Divider().padding(.leading, 14) }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: os.radius, style: .continuous))
            }
            if let f = node.text("footer") { Text(f).font(os.font(13)).foregroundColor(os.color("muted")).padding(.horizontal, 6) }
        }
    }
}

struct ItemView<Trailing: View>: View {
    let node: ViewNode
    let window: GridWindow
    @ViewBuilder let trailing: Trailing
    @EnvironmentObject var os: OSModel

    var body: some View {
        HStack(spacing: 12) {
            if let a = node.text("app") { AppIcon(app: a, size: 30) } else if let s = node.text("symbol") {
                Image(systemName: symbol(s)).font(.system(size: 15, weight: .medium)).foregroundColor(.white).frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(os.color(node.text("color")) ?? os.accent))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(node.text("title") ?? "").font(os.font(16)).foregroundColor(node.flag("danger") ? .red : .primary)
                if let s = node.text("subtitle"), !s.isEmpty { Text(s).font(os.font(13)).foregroundColor(os.color("muted")).lineLimit(3) }
            }
            Spacer(minLength: 6)
            if let v = node.text("value") { Text(v).font(os.font(15)).foregroundColor(os.color("muted")).multilineTextAlignment(.trailing).lineLimit(3) }
            trailing
            if node.flag("chevron") { Image(systemName: "chevron.forward").font(.system(size: 13, weight: .semibold)).foregroundColor(Color(uiColor: .tertiaryLabel)) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 48)
        .modifier(Tappable(node: node, window: window, on: node.handlers["onTap"] != nil))
    }
}

struct MarkdownView: View {
    let source: String
    @EnvironmentObject var os: OSModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(source.components(separatedBy: "\n").enumerated()), id: \.offset) { _, l in line(l) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
    private func inline(_ s: String) -> Text {
        // Links would leave Grid OS without asking, so they show as text.
        guard var a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return Text(s) }
        a.link = nil
        return Text(a)
    }
    @ViewBuilder private func line(_ l: String) -> some View {
        if l.hasPrefix("### ") { inline(String(l.dropFirst(4))).font(os.font(17, "semibold")) } else if l.hasPrefix("## ") { inline(String(l.dropFirst(3))).font(os.font(20, "bold")) } else if l.hasPrefix("# ") { inline(String(l.dropFirst(2))).font(os.font(26, "bold")) } else if l.hasPrefix("- ") || l.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 8) { Text("•"); inline(String(l.dropFirst(2))) }.font(os.font(16))
        } else if l.hasPrefix("> ") { inline(String(l.dropFirst(2))).font(os.font(16)).foregroundColor(.secondary).padding(.leading, 12) } else if l.trimmingCharacters(in: .whitespaces) == "---" { Divider() } else { inline(l).font(os.font(16)) }
    }
}
