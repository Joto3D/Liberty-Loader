import Foundation

/// Which game resources a patch file replaces, read from its table of contents.
///
/// A patch is a Stingray archive: u32 magic `0xF0000011`, u32 type count, u32 entry count,
/// 60 more header bytes, `types × 32` bytes of type records, then `entries × 80`-byte entries that
/// start with the resource's u64 file ID and u64 type hash. Two patches for the same archive only
/// fight when they replace the same (type, file ID); otherwise the game applies both.
public enum PatchContents {
    public struct Resource: Hashable, Sendable {
        public let type: UInt64
        public let fileID: UInt64

        public init(type: UInt64, fileID: UInt64) {
            self.type = type
            self.fileID = fileID
        }
    }

    static let magic: UInt32 = 0xF000_0011
    static let headerSize = 72
    static let maxEntries = 2_000_000

    /// The resources a patch replaces, or nil when the file isn't a readable patch archive.
    public static func resources(in url: URL) -> Set<Resource>? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: headerSize), header.count == headerSize,
              u32(header, 0) == magic else { return nil }
        let types = Int(u32(header, 4)), entries = Int(u32(header, 8))
        guard types <= 4096, entries <= maxEntries else { return nil }
        let tableSize = types * 32 + entries * 80
        guard let table = try? handle.read(upToCount: tableSize), table.count == tableSize else { return nil }
        var out = Set<Resource>()
        out.reserveCapacity(entries)
        let base = types * 32
        for i in 0..<entries {
            let at = base + i * 80
            out.insert(Resource(type: u64(table, at + 8), fileID: u64(table, at)))
        }
        return out
    }

    private static func u32(_ d: Data, _ at: Int) -> UInt32 {
        d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
    }

    private static func u64(_ d: Data, _ at: Int) -> UInt64 {
        d.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
    }
}
