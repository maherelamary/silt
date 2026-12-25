import Foundation

/// Reads Android AVDs and SDK system images straight off disk.
///
/// Unlike CoreSimulator there is no daemon holding locks, and an AVD is a
/// handful of large image files, so sizes here are always allocated sizes.
public struct AndroidScanner: Sendable {

    public let avdHome: String
    public let sdkHome: String

    public init(avdHome: String? = nil, sdkHome: String? = nil) {
        let environment = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()

        self.avdHome = avdHome
            ?? environment["ANDROID_AVD_HOME"]
            ?? (home as NSString).appendingPathComponent(".android/avd")

        self.sdkHome = sdkHome
            ?? environment["ANDROID_SDK_ROOT"]
            ?? environment["ANDROID_HOME"]
            ?? (home as NSString).appendingPathComponent("Library/Android/sdk")
    }

    public func scan() -> ScanResult {
        // One `seen` set across every tree, so a file reached twice, such as a
        // hardlink, is only counted once in the total.
        var seen = Set<FileKey>()
        let avds = scanAVDs(seen: &seen)

        // An image is only unused once every emulator has said what it needs.
        var used: Set<String>?
        if let avds, avds.unreachable.isEmpty, avds.items.allSatisfy(\.isBaseKnown) {
            used = Set(avds.items.compactMap(\.baseKey))
        }
        let images = scanSystemImages(usedBy: used, seen: &seen)

        var result = ScanResult(
            items: (avds?.items ?? []) + (images ?? []), unreadIDs: avds?.unreachable ?? []
        )
        // Emulators were made to run on something, so an SDK that is not here
        // at all must be elsewhere.
        let sdkIsElsewhere = !exists(sdkHome) && avds?.items.contains { $0.baseKey != nil } == true
        if images == nil || sdkIsElsewhere { result.unread.insert(.systemImage) }
        // No emulator folder and nothing to run in one: no Android here. A
        // folder on a disk that is not connected is still a folder.
        if avds == nil, images?.isEmpty != true || Self.reach(avdHome) != .gone { result.unread.insert(.emulator) }
        return result
    }

    /// Every emulator as it is right now, without measuring any of them. nil
    /// when the folder cannot be read. It may simply be elsewhere: an app
    /// opened from Finder never sees an ANDROID_AVD_HOME set in a shell.
    func currentDevices() -> ScanResult? {
        var seen = Set<FileKey>()
        return scanAVDs(measuring: false, seen: &seen).map { ScanResult(items: $0.items, unreadIDs: $0.unreachable) }
    }

    /// Whether any other process has a file in this folder open. A running
    /// emulator keeps its own files and those of its system image open, so
    /// this does not depend on what it is called or on where its AVD lives.
    /// nil when that could not be checked.
    static func isInUse(folder: String, lsof: String = "/usr/sbin/lsof") -> Bool? {
        switch reach(folder) {
        case .gone: return false
        case .unreachable: return nil
        case .present: break
        }
        // lsof says nothing about a folder it cannot look into, which is also
        // what it says about one nobody uses. -w leaves out its warnings, which
        // can be about any other disk, so that what is left is a real error.
        guard canReadAll(of: folder),
              let result = try? Shell.run(lsof, ["-w", "-F", "pt", "+D", folder], limit: .stop(after: 30))
        else { return nil }

        // One field per line: p<process>, then f<descriptor> and t<type> for
        // each file. lsof's own filters are no help here, they widen the
        // search instead of narrowing it. A folder held open is a terminal
        // that happens to be there, not an emulator.
        var isOther = false
        for line in result.stdout.split(separator: "\n") {
            if line.first == "p" { isOther = line.dropFirst() != "\(getpid())" }
            if line.first == "t", isOther, line != "tDIR" { return true }
        }
        // It ends with 1 whether it found something or not. Anything else, or
        // a complaint, means that it did not get to look.
        return result.status <= 1 && result.stderr.isEmpty ? false : nil
    }

    private static func canReadAll(of folder: String) -> Bool {
        var isComplete = true
        let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: [],
            errorHandler: { _, _ in isComplete = false; return false }
        )
        while enumerator?.nextObject() != nil {}
        return isComplete && enumerator != nil
    }

    enum Reach { case present, gone, unreachable }

    /// Tells "does not exist" from "cannot get to it": no permission, or on a
    /// disk that is not connected.
    static func reach(_ path: String) -> Reach {
        var info = stat()
        if stat(path, &info) == 0 { return .present }
        guard errno == ENOENT || errno == ENOTDIR else { return .unreachable }
        return isOnMissingDisk(path) ? .unreachable : .gone
    }

    /// Walks down to the first part that is missing, following links on the
    /// way. Any folder above can be the one that was moved to another disk.
    private static func isOnMissingDisk(_ path: String) -> Bool {
        var rest = path.split(separator: "/").map(String.init)
        var here = "/"
        var links = 0
        while !rest.isEmpty {
            let part = rest.removeFirst()
            if part == "." { continue }
            if part == ".." { here = (here as NSString).deletingLastPathComponent; continue }

            let next = (here as NSString).appendingPathComponent(part)
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: next) {
                links += 1
                guard links <= 32 else { return false }
                if target.hasPrefix("/") { here = "/" }
                rest = target.split(separator: "/").map(String.init) + rest
            } else if FileManager.default.fileExists(atPath: next) {
                here = next
            } else {
                return here == "/Volumes"
            }
        }
        return false
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: - AVDs

    private struct AVD {
        let id: String
        /// What the emulator and adb call it.
        let name: String
        let folder: String
        /// nil for a folder left behind without one.
        let ini: String?
        let links: [String]
    }

    /// `<name>.ini` is what makes an emulator, and says where its folder is.
    /// The folder can be anywhere and have any name. A `.avd` folder no .ini
    /// points to cannot be started any more, but still takes up space.
    private func findAVDs() -> (found: [AVD], unreachable: Set<String>)? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: avdHome) else { return nil }
        let home = avdHome as NSString

        var found: [AVD] = []
        var unreachable = Set<String>()
        // Two .ini files can point to one folder. Both get the same spelling of
        // its path, which is how `Inventory.sharedFolderNote` recognises them.
        var claimed: [FileKey: String] = [:]

        for entry in entries.sorted() where entry.hasSuffix(".ini") {
            let name = String(entry.dropLast(4))
            let ini = home.appendingPathComponent(entry)
            let places: [String]
            let settings = Self.readIni(at: ini)
            if let settings {
                // The second is the fallback the emulator itself uses, for a
                // folder that was moved along with everything around it.
                places = [
                    settings["path"],
                    settings["path.rel"].map { (home.deletingLastPathComponent as NSString).appendingPathComponent($0) },
                ].compactMap { $0 }
            } else {
                places = [home.appendingPathComponent(name + ".avd")]
            }

            let reached = places.map { (path: $0, reach: Self.reach($0)) }
            if let path = reached.first(where: { $0.reach == .present })?.path {
                var folder = Self.resolved(path)
                switch Self.isEmulatorFolder(folder) {
                case .some(true):
                    if let key = DiskUsage.allocated(atPath: folder)?.key {
                        folder = claimed[key] ?? folder
                        claimed[key] = folder
                    }
                    found.append(AVD(
                        id: "avd:" + name, name: name, folder: folder, ini: ini,
                        links: Self.links(to: folder, among: [path, home.appendingPathComponent(name + ".avd")])
                    ))
                case .some(false): break
                case .none: unreachable.insert("avd:" + name)
                }
            } else if settings == nil || reached.contains(where: { $0.reach == .unreachable }) {
                // An .ini that cannot be read may point anywhere.
                unreachable.insert("avd:" + name)
            }
        }

        let taken = unreachable.union(found.map(\.id))
        for entry in entries.sorted() where entry.hasSuffix(".avd") {
            let path = home.appendingPathComponent(entry)
            let folder = Self.resolved(path)
            // A folder in here is an emulator's by its name. The name of a link
            // says nothing about what it leads to.
            if DiskUsage.isLink(path), Self.isEmulatorFolder(folder) != true { continue }
            guard isFolder(folder), let key = DiskUsage.allocated(atPath: folder)?.key,
                  claimed.updateValue(folder, forKey: key) == nil else { continue }
            let name = String(entry.dropLast(4))
            let id = "avd:" + (taken.contains("avd:" + name) ? entry : name)
            found.append(AVD(id: id, name: name, folder: folder, ini: nil, links: Self.links(to: folder, among: [path])))
        }
        return (found, unreachable)
    }

    /// Deleting an emulator deletes the folder its .ini points to, and that is
    /// just a line of text. So the folder has to look like an emulator's, and
    /// can never be the home folder or one above it. nil when it might be one
    /// but does not clearly look it.
    static func isEmulatorFolder(_ path: String) -> Bool? {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        if !holdsHome(path) {
            if path.hasSuffix(".avd") { return true }
            let telltale: Set = [
                "AVD.conf", "hardware-qemu.ini", "sdcard.img",
                "userdata.img", "userdata-qemu.img", "userdata-qemu.img.qcow2",
            ]
            if files.contains("config.ini"), !telltale.isDisjoint(with: files) { return true }
        }
        return files.contains("config.ini") ? nil : false
    }

    private static func holdsHome(_ path: String) -> Bool {
        (resolved(NSHomeDirectory()) + "/").hasPrefix(path == "/" ? path : path + "/")
    }

    /// The same for a system image that is reached through a link. Inside the
    /// SDK its place says what it is, but a link can lead anywhere. Both files,
    /// because either can be found in other places too.
    static func isImageFolder(_ path: String) -> Bool {
        guard !holdsHome(path), let files = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        return Set(["system.img", "source.properties"]).isSubset(of: files)
    }

    /// Those of these paths that are links to this folder.
    private static func links(to folder: String, among paths: [String]) -> [String] {
        // Without the slash an .ini may end its path with, which would make it
        // the folder instead of the link.
        let paths = paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        return Set(paths).sorted().filter { DiskUsage.isLink($0) && key($0) == key(folder) }
    }

    /// What tells one folder from another, however its path is written.
    private static func key(_ path: String) -> FileKey? { DiskUsage.allocated(atPath: resolved(path))?.key }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// `unreachable` holds the ids of emulators that exist but whose folder
    /// cannot be read. nil when the emulators cannot be listed at all.
    private func scanAVDs(
        measuring: Bool = true, seen: inout Set<FileKey>
    ) -> (items: [DiskItem], unreachable: Set<String>)? {
        guard let avds = findAVDs() else { return nil }

        var results: [DiskItem] = []
        for avd in avds.found {
            let name = avd.name
            let configPath = (avd.folder as NSString).appendingPathComponent("config.ini")
            let config = Self.readIni(at: configPath) ?? [:]

            let sysdir = config["image.sysdir.1"].map(imageKey)
            // Without a config.ini it cannot start, so it needs nothing.
            let isBaseKnown = sysdir != nil || Self.reach(configPath) == .gone

            // "system-images/android-36/google_apis/arm64-v8a"
            let parts = sysdir?.components(separatedBy: "/") ?? []
            let image = parts.lastIndex(of: "system-images").map { Array(parts[$0...]) } ?? []
            var detail: String
            if !isBaseKnown {
                detail = "Could not read what it runs on"
            } else if let sysdir, isMissing(image: sysdir) {
                detail = "Its system image is not installed"
            } else if image.count >= 3 {
                detail = Self.imageName(apiDirectory: image[1], tag: image[2])
            } else {
                detail = "Android emulator"
            }
            if avd.ini == nil { detail += ", no longer in Android Studio" }

            results.append(DiskItem(
                id: avd.id,
                name: Self.displayName(config["avd.ini.displayname"], folder: name),
                detail: detail,
                platform: .android,
                kind: .emulator,
                path: avd.folder,
                bytes: measuring ? DiskUsage.treeSize(atPath: avd.folder, seen: &seen) : 0,
                isRunning: Self.isRunning(avdPath: avd.folder),
                baseKey: sysdir,
                isBaseKnown: isBaseKnown,
                iniPath: avd.ini,
                links: avd.links,
                addedAt: DiskUsage.created(atPath: avd.folder),
                iniAddedAt: avd.ini.flatMap(DiskUsage.created),
                lastUsed: Self.lastStarted(avdPath: avd.folder),
                form: Self.form(ofDevice: config["hw.device.name"] ?? name)
            ))
        }
        return (results, avds.unreachable)
    }

    /// What ties an emulator to its image: the folder of the image, from the
    /// SDK down. The emulator also takes a full path, which is the same image
    /// when it leads into this SDK and stays a full path when it does not.
    private func imageKey(_ setting: String) -> String {
        guard setting.hasPrefix("/") else { return setting.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        // As written first: a folder inside the SDK can be a link out of it.
        let written = URL(fileURLWithPath: setting).standardizedFileURL.path
        let sdk = URL(fileURLWithPath: sdkHome).standardizedFileURL.path
        for (folder, root) in [(written, sdk), (Self.resolved(written), Self.resolved(sdk))]
        where folder.hasPrefix(root + "/") {
            return String(folder.dropFirst(root.count + 1))
        }
        // It can still be the folder an image in the SDK links to.
        guard let key = Self.key(written) else { return written }
        return imageFolders()?.first { Self.key($0.path) == key }?.relative ?? written
    }

    /// Only said when there is an SDK to look in: with none at the expected
    /// path, every image would seem to be missing.
    private func isMissing(image: String) -> Bool {
        if image.hasPrefix("/") { return Self.reach(image) == .gone }
        return exists(sdkHome) && Self.reach((sdkHome as NSString).appendingPathComponent(image)) == .gone
    }

    /// The emulator creates lock files when it starts and often leaves them
    /// behind, with the number of a process that is long gone. So a lock only
    /// says it is worth asking who has the emulator's files open, and is only
    /// believed by itself when that cannot be answered.
    static func isRunning(avdPath: String) -> Bool {
        let locked = ["hardware-qemu.ini.lock", "multiinstance.lock"].contains {
            FileManager.default.fileExists(atPath: (avdPath as NSString).appendingPathComponent($0))
        }
        return locked && isInUse(folder: avdPath) != false
    }

    // MARK: - System images

    private struct ImageFolder {
        let api: String, tag: String, abi: String
        let isOnlyABI: Bool
        let path: String
        /// From the SDK down, which is how an emulator names it.
        var relative: String { "system-images/\(api)/\(tag)/\(abi)" }
    }

    /// nil when the images cannot be read.
    private func imageFolders() -> [ImageFolder]? {
        let root = (sdkHome as NSString).appendingPathComponent("system-images")
        switch Self.reach(root) {
        case .gone: return []
        case .unreachable: return nil
        case .present: break
        }
        guard let apiLevels = folders(in: root) else { return nil }

        var found: [ImageFolder] = []
        for api in apiLevels {
            let apiPath = (root as NSString).appendingPathComponent(api)
            guard let tags = folders(in: apiPath) else { return nil }

            for tag in tags {
                let tagPath = (apiPath as NSString).appendingPathComponent(tag)
                guard let abis = folders(in: tagPath) else { return nil }
                found += abis.map {
                    ImageFolder(
                        api: api, tag: tag, abi: $0, isOnlyABI: abis.count == 1,
                        path: (tagPath as NSString).appendingPathComponent($0)
                    )
                }
            }
        }
        return found
    }

    /// `used` is nil when the emulators could not be listed. No image is
    /// called unused then. Returns nil when the images cannot be read.
    private func scanSystemImages(usedBy used: Set<String>?, seen: inout Set<FileKey>) -> [DiskItem]? {
        guard let images = imageFolders() else { return nil }
        let keys = images.map { Self.key($0.path) }
        let sdk = Self.resolved(sdkHome) as NSString

        return zip(images, keys).map { image, key in
            // Nothing measures, checks or empties a folder through a link. Any
            // folder on the way down from the SDK can be one.
            let target = Self.resolved(image.path)
            let isElsewhere = target != sdk.appendingPathComponent(image.relative)
            let folder = isElsewhere ? target : image.path

            var reason: String?
            if keys.filter({ $0 == key }).count > 1 {
                reason = "Another system image leads to the same folder"
            } else if isElsewhere, !Self.isImageFolder(folder) {
                reason = "A link leads here, and the folder does not look like a system image"
            }
            let isOrphan = used.map { !$0.contains(image.relative) } ?? false

            return DiskItem(
                id: "sysimg:" + image.relative,
                name: Self.imageName(apiDirectory: image.api, tag: image.tag)
                    + (image.isOnlyABI ? "" : " (\(image.abi))"),
                detail: "System image, " + image.api.replacingOccurrences(of: "android-", with: "API ") + ", " + image.abi,
                platform: .android,
                kind: .systemImage,
                path: folder,
                bytes: DiskUsage.treeSize(atPath: folder, seen: &seen),
                isRunning: false,
                isOrphan: isOrphan,
                orphanReason: isOrphan ? "No emulator uses it" : nil,
                baseKey: image.relative,
                isDeletable: reason == nil,
                undeletableReason: reason,
                isUsageKnown: used != nil,
                links: DiskUsage.isLink(image.path) ? [image.path] : [],
                addedAt: DiskUsage.created(atPath: folder)
            )
        }
    }

    /// The visible folders directly inside one. nil when it cannot be listed,
    /// or when one of them is a link to a disk that is not connected.
    private func folders(in path: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var folders: [String] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let entry = (path as NSString).appendingPathComponent(name)
            if isFolder(entry) {
                folders.append(name)
            } else if Self.reach(entry) == .unreachable {
                return nil
            }
        }
        return folders
    }

    // MARK: - Names

    private static let releases: [Int: String] = [
        21: "5.0", 22: "5.1", 23: "6", 24: "7.0", 25: "7.1", 26: "8.0", 27: "8.1", 28: "9",
        29: "10", 30: "11", 31: "12", 32: "12L", 33: "13", 34: "14", 35: "15", 36: "16", 37: "17",
    ]

    /// "android-36", "google_apis_ps16k" -> "Android 16, 16 KB pages".
    ///
    /// Plain Google APIs is the usual choice, so it goes without saying and
    /// only the variants are spelled out.
    static func imageName(apiDirectory: String, tag: String) -> String {
        var base = tag
        var pages: String?
        for suffix in ["_ps16k", "page_size_16kb"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            pages = "16 KB pages"
        }

        let variant: String?
        switch base {
        case "", "google_apis": variant = nil
        case "google_apis_playstore": variant = "Google Play"
        case "default": variant = "AOSP"
        case "android-tv": variant = "TV"
        case "google-tv": variant = "Google TV"
        case "android-wear": variant = "Wear OS"
        default: variant = base.replacingOccurrences(of: "_", with: " ")
        }
        return [versionName(apiDirectory), variant, pages].compactMap { $0 }.joined(separator: ", ")
    }

    /// "android-36" -> "Android 16". Minor and extension levels keep their API
    /// number, and an unknown or preview level keeps its own name.
    static func versionName(_ directory: String) -> String {
        let level = directory.hasPrefix("android-") ? String(directory.dropFirst("android-".count)) : directory
        let digits = level.prefix { $0.isNumber }
        guard let api = Int(digits) else { return "Android \(level) preview" }
        guard let release = releases[api] else { return "Android API \(level)" }
        let extra = level.dropFirst(digits.count)
        return extra.isEmpty || extra == ".0" ? "Android \(release)" : "Android \(release) (API \(level))"
    }

    /// The name Android Studio shows, falling back to the folder's.
    static func displayName(_ configured: String?, folder: String) -> String {
        if let configured, !configured.isEmpty { return configured }
        return folder.replacingOccurrences(of: "_", with: " ")
    }

    static func form(ofDevice name: String) -> FormFactor {
        let name = name.lowercased()
        if name.contains("fold") { return .foldable }
        if name.contains("tablet") { return .tablet }
        if name.contains("wear") || name.contains("watch") { return .watch }
        if name.hasPrefix("tv") || name.contains("_tv") { return .tv }
        return .phone
    }

    /// The emulator touches both of these on every start. `hardware-qemu.ini`
    /// looks like the obvious choice but is not rewritten each time.
    private static func lastStarted(avdPath: String) -> Date? {
        ["bootcompleted.ini", "emu-launch-params.txt"].compactMap { name -> Date? in
            let path = (avdPath as NSString).appendingPathComponent(name)
            return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }.max()
    }

    // MARK: - Helpers

    /// Minimal key=value reader for config.ini. Blank lines and # comments
    /// skipped. nil when the file cannot be read. One stray letter in another
    /// encoding is no reason to give up on the rest.
    static func readIni(at path: String) -> [String: String]? {
        guard let data = FileManager.default.contents(atPath: path),
              let contents = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        var values: [String: String] = [:]
        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        return values
    }

    /// The emulator refuses to start without room for its data partition and a
    /// fifth on top: "need 7372.80 MB" for one of 6 GB. It only looks when it
    /// has to create the partition, which is what it does after a wipe.
    static func spaceToStart(avdPath: String) -> Int64? {
        readIni(at: (avdPath as NSString).appendingPathComponent("config.ini"))?["disk.dataPartition.size"]
            .flatMap(size)
            .map { $0 / 5 * 6 }
    }

    /// "6442450944", "6G", "800M", "2048MB"
    static func size(_ text: String) -> Int64? {
        let digits = text.prefix { $0.isNumber }
        guard let number = Int64(digits) else { return nil }
        let units: [String: Int64] = ["": 1, "K": 1 << 10, "M": 1 << 20, "G": 1 << 30, "T": 1 << 40]
        var unit = text.dropFirst(digits.count).trimmingCharacters(in: .whitespaces).uppercased()
        if unit.count > 1, unit.hasSuffix("B") { unit.removeLast() }
        guard let factor = units[unit] else { return nil }
        let (bytes, overflow) = number.multipliedReportingOverflow(by: factor)
        // Nobody has a petabyte partition; that is a typing mistake.
        return overflow || bytes > 1 << 50 ? nil : bytes
    }
}
