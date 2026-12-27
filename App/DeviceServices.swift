import AudioToolbox
import AVFoundation
import Contacts
import MessageUI
import Network
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Everything else that needs iOS: sound, haptics, clipboard, contacts, messages, files and photos.
final class DeviceServices: NSObject {
    private let monitor = NWPathMonitor()
    private(set) var online = true
    private var recorder: AVAudioRecorder?
    private var recordingPID: Int?
    private var player: AVAudioPlayer?
    private let voice = AVSpeechSynthesizer()
    /// Keeps sheet delegates alive until their sheet closes.
    private var delegates: [NSObject] = []

    override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        monitor.pathUpdateHandler = { [weak self] p in DispatchQueue.main.async { self?.online = p.status == .satisfied } }
        monitor.start(queue: DispatchQueue(label: "network"))
    }

    private func fail(_ m: String) -> MLXError { MLXError(m, kind: "DeviceError") }

    func play(_ name: String) {
        let ids: [String: SystemSoundID] = ["tap": 1104, "alert": 1007, "success": 1025, "lock": 1100, "camera": 1108]
        AudioServicesPlaySystemSound(ids[name] ?? 1104)
    }

    func processEnded(_ pid: Int) {
        if recordingPID == pid { recorder?.stop(); recorder = nil; recordingPID = nil }
    }

    func call(_ service: String, _ a: [String: JSON], _ p: GridProcess, _ os: OSModel) throws -> JSON {
        func arg(_ k: String) -> String { a[k]?.string ?? "" }
        switch service {
        case "info":
            return waitForMain(p) { done in
                let d = UIDevice.current, s = UIScreen.main.bounds
                done(["model": .str(d.model), "ios": .str("\(d.systemName) \(d.systemVersion)"), "battery": d.batteryLevel < 0 ? .null : .num(Double(d.batteryLevel)), "charging": .bool(d.batteryState == .charging || d.batteryState == .full),
                      "online": .bool(self.online), "width": .num(s.width), "height": .num(s.height), "lowPower": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled)])
            } ?? .null
        case "haptic":
            DispatchQueue.main.async {
                switch arg("style") {
                case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
                case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
                case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
                case "select": UISelectionFeedbackGenerator().selectionChanged()
                case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
            return .null
        case "sound": if arg("name") != "tap" || os.flag("sound.ui") { play(arg("name")) }; return .null
        case "speak": DispatchQueue.main.async { self.voice.speak(AVSpeechUtterance(string: arg("text"))) }; return .null
        case "clipboard.set": DispatchQueue.main.async { UIPasteboard.general.string = arg("text") }; return .null
        case "clipboard.get": return waitForMain(p) { done in done(UIPasteboard.general.string.map { .str($0) } ?? .null) } ?? .null
        case "mdm.ios":
            let d = UserDefaults.standard.dictionary(forKey: "com.apple.configuration.managed") ?? [:]
            return WebHost.json(d)
        case "mic.start": return try startRecording(p)
        case "mic.stop":
            guard let r = recorder, recordingPID == p.pid else { throw fail("Nothing is being recorded") }
            r.stop()
            recorder = nil
            recordingPID = nil
            defer { try? FileManager.default.removeItem(at: r.url) }
            try p.kernel.fs.write(arg("path"), try Data(contentsOf: r.url), owner: p.appID)
            return .str(arg("path"))
        case "mic.level":
            guard let r = recorder, recordingPID == p.pid else { return 0 }
            r.updateMeters()
            return .num(max(0, min(1, (Double(r.averagePower(forChannel: 0)) + 50) / 50)))
        case "audio.play":
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            do { player = try AVAudioPlayer(data: try p.kernel.fs.read(arg("path"))) } catch { throw fail("This sound cannot be played") }
            _ = player?.play()
            return .num((player?.duration ?? 0) * 1000)
        case "audio.stop": player?.stop(); player = nil; return .null
        case "contacts.list": return try contacts(arg("search"))
        case "contacts.add":
            try allowContacts()
            let c = CNMutableContact(), r = CNSaveRequest()
            c.givenName = arg("first"); c.familyName = arg("last")
            if !arg("phone").isEmpty { c.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: arg("phone")))] }
            if !arg("email").isEmpty { c.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: arg("email") as NSString)] }
            r.add(c, toContainerWithIdentifier: nil)
            do { try CNContactStore().execute(r) } catch { throw fail("The contact was not saved: \(error.localizedDescription)") }
            return .str(c.identifier)
        case "messages.status":
            return ["text": .bool(MFMessageComposeViewController.canSendText()), "attachments": .bool(MFMessageComposeViewController.canSendAttachments()), "subject": .bool(MFMessageComposeViewController.canSendSubject())]
        case "messages.compose": return try message(a, p)
        case "photos.import": return try importPhotos(arg("folder"), p)
        case "photos.export": return try exportPhoto(arg("path"), p)
        case "files.import": return try importFiles(arg("folder"), p)
        case "files.export": return try share(arg("path"), p)
        default: throw fail("\(service) is not supported on this device")
        }
    }

    // MARK: Microphone

    private func startRecording(_ p: GridProcess) throws -> JSON {
        guard recorder == nil else { throw fail("Something else is already recording") }
        let box = AnswerBox<Bool>()
        AVAudioSession.sharedInstance().requestRecordPermission { box.set($0) }
        box.ready.wait()
        guard box.value == true else { throw fail("Allow the microphone for Grid OS in iOS Settings") }
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, options: [.defaultToSpeaker])
        try AVAudioSession.sharedInstance().setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue])
        r.isMeteringEnabled = true
        guard r.record() else { throw fail("Recording could not start") }
        recorder = r
        recordingPID = p.pid
        return .null
    }

    // MARK: Contacts

    private func allowContacts() throws {
        let box = AnswerBox<Bool>()
        CNContactStore().requestAccess(for: .contacts) { ok, _ in box.set(ok) }
        box.ready.wait()
        guard box.value == true else { throw fail("Allow contacts for Grid OS in iOS Settings") }
    }
    private func contacts(_ search: String) throws -> JSON {
        try allowContacts()
        let keys = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let q = CNContactFetchRequest(keysToFetch: keys)
        q.sortOrder = .userDefault
        var out: [JSON] = []
        do {
            try CNContactStore().enumerateContacts(with: q) { c, _ in
                let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let name = full.isEmpty ? c.organizationName : full
                guard search.isEmpty || name.localizedCaseInsensitiveContains(search) else { return }
                out.append(["id": .str(c.identifier), "name": .str(name), "phones": JSON(c.phoneNumbers.map { $0.value.stringValue }), "emails": JSON(c.emailAddresses.map { $0.value as String })])
            }
        } catch { throw fail("Contacts could not be read: \(error.localizedDescription)") }
        return .arr(out)
    }

    // MARK: Sheets

    /// Shows an iOS sheet and waits for it. Returns nil if the program was closed meanwhile.
    private func sheet<T>(_ p: GridProcess, _ make: @escaping (@escaping (T) -> Void) -> (UIViewController, NSObject)?) -> T? {
        waitForMain(p) { [self] (done: @escaping (T?) -> Void) in
            guard let top = Presenter.top, let (vc, delegate) = make({ done($0) }) else { return done(nil) }
            delegates.append(delegate)
            if let pop = vc.popoverPresentationController { pop.sourceView = top.view; pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1); pop.permittedArrowDirections = [] }
            top.present(vc, animated: true)
        } ?? nil
    }
    private func finished(_ d: NSObject) { DispatchQueue.main.async { self.delegates.removeAll { $0 === d } } }

    private final class MessageDelegate: NSObject, MFMessageComposeViewControllerDelegate {
        let done: (String) -> Void
        init(_ d: @escaping (String) -> Void) { done = d }
        func messageComposeViewController(_ c: MFMessageComposeViewController, didFinishWith r: MessageComposeResult) {
            c.dismiss(animated: true)
            done(r == .sent ? "sent" : r == .cancelled ? "cancelled" : "failed")
        }
    }
    private func message(_ a: [String: JSON], _ p: GridProcess) throws -> JSON {
        guard MFMessageComposeViewController.canSendText() else { throw fail("This device cannot send texts") }
        let files = try (a["attachments"]?.strings ?? []).map { (try p.kernel.fs.read($0), GridFS.name($0)) }
        var keep: NSObject?
        let r: String? = sheet(p) { done in
            let c = MFMessageComposeViewController(), d = MessageDelegate(done)
            keep = d
            c.messageComposeDelegate = d
            c.recipients = a["to"]?.strings
            c.body = a["body"]?.string
            for (data, name) in files { c.addAttachmentData(data, typeIdentifier: (UTType(filenameExtension: GridFS.ext(name)) ?? .data).identifier, filename: name) }
            return (c, d)
        }
        if let keep { finished(keep) }
        return .str(r ?? "cancelled")
    }

    private final class PhotoDelegate: NSObject, PHPickerViewControllerDelegate {
        let done: ([PHPickerResult]) -> Void
        init(_ d: @escaping ([PHPickerResult]) -> Void) { done = d }
        func picker(_ c: PHPickerViewController, didFinishPicking r: [PHPickerResult]) { c.dismiss(animated: true); done(r) }
    }
    private func importPhotos(_ folder: String, _ p: GridProcess) throws -> JSON {
        var keep: NSObject?
        let picked: [PHPickerResult]? = sheet(p) { done in
            var c = PHPickerConfiguration()
            c.selectionLimit = 0
            c.filter = .images
            c.preferredAssetRepresentationMode = .compatible
            let v = PHPickerViewController(configuration: c), d = PhotoDelegate(done)
            keep = d
            v.delegate = d
            return (v, d)
        }
        if let keep { finished(keep) }
        var out: [String] = []
        for r in picked ?? [] {
            let box = AnswerBox<(Data, String)?>()
            let type = r.itemProvider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) ?? false } ?? UTType.image.identifier
            r.itemProvider.loadDataRepresentation(forTypeIdentifier: type) { d, _ in box.set(d.map { ($0, UTType(type)?.preferredFilenameExtension ?? "jpg") }) }
            box.ready.wait()
            guard let found = box.value, let (data, ext) = found else { continue }
            let to = p.kernel.fs.freeName(folder, (r.itemProvider.suggestedName ?? "Photo").replacingOccurrences(of: "/", with: "-") + "." + ext)
            try p.kernel.fs.write(to, data, owner: p.appID)
            out.append(to)
        }
        return JSON(out)
    }
    private func exportPhoto(_ path: String, _ p: GridProcess) throws -> JSON {
        let data = try p.kernel.fs.read(path), allowed = AnswerBox<Bool>(), saved = AnswerBox<Bool>()
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { allowed.set($0 == .authorized || $0 == .limited) }
        allowed.ready.wait()
        guard allowed.value == true else { throw fail("Allow Grid OS to add photos in iOS Settings") }
        PHPhotoLibrary.shared().performChanges({ PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }) { ok, _ in saved.set(ok) }
        saved.ready.wait()
        guard saved.value == true else { throw fail("The photo could not be saved to your iPhone") }
        return .null
    }

    private final class FileDelegate: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void
        init(_ d: @escaping ([URL]) -> Void) { done = d }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt u: [URL]) { done(u) }
        func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { done([]) }
    }
    private func importFiles(_ folder: String, _ p: GridProcess) throws -> JSON {
        var keep: NSObject?
        let urls: [URL]? = sheet(p) { done in
            // Copies, so nothing in Grid OS depends on the iOS file afterwards.
            let v = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true), d = FileDelegate(done)
            keep = d
            v.allowsMultipleSelection = true
            v.delegate = d
            return (v, d)
        }
        if let keep { finished(keep) }
        var out: [String] = []
        for u in urls ?? [] {
            defer { try? FileManager.default.removeItem(at: u) }
            let to = p.kernel.fs.freeName(folder, u.lastPathComponent)
            try p.kernel.fs.write(to, try Data(contentsOf: u), owner: p.appID)
            out.append(to)
        }
        return JSON(out)
    }
    private func share(_ path: String, _ p: GridProcess) throws -> JSON {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(GridFS.name(path))
        try p.kernel.fs.read(path).write(to: url)
        let r: Bool? = sheet(p) { done in
            let v = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            v.completionWithItemsHandler = { _, ok, _, _ in done(ok) }
            return (v, NSObject())
        }
        return .bool(r ?? false)
    }
}
