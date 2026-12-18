import AppKit
import CryptoKit
import Darwin
import Foundation

struct ImportFailure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
let fm = FileManager.default
func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw ImportFailure(message) }
}
func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
func readJSON<T: Decodable>(_ path: URL, as type: T.Type) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: path))
}
func directory(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    try require(values.isDirectory == true && values.isSymbolicLink != true &&
                url.path == url.resolvingSymlinksInPath().path, "Invalid directory: \(url.path)")
}
func regular(_ url: URL, size: Int? = nil) throws {
    let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    try require(v.isRegularFile == true && v.isSymbolicLink != true &&
                url.path == url.resolvingSymlinksInPath().path &&
                (size == nil || v.fileSize == size), "Missing or incompatible file: \(url.path)")
}
extension Data {
    func u16(_ off: Int) throws -> Int {
        try require(off >= 0 && off <= count - 2, "Invalid PE offset")
        return Int(self[off]) | Int(self[off+1]) << 8
    }
    func u32(_ off: Int) throws -> Int {
        let low = try u16(off), high = try u16(off+2)
        return low | high << 16
    }
    mutating func set32(_ off: Int, _ value: Int) {
        for i in 0..<4 { self[off+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
    }
    func span(_ off: Int, _ size: Int) throws -> Data {
        try require(off >= 0 && size >= 0 && size <= count && off <= count-size, "Invalid PE extent")
        return subdata(in: off..<off+size)
    }
}
struct PE {
    let data: Data
    let optional: Int
    let sections: [(rva: Int, size: Int, offset: Int)]
    init(_ data: Data) throws {
        self.data = data
        let p = try data.u32(60)
        try require(try data.u16(0) == 0x5a4d && data.u32(p) == 0x4550 &&
                    data.u16(p+4) == 0x14c, "Expected i386 PE image")
        optional = p+24
        let length = try data.u16(p+20)
        try require(try length >= 224 && data.u16(optional) == 0x10b, "Invalid PE32 header")
        var rows: [(Int, Int, Int)] = []
        for i in 0..<(try data.u16(p+6)) {
            let at = optional + length + i*40
            rows.append((try data.u32(at+12), try data.u32(at+16), try data.u32(at+20)))
        }
        sections = rows
    }
    func fileOffset(_ rva: Int, _ size: Int) throws -> Int {
        for s in sections where rva >= s.rva && rva+size <= s.rva+s.size {
            let off = s.offset+rva-s.rva
            try require(off >= 0 && size <= data.count && off <= data.count-size, "PE section outside file")
            return off
        }
        throw ImportFailure("PE address outside file-backed sections")
    }
    func map(_ target: Int) throws -> Data {
        let base = try data.u32(optional+28)
        if base == target { return data }
        let delta = target-base, rva = try data.u32(optional+136), size = try data.u32(optional+140)
        var result = data
        let start = try fileOffset(rva,size), end = start+size
        var pos = start
        while pos < end {
            let page = try data.u32(pos), block = try data.u32(pos+4)
            try require(block >= 8 && block % 2 == 0 && block <= end-pos, "Invalid relocation block")
            for entry in stride(from: pos+8, to: pos+block, by: 2) {
                let value = try data.u16(entry), kind = value >> 12
                if kind == 0 { continue }
                try require(kind == 3, "Unsupported relocation")
                let off = try fileOffset(page+(value & 4095),4)
                result.set32(off, try data.u32(off) + delta)
            }
            pos += block
        }
        result.set32(optional+28,target)
        return result
    }
    func resource(_ kind: Int, _ id: Int, _ language: Int) throws -> Data {
        let rva = try data.u32(optional+112), size = try data.u32(optional+116)
        let root = try fileOffset(rva,size), tree = try data.span(root,size)
        var dir = 0
        for (level, wanted) in [kind,id,language].enumerated() {
            let count = try tree.u16(dir+12)+tree.u16(dir+14)
            var found: Int?
            for i in 0..<count {
                let off = dir+16+i*8
                if try tree.u32(off) == wanted { found = try tree.u32(off+4); break }
            }
            guard let entry = found else { throw ImportFailure("Missing launcher resource \(wanted)") }
            if level < 2 {
                try require(entry & 0x80000000 != 0, "Invalid resource directory")
                dir = entry & 0x7fffffff
            } else {
                try require(entry & 0x80000000 == 0, "Invalid resource leaf")
                let rva = try tree.u32(entry), size = try tree.u32(entry+4)
                return try data.span(fileOffset(rva,size),size)
            }
        }
        throw ImportFailure("Invalid resource")
    }
}
struct Profile: Decodable {
    struct Image: Decodable {
        let name, sha256, mapped_sha256, load_base: String
        let size: Int
    }
    let images: [Image]
}
struct Artwork: Decodable {
    struct Asset: Decodable {
        let name, dib_sha256: String
        let dib_bytes, resource_type, resource_id, resource_language: Int
    }
    let input_name, input_sha256: String
    let input_bytes: Int
    let assets: [Asset]
}
func copyTree(_ source: URL, _ destination: URL) throws {
    let v = try source.resourceValues(forKeys: [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey])
    try require(v.isSymbolicLink != true, "Symbolic link in game data: \(source.path)")
    if v.isDirectory == true {
        try directory(destination)
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            try copyTree(child,destination.appendingPathComponent(child.lastPathComponent))
        }
    } else {
        try regular(source)
        try fm.copyItem(at: source,to: destination)
    }
}
func runImport(source: URL, home: URL, resources: URL) throws {
    let source = source.resolvingSymlinksInPath()
    try require(!home.path.hasPrefix(source.path+"/") && !source.path.hasPrefix(home.path+"/") &&
                source.path != home.path, "Select a separate Steam installation folder")
    let profile = try readJSON(resources.appendingPathComponent("steam-profile.json"),as: Profile.self)
    let supplement = try readJSON(resources.appendingPathComponent("runtime-profile.json"),as: Profile.self)
    let art = try readJSON(resources.appendingPathComponent("launcher_assets.json"),as: Artwork.self)
    let files = try readJSON(resources.appendingPathComponent("steam-data.json"),as: [String:Int].self)
    var mapped: [(String,Data)] = []
    for (images, folder) in [(profile.images,source),(supplement.images,resources.appendingPathComponent("Runtime"))] {
        for image in images {
            let path = folder.appendingPathComponent(image.name)
            try regular(path,size:image.size)
            let data = try Data(contentsOf:path)
            try require(digest(data) == image.sha256, "Unsupported version: \(image.name)")
            let bytes = try PE(data).map(Int(image.load_base.dropFirst(2),radix:16)!)
            try require(digest(bytes) == image.mapped_sha256, "Mapping verification failed: \(image.name)")
            mapped.append((image.name,bytes))
        }
    }
    let launcher = source.appendingPathComponent(art.input_name)
    try regular(launcher,size:art.input_bytes)
    let launchBytes = try Data(contentsOf:launcher)
    try require(digest(launchBytes) == art.input_sha256, "Unsupported Steam launcher version")
    let pe = try PE(launchBytes)
    for (name,size) in files { try regular(source.appendingPathComponent(name),size:size) }
    try directory(home)
    let lockPath = home.appendingPathComponent(".import.lock")
    let fd = open(lockPath.path,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0o600)
    try require(fd >= 0, "Cannot open import lock")
    defer { close(fd) }
    try require(flock(fd,LOCK_EX|LOCK_NB)==0, "Another import or game session is active")
    let stage = home.appendingPathComponent(".import-"+UUID().uuidString)
    let dest = home.appendingPathComponent("GameData")
    try directory(stage)
    defer { try? fm.removeItem(at:stage) }
    for (name,bytes) in mapped { try bytes.write(to:stage.appendingPathComponent(name)) }
    let images = stage.appendingPathComponent("Launcher")
    try directory(images)
    for asset in art.assets {
        let dib = try pe.resource(asset.resource_type,asset.resource_id,asset.resource_language)
        try require(dib.count == asset.dib_bytes && digest(dib) == asset.dib_sha256, "Launcher artwork verification failed")
        var bmp = Data(repeating:0,count:14)
        bmp[0]=0x42; bmp[1]=0x4d; bmp.set32(2,14+dib.count); bmp.set32(10,54)
        bmp.append(dib)
        guard let bitmap = NSBitmapImageRep(data:bmp), let png = bitmap.representation(using:.png,properties:[:]) else {
            throw ImportFailure("Cannot decode launcher artwork")
        }
        try png.write(to:images.appendingPathComponent(asset.name))
    }
    let defaults = stage.appendingPathComponent("Defaults")
    try directory(defaults)
    for name in ["CONQUER.INI","REDALERT.INI"] {
        let from = source.appendingPathComponent(name)
        try regular(from)
        try fm.copyItem(at:from,to:defaults.appendingPathComponent(name))
    }
    for name in ["Client.logger.properties","ClientLauncher.logger.properties","AoCIS.logger.properties","AoCIS-Instance.logger.properties","cacert.pem"] {
        let from=source.appendingPathComponent(name)
        try regular(from)
        try fm.copyItem(at:from,to:stage.appendingPathComponent(name))
    }
    print("Copying game data...", terminator:"\n"); fflush(stdout)
    try copyTree(source.appendingPathComponent("Data"),stage.appendingPathComponent("Data"))
    for (name,size) in files { try regular(stage.appendingPathComponent(name),size:size) }
    try "PCNative cnc-remastered private runtime\n".write(to:stage.appendingPathComponent(".pcnative-cnc-stage"),atomically:true,encoding:.utf8)
    try directory(home.appendingPathComponent("State"))
    if fm.fileExists(atPath:dest.path) {
        try require(dest.resolvingSymlinksInPath().path == dest.path &&
                    fm.fileExists(atPath:dest.appendingPathComponent(".pcnative-cnc-stage").path), "Existing game directory is not a wrapper import")
        try require(renamex_np(stage.path,dest.path,UInt32(RENAME_SWAP))==0,"Cannot replace imported data")
    } else {
        try fm.moveItem(at:stage,to:dest)
    }
    print("Import complete.")
}

do {
    let args = CommandLine.arguments
    guard let source = args.first(where: {$0.hasPrefix("--game=")}),
          let home = args.first(where: {$0.hasPrefix("--home=")}) else {
        throw ImportFailure("Usage: Importer --game=STEAM_FOLDER --home=DATA_FOLDER")
    }
    let resources = URL(fileURLWithPath:args[0]).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
    try runImport(source:URL(fileURLWithPath:String(source.dropFirst(7))),home:URL(fileURLWithPath:String(home.dropFirst(7))),resources:resources)
} catch {
    fputs("\(error.localizedDescription)\n",stderr)
    exit(20)
}
