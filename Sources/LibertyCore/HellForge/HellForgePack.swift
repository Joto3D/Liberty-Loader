import Foundation

/// Turns a Liberty Loader mod into a HellForge cosmetic pack.
///
/// `mod-add` takes a cosmetic pack's `manifest.json` (HD2 Mod Manager's
/// format) and copies the folder around it into HellForge's `mods`. HellForge
/// reads that format a little differently from Liberty Loader, so each mod is
/// first copied (an APFS clone, so nearly free) into a staging folder and given
/// a manifest HellForge reads the way Liberty Loader deploys:
///
/// - `Guid` is the Liberty Loader mod's id, so HellForge's id is always
///   `pack.<uuid>` and survives updates and renames.
/// - Legacy manifests (options as bare folder names) become Version 1 objects;
///   HellForge refuses the bare form.
/// - Option and variant names are made unique: HellForge switches them by name.
/// - Includes that are missing or outside the mod are dropped; HellForge refuses
///   a pack that names a folder it does not have, Liberty Loader skips it.
/// - With options, patches at the mod's root are moved aside: Liberty Loader
///   deploys only the chosen options' folders, HellForge would always stage them.
/// - Without options, HellForge stages only root patches while Liberty Loader
///   takes every patch in the mod, so the folders holding the rest become one
///   option.
/// - Patch names with upper-case hex are lower-cased; HellForge matches lower case only.
///
/// One difference stays: an included folder counts only for its own files in
/// HellForge, as in HD2 Mod Manager, while Liberty Loader also deploys patches
/// in folders below it. Where those are a sub-option's variants, HellForge
/// stages the chosen variant only.
public enum HellForgePack {
    /// The folder patches at the root are moved to when options decide what deploys.
    public static let unusedRootFolder = "liberty-unused-root-patches"
    /// The option that holds every patch folder of a mod without options.
    public static let allFilesOption = "All files"

    /// What Liberty Loader knows about one of its mods. A value, so the sync can
    /// run off the main thread while the store keeps changing.
    public struct Source: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var description: String?
        public var enabled: Bool
        public var folder: URL
        /// Changes when the mod's files are replaced (an update), so HellForge gets the new copy.
        public var folderName: String
        public var manifest: ModManifest?
        public var chosenOptions: Set<Int>
        public var chosenSubOptions: [Int: Int]
        /// Relative path of an image to show on HellForge's Mods page.
        public var iconPath: String?

        public init(id: UUID, name: String, description: String? = nil, enabled: Bool, folder: URL,
                    folderName: String? = nil, manifest: ModManifest? = nil,
                    chosenOptions: Set<Int> = [], chosenSubOptions: [Int: Int] = [:], iconPath: String? = nil) {
            self.id = id
            self.name = name
            self.description = description
            self.enabled = enabled
            self.folder = folder
            self.folderName = folderName ?? folder.lastPathComponent
            self.manifest = manifest
            self.chosenOptions = chosenOptions
            self.chosenSubOptions = chosenSubOptions
            self.iconPath = iconPath
        }

        public init(mod: InstalledMod, store: ModStore) {
            let folder = store.folderURL(for: mod)
            let icon = store.previewImageURL(for: mod).flatMap { url -> String? in
                let base = folder.standardizedFileURL.path + "/"
                let path = url.standardizedFileURL.path
                return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
            }
            self.init(id: mod.id, name: mod.name, description: mod.description ?? store.manifest(for: mod)?.description,
                      enabled: mod.enabled, folder: folder, folderName: mod.folderName,
                      manifest: store.manifest(for: mod), chosenOptions: mod.chosenOptions,
                      chosenSubOptions: mod.chosenSubOptions, iconPath: icon)
        }

        /// What the sync record stores; a different stamp means "add again".
        public var stamp: String { "\(HellForgePack.formatVersion):\(folderName)" }
    }

    /// Bumped when the staged layout changes, so packs added by an older build are re-added.
    public static let formatVersion = 1

    /// The manifest written for HellForge (HD2 Mod Manager's Version 1 format).
    public struct Manifest: Codable, Equatable, Sendable {
        public struct Option: Codable, Equatable, Sendable {
            public var name: String
            public var description: String
            public var image: String?
            public var include: [String]
            public var subOptions: [Option]?

            enum CodingKeys: String, CodingKey {
                case name = "Name", description = "Description", image = "Image"
                case include = "Include", subOptions = "SubOptions"
            }
        }

        public var version = 1
        public var guid: String
        public var name: String
        public var description: String
        public var iconPath: String?
        public var options: [Option]

        enum CodingKeys: String, CodingKey {
            case version = "Version", guid = "Guid", name = "Name", description = "Description"
            case iconPath = "IconPath", options = "Options"
        }
    }

    /// A pack's options as HellForge's `mod-pack` sets them: by name.
    public struct Choice: Equatable, Sendable {
        /// Options switched off.
        public var off: Set<String>
        /// The variant picked for each option that has variants.
        public var variants: [String: String]

        public init(off: Set<String> = [], variants: [String: String] = [:]) {
            self.off = off
            self.variants = variants
        }
    }

    /// Everything decided about one mod before anything is copied.
    public struct Layout: Equatable, Sendable {
        public var manifest: Manifest
        /// Nil for a pack without options (its root patches are the whole mod).
        public var choice: Choice?
        /// Root patch files to move into `unusedRootFolder`.
        public var rootPatchesToMove: [String]
        /// Includes that were dropped, for the report.
        public var droppedIncludes: [String]
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noPatches(String)

        public var errorDescription: String? {
            switch self {
            case .noPatches(let name):
                return String(localized: "“\(name)” has no patch files HellForge could load.")
            }
        }
    }

    /// The id HellForge gives the pack Liberty Loader adds.
    public static func packID(for id: UUID) -> String {
        "pack." + id.uuidString.lowercased()
    }

    /// The id HellForge would give this mod's own files if they were added to it
    /// directly: `pack.<Guid>`, or `pack.<name as a slug>` without a usable Guid.
    /// A mod already in HellForge under this id is not added a second time.
    public static func originalPackID(for source: Source) -> String {
        if let guid = source.manifest?.guid, let uuid = UUID(uuidString: guid) {
            return "pack." + uuid.uuidString.lowercased()
        }
        return "pack." + slug(source.manifest?.name ?? source.name)
    }

    /// HellForge's `CosmeticPacks.Slug`: lower case, runs of anything but
    /// `a-z0-9-` as one hyphen, at most 58 characters.
    public static func slug(_ name: String) -> String {
        var out = ""
        var pendingHyphen = false
        for scalar in name.lowercased().unicodeScalars {
            let ok = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
            if ok {
                if pendingHyphen { out.append("-"); pendingHyphen = false }
                out.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
        }
        if pendingHyphen { out.append("-") }
        var slug = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { return "pack" }
        if slug.count > 58 {
            slug = String(slug.prefix(58))
            while slug.hasSuffix("-") { slug.removeLast() }
        }
        return slug
    }

    /// Name of the folder the pack gets in HellForge's `mods`.
    public static func folderName(for source: Source) -> String {
        var name = source.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 80 { name = String(name.prefix(80)).trimmingCharacters(in: .whitespaces) }
        if name.isEmpty { name = source.id.uuidString }
        return "\(name) (Liberty Loader)"
    }

    // MARK: - Layout

    public static func layout(for source: Source) throws -> Layout {
        let root = source.folder.standardizedFileURL
        let patchDirs = directoriesWithPatches(in: root)
        guard !patchDirs.isEmpty else { throw Failure.noPatches(source.name) }
        let rootPatches = patchFiles(in: root)

        var manifest = Manifest(guid: source.id.uuidString.lowercased(), name: source.name,
                                description: source.description ?? source.manifest?.description ?? "",
                                iconPath: iconPath(for: source, root: root), options: [])

        guard let liberty = source.manifest, !liberty.options.isEmpty else {
            // Liberty Loader deploys every patch in the mod; HellForge only the root's
            // without an option, so the other folders become one.
            let nested = patchDirs.filter { !$0.isEmpty }
            if !nested.isEmpty {
                manifest.options = [Manifest.Option(name: allFilesOption, description: "", image: nil,
                                                    include: nested, subOptions: nil)]
            }
            return Layout(manifest: manifest, choice: nested.isEmpty ? nil : Choice(),
                          rootPatchesToMove: [], droppedIncludes: [])
        }

        var dropped: [String] = []
        func includes(_ list: [String]) -> [String] {
            var seen = Set<String>()
            return list.compactMap { raw -> String? in
                guard let rel = existingFolder(raw, in: root) else {
                    if !raw.trimmingCharacters(in: .whitespaces).isEmpty { dropped.append(raw) }
                    return nil
                }
                return seen.insert(rel.lowercased()).inserted ? rel : nil
            }
        }

        var names = UniqueNames()
        let chosen = Set(source.chosenOptions.filter { $0 >= 0 && $0 < liberty.options.count })
        let effectiveChosen = chosen.isEmpty ? [0] : chosen
        var choice = Choice()
        for (index, option) in liberty.options.enumerated() {
            let name = names.take(option.name, fallback: "Option \(index + 1)")
            var subNames = UniqueNames()
            let subs = option.subOptions.enumerated().map { subIndex, sub in
                Manifest.Option(name: subNames.take(sub.name, fallback: "Variant \(subIndex + 1)"),
                                description: sub.description ?? "", image: nil,
                                include: includes(sub.include), subOptions: nil)
            }
            manifest.options.append(Manifest.Option(
                name: name, description: option.description ?? "", image: nil,
                include: includes(option.include), subOptions: subs.isEmpty ? nil : subs))
            if !effectiveChosen.contains(index) { choice.off.insert(name) }
            if !subs.isEmpty {
                let picked = min(max(source.chosenSubOptions[index] ?? 0, 0), subs.count - 1)
                choice.variants[name] = subs[picked].name
            }
        }
        return Layout(manifest: manifest, choice: choice, rootPatchesToMove: rootPatches, droppedIncludes: dropped)
    }

    // MARK: - Staging

    /// Copies the mod into `directory` as HellForge should see it and returns
    /// the `manifest.json` to give `mod-add`.
    @discardableResult
    public static func stage(_ source: Source, layout: Layout, in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(folderName(for: source), isDirectory: true)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: source.folder, to: target) // clonefile on APFS

        // HellForge would read these as a HellForge mod or a nested pack instead.
        for name in ["hellforge-mod.json", "manifest.json"] {
            let url = target.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        try lowercasePatchNames(in: target)
        if !layout.rootPatchesToMove.isEmpty {
            let aside = target.appendingPathComponent(unusedRootFolder, isDirectory: true)
            try fm.createDirectory(at: aside, withIntermediateDirectories: true)
            for file in layout.rootPatchesToMove {
                let from = target.appendingPathComponent(file.lowercased())
                let existing = fm.fileExists(atPath: from.path) ? from : target.appendingPathComponent(file)
                guard fm.fileExists(atPath: existing.path) else { continue }
                try fm.moveItem(at: existing, to: aside.appendingPathComponent(existing.lastPathComponent))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifestURL = target.appendingPathComponent(CosmeticManifestName)
        try encoder.encode(layout.manifest).write(to: manifestURL, options: .atomic)
        return manifestURL
    }

    static let CosmeticManifestName = "manifest.json"

    // MARK: - Helpers

    /// `include` as a path relative to `root` with `/` separators, when it names
    /// a folder inside the mod.
    static func existingFolder(_ include: String, in root: URL) -> String? {
        let cleaned = include.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        let url = root.appendingPathComponent(cleaned).standardizedFileURL
        let base = root.standardizedFileURL.path
        guard url.path.hasPrefix(base + "/") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return String(url.path.dropFirst(base.count + 1))
    }

    static func iconPath(for source: Source, root: URL) -> String? {
        let candidates = [source.manifest?.iconPath, source.iconPath].compactMap { $0 }
        for candidate in candidates {
            let rel = candidate.replacingOccurrences(of: "\\", with: "/")
            guard !rel.isEmpty else { continue }
            let url = root.appendingPathComponent(rel).standardizedFileURL
            if url.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: url.path) { return rel }
        }
        return nil
    }

    /// Patch file names directly in `folder`.
    static func patchFiles(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { PatchSet.parse(fileName: $0) != nil }
            .sorted()
    }

    /// Folders (relative, "" for the root) that directly hold a main patch file, sorted.
    static func directoriesWithPatches(in root: URL) -> [String] {
        var dirs = Set<String>()
        let base = root.standardizedFileURL.path
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                guard let parsed = PatchSet.parse(fileName: url.lastPathComponent), parsed.suffix.isEmpty else { continue }
                let dir = url.deletingLastPathComponent().standardizedFileURL.path
                dirs.insert(dir == base ? "" : String(dir.dropFirst(base.count + 1)))
            }
        }
        return dirs.sorted()
    }

    static func lowercasePatchNames(in root: URL) throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        var renames: [(URL, URL)] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            guard let parsed = PatchSet.parse(fileName: name) else { continue }
            let lower = "\(parsed.hash).patch_\(parsed.index)\(parsed.suffix)"
            if lower != name { renames.append((url, url.deletingLastPathComponent().appendingPathComponent(lower))) }
        }
        for (from, to) in renames {
            // Case-insensitive APFS sees both names as one file: go through a temporary name.
            let temp = from.deletingLastPathComponent().appendingPathComponent(".liberty-rename-\(UUID().uuidString)")
            try fm.moveItem(at: from, to: temp)
            try fm.moveItem(at: temp, to: to)
        }
    }

    /// Gives each name once, as "Name", "Name (2)", ...
    struct UniqueNames {
        private var used = Set<String>()

        mutating func take(_ raw: String, fallback: String) -> String {
            let base = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : raw
            var name = base
            var n = 2
            while used.contains(name) {
                name = "\(base) (\(n))"
                n += 1
            }
            used.insert(name)
            return name
        }
    }
}
