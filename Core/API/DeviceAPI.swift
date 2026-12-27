import Foundation

enum DeviceAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        func own(_ vm: VM, _ folder: String, _ ext: String) -> String { "\(vm.proc.home)/\(folder)/\(Int(GridFS.now()))-\(Int.random(in: 100...999)).\(ext)" }
        /// Reading a file for a device API follows the same rules as opening it with `files` or `fs`.
        func readable(_ vm: VM, _ path: String) throws -> String { try UIAPI.resolveImage(vm.proc, path) }
        let photos = "/Home/Photos"

        // MARK: Microphone
        b.add("mic", "start()", .mic, "Starts recording.") { vm, _ in try vm.device("mic.start") }
        b.add("mic", "stop()", .mic, "Ends the recording and returns its path, in the app's own files.") { vm, _ in try vm.device("mic.stop", ["path": .str(own(vm, "recordings", "m4a"))]) }
        b.add("mic", "level()", .mic, "Loudness from 0 to 1 while recording.") { vm, _ in try vm.device("mic.level") }
        b.add("mic", "play(path)", .mic, "Plays a recording.") { vm, a in try vm.device("audio.play", ["path": .str(try readable(vm, try a.str(0)))]) }
        b.add("mic", "stopPlaying()", .mic, "Stops playback.") { vm, _ in try vm.device("audio.stop") }

        // MARK: Camera
        b.add("camera", "view(side?, flash?)", .camera, "A live viewfinder element. `side` is `back` or `front`, `flash` is `off`, `on` or `auto`.") { _, a in .node(NodeObj("camera", UIAPI.props(["side", "flash"], a))) }
        b.add("camera", "take()", .camera, "Takes a picture with the viewfinder on screen. Returns its path, in the app's own files.") { vm, _ in try vm.device("camera.take", ["path": .str(own(vm, "captures", "jpg"))]) }

        // MARK: Photos
        b.add("photos", "list()", .photosRead, "Every photo, newest first.") { vm, _ in
            let kinds: Set = ["jpg", "jpeg", "png", "heic", "gif", "webp"]
            return Value(.arr(try vm.kernel.fs.list(photos).filter { !$0.isDir && kinds.contains(GridFS.ext($0.path)) }.sorted { $0.created > $1.created }.map(\.json)))
        }
        b.add("photos", "save(path)", .photosWrite, "Copies a picture into Photos and returns its new path.") { vm, a in
            let from = try readable(vm, try a.str(0)), ext = GridFS.ext(from).isEmpty ? "jpg" : GridFS.ext(from)
            guard from.hasPrefix("/") else { throw MLXError("Download the picture first", kind: "FileError") }
            let to = vm.kernel.fs.freeName(photos, "Photo \(CoreAPI.formatter(vm, "yyyy-MM-dd HH.mm.ss").string(from: Date())).\(ext)")
            try vm.kernel.fs.copy(from, to, owner: vm.proc.appID)
            if vm.proc.runner == .system, vm.kernel.settings.bool("camera.exportCopy") { _ = try? vm.device("photos.export", ["path": .str(to)]) }
            return .str(to)
        }
        b.add("photos", "remove(path)", .photosWrite, "Moves a photo to Trash.") { vm, a in
            let p = GridFS.normalize(try a.str(0))
            guard p.hasPrefix(photos + "/") else { throw MLXError("That is not in Photos", kind: "FileError") }
            try vm.kernel.trash(p)
            return .null
        }
        b.add("photos", "importFromIOS()", .photosWrite, "Lets the user pick pictures from their iPhone library to copy in. Returns the new paths.") { vm, _ in try vm.device("photos.import", ["folder": .str(photos)]) }
        b.add("photos", "exportToIOS(path)", .photosRead, "Saves a photo to the iPhone library.") { vm, a in try vm.device("photos.export", ["path": .str(try readable(vm, try a.str(0)))]) }

        // MARK: Messages
        b.add("messages", "status()", .messages, "Whether this device can send texts, attachments and subjects.") { vm, _ in try vm.device("messages.status") }
        b.add("messages", "compose(to, body?, attachments?)", .messages, "Opens the iOS message sheet, filled in. The user sends it; iOS picks iMessage, RCS, MMS or SMS. Returns `sent`, `cancelled` or `failed`.") { vm, a in
            let to: [String]
            if case .list = a[0] { to = try a.list(0).map { $0.display() } } else { to = [try a.str(0)] }
            let files = a[2].isNull ? [] : try a.list(2).map { try readable(vm, $0.display()) }
            return try vm.device("messages.compose", ["to": JSON(to), "body": .str(try a.optStr(1) ?? ""), "attachments": JSON(files)])
        }

        // MARK: Contacts
        b.add("contacts", "list(search?)", .contactsRead, "iPhone contacts as `{id, name, phones, emails}`, optionally only those matching a name.") { vm, a in try vm.device("contacts.list", ["search": .str(try a.optStr(0) ?? "")]) }
        b.add("contacts", "add(first, last?, phone?, email?)", .contactsWrite, "Adds a contact and returns its ID.") { vm, a in
            try vm.device("contacts.add", ["first": .str(try a.str(0)), "last": .str(try a.optStr(1) ?? ""), "phone": .str(try a.optStr(2) ?? ""), "email": .str(try a.optStr(3) ?? "")])
        }
    }
}
