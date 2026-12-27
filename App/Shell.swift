import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Everything on screen, back to front: wallpaper, Home Screen, open app, panels, lock, questions.
struct Shell: View {
    @EnvironmentObject var os: OSModel

    var body: some View {
        ZStack {
            Wallpaper()
            if let e = os.bootError { BootFailure(message: e) } else if let home = os.system["home"], home.process.pid > 0 {
                VStack(spacing: 0) {
                    if os.flag("status.visible") { StatusBar(onWallpaper: os.front == nil || os.locked) }
                    ZStack {
                        WindowView(window: home).opacity(os.front == nil ? 1 : 0).allowsHitTesting(os.front == nil).accessibilityHidden(os.front != nil)
                        if let w = os.front {
                            WindowView(window: w)
                                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom))
                                .id(w.id)
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    if os.front != nil { HomeBar() }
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
                VStack(spacing: 22) {
                    Image(systemName: "square.grid.3x3.fill").font(.system(size: 64)).foregroundColor(.white)
                    ProgressView().tint(.white)
                }
            }
            Overlays().zIndex(2)
            Tint().zIndex(3)
        }
        .tint(os.accent)
        .preferredColorScheme(os.scheme)
        .statusBarHidden(os.flag("status.visible"))
        .persistentSystemOverlays(.hidden)
        .background(TouchWatcher { os.touched() })
        .onOpenURL { importFile($0) }
    }

    /// Files opened from iOS land in Downloads, and .mgapp files offer to install.
    private func importFile(_ url: URL) {
        guard let k = os.kernel else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url) else { return os.toast("The file could not be read", from: "Grid OS") }
        DispatchQueue.global().async {
            do {
                let p = k.fs.freeName("/Home/Downloads", url.lastPathComponent)
                try k.fs.write(p, d, owner: "import")
                if GridFS.ext(p) == "mgapp" { _ = try k.install(d, expectedHash: nil, from: "iOS", trusted: false) } else { k.launch("grid.files", ["path": .str(p)]) }
            } catch { os.toast((error as? MLXError)?.message ?? "\(error)", from: "Grid OS") }
        }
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
    private func open() { if !os.locked { withAnimation(os.flag("accessibility.reduceMotion") ? nil : .spring(response: 0.35)) { os.panelOpen = true } } }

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
        VStack(spacing: 24) {
            Text(os.windows.isEmpty ? "No open apps" : "Open apps").font(.title2.bold()).foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(os.windows.reversed()) { w in
                        VStack(spacing: 14) {
                            AppIcon(app: w.process.appID, size: 72)
                            Text(w.process.name).font(.headline).lineLimit(1)
                            Text(w.process.runner.title).font(.caption).foregroundColor(.secondary)
                            Button("Close", role: .destructive) { if os.flag("apps.confirmClose") { closing = w } else { os.close(w) } }.buttonStyle(.bordered)
                        }
                        .frame(width: 180, height: 260)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .onTapGesture { os.present(w.process) }
                        .gesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.height < -60 { os.close(w) } })
                    }
                }
                .padding(.horizontal, 24)
            }
            Button("Done") { withAnimation { os.switcherOpen = false } }.foregroundColor(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.7).ignoresSafeArea().onTapGesture { withAnimation { os.switcherOpen = false } })
        .alert("Close \(closing?.process.name ?? "")?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Close", role: .destructive) { if let c = closing { os.close(c) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Unsaved work in this app may be lost.") }
    }
}

struct BootFailure: View {
    let message: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundColor(.yellow)
            Text("Grid OS could not start").font(.title2.bold())
            Text(message).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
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
    let action: () -> Void
    final class Watcher: UIGestureRecognizer {
        var action: () -> Void = {}
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { action(); state = .failed }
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
