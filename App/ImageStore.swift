import ImageIO
import SwiftUI

/// Loads pictures from the Grid OS disk or the web, scaled down to what the screen needs.
final class ImageStore {
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "images", qos: .userInitiated, attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 4)

    init() { cache.totalCostLimit = 150 << 20 }

    func load(_ src: String, maxPixels: Double, _ kernel: GridKernel?, _ done: @escaping (UIImage?) -> Void) {
        guard let kernel, !src.isEmpty else { return done(nil) }
        let web = src.hasPrefix("http")
        let stamp = web ? 0 : kernel.fs.stat(src)?.modified ?? -1
        let key = "\(src)|\(Int(maxPixels))|\(stamp)" as NSString
        if let i = cache.object(forKey: key) { return done(i) }
        queue.async { [self] in
            slots.wait()
            defer { slots.signal() }
            var data: Data?
            if web {
                if let r = try? HTTP.send(.init(url: src, method: "GET", headers: [:], body: nil), kernel.settings), r.status == 200 { data = r.body }
            } else { data = try? kernel.fs.read(src) }
            let image = data.flatMap { ImageStore.decode($0, maxPixels) }
            if let image { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4)) }
            DispatchQueue.main.async { done(image) }
        }
    }

    /// For canvases, which draw in one go: returns the picture if it is ready and otherwise starts loading it.
    func cached(_ src: String, _ kernel: GridKernel?) -> UIImage? {
        if let i = ready[src] { return i }
        guard loading.insert(src).inserted else { return nil }
        load(src, maxPixels: 1024, kernel) { [self] i in
            loading.remove(src)
            if ready.count > 60 { ready = [:] }
            ready[src] = i
        }
        return nil
    }
    private var ready: [String: UIImage] = [:]
    private var loading: Set<String> = []

    static func decode(_ d: Data, _ maxPixels: Double) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        return CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

struct GridImage: View {
    @EnvironmentObject var os: OSModel
    let src: String
    let cover: Bool
    var maxPixels: Double = 1600
    @State private var image: UIImage?
    @State private var failed = false
    @State private var wanted = ""

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: cover ? .fill : .fit)
            } else if failed {
                Image(systemName: "photo").foregroundColor(.secondary)
            } else { Color.clear }
        }
        .frame(minWidth: 0, maxWidth: cover ? .infinity : nil, minHeight: 0, maxHeight: cover ? .infinity : nil)
        .onAppear { load(src) }
        .onChange(of: src) { load($0) }
    }

    private func load(_ s: String) {
        failed = false
        wanted = s
        os.images.load(s, maxPixels: maxPixels, os.kernel) { i in
            guard s == wanted else { return } // A newer picture was asked for meanwhile.
            image = i
            failed = i == nil
        }
    }
}
