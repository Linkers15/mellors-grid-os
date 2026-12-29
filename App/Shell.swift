import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Everything on screen, back to front: wallpaper, Home Screen, open app, panels, lock, questions.
struct Shell: View {
    @EnvironmentObject var os: OSModel

    var body: some View {
        ZStack {
            Wallpaper()
            if let e = os.bootError { BootFailure(message: e) } else if os.phase == .manager, let m = os.system["manager"] {
                VStack(spacing: 0) {
                    StatusBar(onWallpaper: false)
                    WindowView(window: m)
                }
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .transition(.opacity)
            } else if os.phase == .running, let home = os.system["home"], home.process.pid > 0 {
                VStack(spacing: 0) {
                    if os.flag("status.visible") { StatusBar(onWallpaper: os.front == nil || os.locked) }
                    ZStack {
                        WindowView(window: home).scaleEffect(os.front == nil || os.flag("accessibility.reduceMotion") ? 1 : 0.92).opacity(os.front == nil ? 1 : 0).allowsHitTesting(os.front == nil).accessibilityHidden(os.front != nil)
                        if let w = os.front {
                            WindowView(window: w)
                                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom))
                                .id(w.id)
                                .transition(.modifier(active: LaunchEffect(progress: 0, window: w, os: os), identity: LaunchEffect(progress: 1, window: w, os: os)))
                        }
                    }
                    NavigationBar()
                }
                .background { if os.front != nil { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() } }
                if os.switcherOpen { Switcher().transition(.opacity) }
                if os.panelOpen, let p = os.system["panel"] {
                    WindowView(window: p).background(.regularMaterial, ignoresSafeAreaEdges: .all).transition(.move(edge: .top).combined(with: .opacity))
                }
                if os.locked, let l = os.system["lock"] {
                    ZStack { Wallpaper(); WindowView(window: l) }.transition(.move(edge: .top)).zIndex(1)
                }
            } else {
                BootView().transition(.opacity)
            }
            Overlays().zIndex(2)
            Tint().zIndex(3)
        }
        .tint(os.accent)
        .preferredColorScheme(os.scheme)
        .statusBarHidden(os.flag("status.visible"))
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .background(TouchWatcher { os.touched($0) })
        .onOpenURL { importFile($0) }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else { return os.toast("The file could not be read", from: "Grid OS") }
        os.receive(url.lastPathComponent, d)
    }
}

/// Shown while an instance starts, as a phone does.
struct BootView: View {
    @EnvironmentObject var os: OSModel
    @State private var lit = 0
    private let timer = Timer.publish(every: 0.14, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 26) {
                VStack(spacing: 7) {
                    ForEach(0..<3, id: \.self) { y in
                        HStack(spacing: 7) {
                            ForEach(0..<3, id: \.self) { x in
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white).frame(width: 24, height: 24).opacity((x + y) % 5 == lit % 5 ? 1 : 0.28)
                            }
                        }
                    }
                }
                Text(os.phase == .opening ? "Mellors Grid OS" : os.startingName).font(.system(size: 20, weight: .semibold)).foregroundColor(.white)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: lit)
        .onReceive(timer) { _ in if !os.flag("accessibility.reduceMotion") { lit += 1 } }
        .accessibilityElement(children: .combine)
    }
}

/// Grows an app out of its icon and shrinks it back. SwiftUI runs `body` for every step of the animation. The views
/// are the same at every step, so the app keeps its scroll position and open web pages.
struct LaunchEffect: ViewModifier, Animatable {
    var progress: Double
    let window: GridWindow
    let os: OSModel
    var animatableData: Double { get { progress } set { progress = newValue } }

    private struct Step { var x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, corner: CGFloat = 0, opacity: Double = 1, icon: Double = 0 }

    /// Where the app is at this moment, inside the space it will fill.
    private func step(_ place: CGRect) -> Step {
        let p = CGFloat(progress), w = place.width, h = place.height
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        var s = Step(x: w / 2, y: h / 2, width: w, height: h)
        // An app that makes room for another one only fades.
        let leaving = os.front != nil && os.front?.id != window.id
        if leaving || os.flag("accessibility.reduceMotion") { s.opacity = progress; return s }
        switch os.string("navigation.animation") {
        case "zoom":
            let icon = os.origin(window.id)
            s.x = mix(icon.midX - place.minX, w / 2)
            s.y = mix(icon.midY - place.minY, h / 2)
            s.width = max(1, mix(icon.width, w))
            s.height = max(1, mix(icon.height, h))
            s.corner = max(0, mix(14, 0))
            s.opacity = min(1, progress * 5)
            s.icon = max(0, 1 - progress * 1.8)
        case "slide": s.y = mix(h * 1.5, h / 2)
        default: s.opacity = progress
        }
        return s
    }

    func body(content: Content) -> some View {
        GeometryReader { g in
            let place: CGRect = g.frame(in: .global)
            let s: Step = step(place)
            let scale: CGFloat = place.width > 0 ? max(0.01, s.width / place.width) : 1
            content
                .frame(width: place.width, height: place.height)
                .scaleEffect(scale, anchor: .top)
                .frame(width: s.width, height: s.height, alignment: .top)
                .overlay { if s.icon > 0 { AppIcon(app: window.process.appID, size: 60).scaleEffect(max(0.01, s.width / 60)).opacity(s.icon) } }
                .clipShape(RoundedRectangle(cornerRadius: s.corner, style: .continuous))
                .opacity(s.opacity)
                .position(x: s.x, y: s.y)
        }
    }
}

/// The three buttons are a Mellorix program, `nav.mlx`. The swipe bar takes over if a custom system does without it.
struct NavigationBar: View {
    @EnvironmentObject var os: OSModel
    var body: some View {
        if os.string("navigation.style") == "buttons", let n = os.system["nav"] {
            WindowView(window: n).frame(height: 48).frame(maxWidth: 560).frame(maxWidth: .infinity)
        } else if os.front != nil { HomeBar() }
    }
}

struct WindowView: View {
    @ObservedObject var window: GridWindow
    @EnvironmentObject var os: OSModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let f = window.frame {
                NodeView(node: f.tree, window: window)
                    .id(f.depth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if os.flag("developer.fps"), window.process.runner != .kernel {
                    Text(String(format: "%.1f ms", f.millis)).font(.system(size: 11, design: .monospaced)).padding(4).background(Color.black.opacity(0.6)).foregroundColor(.green).allowsHitTesting(false)
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .environmentObject(window)
    }
}

struct StatusBar: View {
    @EnvironmentObject var os: OSModel
    let onWallpaper: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in line(t.date) }
        .font(.system(size: 14))
        .foregroundColor(onWallpaper ? .white : .primary)
        .padding(.horizontal, 22)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.height > 20 { open() } })
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status bar. Opens notifications and controls")
        .accessibilityAddTraits(.isButton)
    }
    private func line(_ now: Date) -> some View {
        HStack(spacing: 6) {
            Text(clock(now)).fontWeight(.semibold).monospacedDigit()
            if os.flag("status.app"), let f = os.front { Text(f.process.name).lineLimit(1) }
            Spacer()
            if os.flag("notifications.dnd") { Image(systemName: "moon.fill") }
            if os.flag("status.network") { Image(systemName: os.flag("network.enabled") && os.device.online ? "wifi" : "wifi.slash") }
            let level = UIDevice.current.batteryLevel
            if level >= 0 {
                if os.flag("status.battery") { Text("\(Int((level * 100).rounded()))%").monospacedDigit() }
                Image(systemName: UIDevice.current.batteryState == .charging ? "battery.100.bolt" : level > 0.6 ? "battery.100" : level > 0.3 ? "battery.50" : "battery.25")
            }
        }
    }
    private func open() { if !os.locked, os.system["panel"] != nil { withAnimation(os.flag("accessibility.reduceMotion") ? nil : .spring(response: 0.35)) { os.panelOpen = true } } }

    private static let formatter = DateFormatter()
    private func clock(_ d: Date) -> String {
        let f = StatusBar.formatter, zone = os.string("datetime.zone")
        f.timeZone = zone == "auto" ? .current : TimeZone(identifier: zone) ?? .current
        f.dateFormat = (os.flag("datetime.hour24") ? "HH:mm" : "h:mm") + (os.flag("status.seconds") ? ":ss" : "")
        return f.string(from: d)
    }
}

/// Tap or swipe up to go home. Swipe further up for open apps.
struct HomeBar: View {
    @EnvironmentObject var os: OSModel
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.35)).frame(width: 140, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .contentShape(Rectangle())
            .onTapGesture { os.goHome() }
            .gesture(DragGesture(minimumDistance: 8).onEnded { v in if v.translation.height < -140 { os.showSwitcher() } else if v.translation.height < -8 { os.goHome() } })
            .accessibilityLabel("Home")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("home-bar")
    }
}

struct Switcher: View {
    @EnvironmentObject var os: OSModel
    @State private var closing: GridWindow?

    var body: some View {
        GeometryReader { g in
            let width = min(280, g.size.width * 0.62), height = min(g.size.height * 0.62, width * 2)
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                if os.windows.isEmpty {
                    Text("No open apps").font(.title2.bold()).foregroundColor(.white)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(os.windows.reversed()) { w in
                                OpenApp(window: w, width: width, height: height) { if os.flag("apps.confirmClose") { closing = w } else { os.close(w) } }
                            }
                        }
                        .padding(.horizontal, (g.size.width - width) / 2)
                    }
                    Button("Close all") { os.closeAll() }.foregroundColor(.white).padding(.vertical, 6)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.opacity(0.7).ignoresSafeArea().onTapGesture { withAnimation { os.switcherOpen = false } })
        .alert("Close \(closing?.process.name ?? "")?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Close", role: .destructive) { if let c = closing { os.close(c) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved work in this app may be lost.") }
    }
}

/// One card in the list of open apps. Tap to open, throw upwards to close.
struct OpenApp: View {
    @ObservedObject var window: GridWindow
    let width: CGFloat, height: CGFloat
    let close: () -> Void
    @EnvironmentObject var os: OSModel
    @State private var pulled: CGFloat = 0

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                AppIcon(app: window.process.appID, size: 28)
                Text(window.process.name).font(.headline).foregroundColor(.white).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundColor(.white).frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .accessibilityLabel("Close \(window.process.name)")
            }
            ZStack {
                Color(uiColor: .secondarySystemGroupedBackground)
                if let p = window.picture { Image(uiImage: p).resizable().aspectRatio(contentMode: .fill).frame(width: width, height: height, alignment: .top).clipped() } else { AppIcon(app: window.process.appID, size: 84) }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .onTapGesture { os.present(window.process) }
            .accessibilityLabel("Open \(window.process.name)")
            .accessibilityAddTraits(.isButton)
        }
        .frame(width: width)
        .offset(y: pulled)
        .opacity(1 + Double(pulled) / 500)
        .simultaneousGesture(DragGesture(minimumDistance: 24)
            .onChanged { v in if abs(v.translation.height) > abs(v.translation.width) { pulled = min(0, v.translation.height) } }
            .onEnded { v in
                if v.translation.height < -120, abs(v.translation.height) > abs(v.translation.width) { close() }
                withAnimation(.spring(response: 0.3)) { pulled = 0 }
            })
    }
}

struct BootFailure: View {
    let message: String
    @EnvironmentObject var os: OSModel
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundColor(.yellow)
            Text("Grid OS could not start").font(.title2.bold())
            Text(message).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
            Button("Back to the VM Manager") { os.backToManager() }.buttonStyle(.borderedProminent)
        }
        .foregroundColor(.white)
        .padding(32)
    }
}

/// Extra dimming and night warmth, drawn over everything.
struct Tint: View {
    @EnvironmentObject var os: OSModel
    var body: some View {
        ZStack {
            Color.orange.opacity(os.number("display.warmth") * 0.35).blendMode(.multiply)
            Color.black.opacity(os.number("display.dim"))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Reports touches anywhere, for auto-lock, without taking them from the views below.
struct TouchWatcher: UIViewRepresentable {
    let action: (CGPoint) -> Void
    final class Watcher: UIGestureRecognizer {
        var action: (CGPoint) -> Void = { _ in }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { action(touches.first?.location(in: nil) ?? .zero); state = .failed }
    }
    final class Host: UIView {
        let watcher = Watcher(target: nil, action: nil)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            watcher.view?.removeGestureRecognizer(watcher)
            watcher.cancelsTouchesInView = false
            window?.addGestureRecognizer(watcher)
        }
    }
    func makeUIView(context: Context) -> Host { let h = Host(); h.isUserInteractionEnabled = false; h.watcher.action = action; return h }
    func updateUIView(_ v: Host, context: Context) { v.watcher.action = action }
}
