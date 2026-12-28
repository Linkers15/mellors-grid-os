import SwiftUI

/// Banners, toasts, popups and permission warnings.
struct Overlays: View {
    @EnvironmentObject var os: OSModel

    var body: some View {
        ZStack {
            VStack {
                if let b = os.banner {
                    HStack(spacing: 12) {
                        AppIcon(app: b.app, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.appName).font(.caption).foregroundColor(.secondary)
                            Text(b.title).fontWeight(.semibold).lineLimit(1)
                            if !b.body.isEmpty { Text(b.body).font(.subheadline).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(.horizontal, 12)
                    .onTapGesture { os.dismissBanner(open: true) }
                    .gesture(DragGesture(minimumDistance: 10).onEnded { if $0.translation.height < 0 { os.dismissBanner(open: false) } })
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
                ForEach(os.toasts) { t in
                    VStack(spacing: 1) {
                        Text(t.from).font(.caption2).foregroundColor(.secondary)
                        Text(t.text).font(.subheadline).multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
                .padding(.bottom, 4)
            }
            .padding(.bottom, 40)
            if let r = os.reviews.first { Dimmed { ReviewView(item: r).id(r.id) } }
            if let p = os.popups.first { Dimmed { PopupView(item: p).id(p.id) } }
        }
    }
}

struct Dimmed<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            content
                .frame(maxWidth: 360)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(24)
        }
        .accessibilityAddTraits(.isModal)
    }
}

struct PopupView: View {
    let item: PopupItem
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let r = item.request
        VStack(spacing: 14) {
            Text(r.from).font(.caption).foregroundColor(.secondary)
            Text(r.title).font(.headline).multilineTextAlignment(.center)
            if !r.message.isEmpty {
                ViewThatFits(in: .vertical) {
                    message(r)
                    ScrollView { message(r) }
                }
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
            }
            switch r.kind {
            case .alert: wide("OK") { item.answer(true) }
            case .confirm:
                HStack(spacing: 10) {
                    Button { item.answer(false) } label: { Text(r.cancel).frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    Button { item.answer(true) } label: { Text(r.ok).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(r.danger ? .red : nil)
                }
                .controlSize(.large)
            case .prompt:
                Group {
                    if r.secure { SecureField(r.placeholder, text: $text) } else { TextField(r.placeholder, text: $text) }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .padding(11)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11))
                .onSubmit { item.answer(.str(text)) }
                .onAppear { text = r.value; focused = true }
                HStack(spacing: 10) {
                    Button { item.answer(.null) } label: { Text(r.cancel).frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    Button { item.answer(.str(text)) } label: { Text(r.ok).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            case .choose:
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(r.options.enumerated()), id: \.offset) { i, o in
                            Button { item.answer(JSON(i)) } label: { Text(o).frame(maxWidth: .infinity).padding(.vertical, 12).contentShape(Rectangle()) }
                            Divider()
                        }
                    }
                }
                .frame(height: min(CGFloat(r.options.count) * 46, 330))
                Button(r.cancel, role: .cancel) { item.answer(.null) }
            }
        }
        .padding(20)
    }
    private func message(_ r: PopupRequest) -> some View { Text(r.message).font(.subheadline).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: .infinity) }
    private func wide(_ t: String, _ a: @escaping () -> Void) -> some View { Button(action: a) { Text(t).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large) }
}

/// The warning before a program with sensitive access runs.
struct ReviewView: View {
    let item: ReviewItemSheet
    @State private var choices: [Bool]

    init(item: ReviewItemSheet) { self.item = item; _choices = State(initialValue: item.request.items.map(\.allowed)) }

    private func color(_ r: Risk) -> Color { r == .high ? .red : r == .medium ? .orange : .gray }

    var body: some View {
        let r = item.request, script = r.runner == .script
        VStack(spacing: 12) {
            if script { Image(systemName: "exclamationmark.shield.fill").font(.system(size: 40)).foregroundColor(.orange) } else { AppIcon(app: r.appID, size: 56) }
            Text(script ? "Run \(r.title)?" : "Before you open \(r.title)").font(.headline).multilineTextAlignment(.center)
            Text(r.source).font(.caption).foregroundColor(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if script { Text("A .mlx file can come from anyone. Only run it if you trust where it came from. Your choices last until it closes.").font(.subheadline) }
                    ForEach(r.notes, id: \.self) { n in Label(n, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundColor(.orange) }
                    if !r.items.isEmpty { Text("It wants to use:").font(.subheadline.weight(.semibold)) }
                    ForEach(r.items.indices, id: \.self) { i in
                        let c = r.items[i].capability
                        Toggle(isOn: $choices[i]) {
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(color(c.risk)).frame(width: 9, height: 9).padding(.top, 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).fontWeight(.medium)
                                    Text(c.warning).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: r.items.count + r.notes.count < 3)
            Button { item.answer(zip(r.items, choices).map { ReviewItem(capability: $0.capability, allowed: $1) }) } label: { Text((script ? "Run" : "Open") + (r.items.isEmpty ? "" : " with these choices")).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button(script ? "Don't run" : "Don't open", role: .cancel) { item.answer(nil) }
        }
        .padding(20)
    }
}
