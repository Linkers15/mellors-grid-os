import Foundation

enum FilesAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        register(&b, "files", read: .files, write: .files) { p, path, _, _ in
            // Every path is inside the app's own folder: `/x` and `x` mean the same, and `..` cannot leave it.
            GridFS.normalize(p.home + GridFS.normalize(path))
        }
        register(&b, "fs", read: .fsRead, write: .fsWrite) { p, path, write, recursive in try p.kernel.authorize(p, path, write: write, recursive: recursive) }

        b.add("files", "asset(path)", .files, "Text of a file inside the app's package.") { vm, a in
            let p = GridFS.normalize(vm.proc.folder + GridFS.normalize(try a.str(0)))
            guard vm.proc.manifest != nil || vm.proc.runner == .kernel else { throw MLXError("Only installed apps have package files", kind: "FileError") }
            return .str(try vm.kernel.fs.readText(p))
        }
        b.add("files", "path(path?)", .files, "The full Grid OS path of one of the app's files.") { vm, a in .str(GridFS.normalize(vm.proc.home + GridFS.normalize(try a.optStr(0) ?? ""))) }
        b.add("fs", "trash(path)", .fsWrite, "Moves a file to Trash, or deletes it if Trash is off.") { vm, a in try vm.kernel.trash(try vm.kernel.authorize(vm.proc, try a.str(0), write: true, recursive: true)); return .null }
        b.add("fs", "restore(path)", .fsWrite, "Moves a file from Trash back to where it was.") { vm, a in
            let p = try vm.kernel.authorize(vm.proc, try a.str(0), write: true)
            guard p.hasPrefix("/Home/.Trash/") else { throw MLXError("That file is not in Trash", kind: "FileError") }
            return .str(try vm.kernel.restore(p))
        }
        b.add("fs", "emptyTrash(all?)", .fsWrite, "Deletes everything in Trash, or with `all: false` only what is older than the Trash setting.") { vm, a in try vm.kernel.cleanTrash(all: a[0].isNull || a[0].truthy); return .null }
        b.add("fs", "importFromIOS(folder)", .fsWrite, "Lets the user pick files from iOS and copies them into a Grid OS folder. Returns the new paths.") { vm, a in try vm.device("files.import", ["folder": .str(try vm.kernel.authorize(vm.proc, try a.str(0) + "/x", write: true).dropLast(2).description)]) }
        b.add("fs", "exportToIOS(path)", .fsRead, "Opens the iOS share sheet for a file.") { vm, a in try vm.device("files.export", ["path": .str(try vm.kernel.authorize(vm.proc, try a.str(0), write: false))]) }
    }

    private static func register(_ b: inout APIRegistry.Builder, _ api: String, read r: Capability, write w: Capability, _ at: @escaping (GridProcess, String, Bool, Bool) throws -> String) {
        func info(_ i: GridFS.Info, _ vm: VM) -> JSON {
            var o = i.json.object!
            if api == "files" { o["path"] = .str(String(i.path.dropFirst(vm.proc.home.count))) }
            return .obj(o)
        }
        b.add(api, "read(path)", r, "The text of a file.") { vm, a in .str(try vm.kernel.fs.readText(try at(vm.proc, try a.str(0), false, false))) }
        b.add(api, "readBase64(path)", r, "Any file as Base64 text.") { vm, a in .str(try vm.kernel.fs.read(try at(vm.proc, try a.str(0), false, false)).base64EncodedString()) }
        b.add(api, "write(path, text)", w, "Creates or replaces a text file. Missing folders are made.") { vm, a in try vm.kernel.fs.write(try at(vm.proc, try a.str(0), true, false), a[1].display(), owner: vm.proc.appID); return .null }
        b.add(api, "writeBase64(path, data)", w, "Creates or replaces a file from Base64 text.") { vm, a in
            guard let d = Data(base64Encoded: try a.str(1)) else { throw MLXError("That is not valid Base64", kind: "ValueError") }
            try vm.kernel.fs.write(try at(vm.proc, try a.str(0), true, false), d, owner: vm.proc.appID)
            return .null
        }
        b.add(api, "append(path, text)", w, "Adds text to the end of a file.") { vm, a in try vm.kernel.fs.write(try at(vm.proc, try a.str(0), true, false), Data(a[1].display().utf8), owner: vm.proc.appID, append: true); return .null }
        b.add(api, "exists(path)", r, "Whether a file or folder exists.") { vm, a in .bool(vm.kernel.fs.exists(try at(vm.proc, try a.str(0), false, false))) }
        b.add(api, "info(path)", r, "Name, size, dates and owner, or null.") { vm, a in vm.kernel.fs.stat(try at(vm.proc, try a.str(0), false, false)).map { Value(info($0, vm)) } ?? .null }
        b.add(api, "list(path?)", r, "What a folder holds.") { vm, a in Value(.arr(try vm.kernel.fs.list(try at(vm.proc, try a.optStr(0) ?? "/", false, false)).map { info($0, vm) })) }
        b.add(api, "mkdir(path)", w, "Makes a folder.") { vm, a in try vm.kernel.fs.mkdir(try at(vm.proc, try a.str(0), true, false), owner: vm.proc.appID); return .null }
        b.add(api, "remove(path)", w, api == "files" ? "Deletes a file or folder for good. Returns whether it was there." : "Deletes a file or folder for good.") { vm, a in
            let p = try at(vm.proc, try a.str(0), true, true)
            if api == "files", !vm.kernel.fs.exists(p) { return .bool(false) }
            try vm.kernel.fs.remove(p)
            return .bool(true)
        }
        b.add(api, "move(from, to)", w, "Moves or renames.") { vm, a in try vm.kernel.fs.move(try at(vm.proc, try a.str(0), true, true), try at(vm.proc, try a.str(1), true, false), owner: vm.proc.appID); return .null }
        b.add(api, "copy(from, to)", w, "Copies a file or folder.") { vm, a in
            let from = try at(vm.proc, try a.str(0), false, true)
            if api == "fs" { try vm.proc.require(.fsRead, for: "fs.copy") }
            try vm.kernel.fs.copy(from, try at(vm.proc, try a.str(1), true, false), owner: vm.proc.appID)
            return .null
        }
        b.add(api, "freeName(folder, name)", r, "A path in the folder that is not taken, such as `Note 2.txt`.") { vm, a in
            let p = vm.kernel.fs.freeName(try at(vm.proc, try a.str(0), false, false), GridFS.name(try a.str(1)))
            return .str(api == "files" ? String(p.dropFirst(vm.proc.home.count)) : p)
        }
    }
}
