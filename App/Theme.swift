import SwiftUI

extension Color {
    init?(hex: String) {
        var s = Substring(hex)
        guard s.first == "#" else { return nil }
        s = s.dropFirst()
        guard let v = UInt64(s, radix: 16) else { return nil }
        func part(_ shift: UInt64) -> Double { Double(v >> shift & 0xFF) / 255 }
        switch s.count {
        case 3: self.init(red: Double(v >> 8 & 0xF) / 15, green: Double(v >> 4 & 0xF) / 15, blue: Double(v & 0xF) / 15)
        case 6: self.init(red: part(16), green: part(8), blue: part(0))
        case 8: self.init(red: part(24), green: part(16), blue: part(8), opacity: part(0))
        default: return nil
        }
    }
}

extension OSModel {
    var accent: Color { palette(string("appearance.accent")) ?? .blue }

    private func palette(_ n: String) -> Color? {
        switch n {
        case "blue": return .blue
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink": return .pink
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "teal": return .teal
        case "gray": return .gray
        case "black": return .black
        case "white": return .white
        default: return nil
        }
    }

    func color(_ n: String?) -> Color? {
        guard let n, !n.isEmpty else { return nil }
        switch n {
        case "accent": return accent
        case "bg": return Color(uiColor: .systemGroupedBackground)
        case "card": return Color(uiColor: .secondarySystemGroupedBackground)
        case "fill": return Color(uiColor: .tertiarySystemFill)
        case "text": return .primary
        case "muted": return flag("accessibility.contrast") ? .primary.opacity(0.8) : .secondary
        case "onWallpaper": return .white
        case "dim": return .black.opacity(0.55)
        case "clear": return .clear
        default: return palette(n) ?? Color(hex: n)
        }
    }

    func font(_ size: Double, _ weight: String? = nil, mono: Bool = false) -> Font {
        let table: [String: Font.Weight] = ["thin": .thin, "light": .light, "regular": .regular, "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy]
        var w = table[weight ?? "regular"] ?? .regular
        if flag("accessibility.bold") { w = w == .thin || w == .light ? .regular : w == .regular || w == .medium ? .semibold : .bold }
        return .system(size: max(4, min(300, size)) * number("accessibility.textScale"), weight: w, design: mono ? .monospaced : .default)
    }

    var radius: Double { number("appearance.radius") }
    var scheme: ColorScheme? {
        switch string("appearance.theme") {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

struct Wallpaper: View {
    @EnvironmentObject var os: OSModel

    private var colors: [Color] {
        switch os.string("appearance.wallpaper") {
        case "aurora": return [Color(hex: "#0B1026")!, Color(hex: "#1B6B5C")!, Color(hex: "#6B2FA0")!]
        case "sunset": return [Color(hex: "#2D1B4E")!, Color(hex: "#B5385D")!, Color(hex: "#F2915A")!]
        case "ocean": return [Color(hex: "#04182E")!, Color(hex: "#0B5C8A")!, Color(hex: "#2BA6B8")!]
        case "forest": return [Color(hex: "#0B1F14")!, Color(hex: "#1F5135")!, Color(hex: "#6C8F45")!]
        case "graphite": return [Color(hex: "#1C1C1E")!, Color(hex: "#3A3A3C")!]
        default: return [Color(hex: "#0A0F24")!, Color(hex: "#1D2B64")!, Color(hex: "#3E2A78")!]
        }
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                if os.string("appearance.wallpaper") == "grid" {
                    Canvas { c, size in
                        var p = Path()
                        for x in stride(from: 0, through: size.width, by: 36) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) }
                        for y in stride(from: 0, through: size.height, by: 36) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) }
                        c.stroke(p, with: .color(.white.opacity(0.07)), lineWidth: 1)
                    }
                }
                if os.string("appearance.wallpaper") == "photo" {
                    GridImage(src: os.string("appearance.wallpaperPhoto"), cover: true, maxPixels: 2400)
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                    Color.black.opacity(0.2)
                }
            }
            .blur(radius: os.number("appearance.wallpaperBlur"), opaque: true)
        }
        .ignoresSafeArea()
    }
}

/// An app's icon: its symbol on a gradient, or the picture its package names.
struct AppIcon: View {
    @EnvironmentObject var os: OSModel
    let app: String
    var size: Double

    private var corner: Double {
        switch os.string("home.iconShape") {
        case "circle": return size / 2
        case "square": return size * 0.06
        default: return size * 0.23
        }
    }

    var body: some View {
        let m = os.kernel?.manifest(app)
        let colors = (m?.colors ?? []).compactMap { Color(hex: $0) }
        ZStack {
            LinearGradient(colors: colors.count > 1 ? colors : [.gray, Color(white: 0.3)], startPoint: .top, endPoint: .bottom)
            if let m, !m.iconFile.isEmpty {
                GridImage(src: (app.hasPrefix("grid.") || os.kernel?.fs.exists("/Apps/\(app)") != true ? "/System/Apps/" : "/Apps/") + "\(app)/\(m.iconFile)", cover: true, maxPixels: 256)
            } else {
                Image(systemName: symbol(m?.symbol ?? "app.fill")).font(.system(size: size * 0.48, weight: .medium)).foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Symbol names come from app code, so unknown ones get a stand-in instead of an empty space.
func symbol(_ n: String) -> String { UIImage(systemName: n) == nil ? "questionmark.square.dashed" : n }
