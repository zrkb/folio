import Foundation

/// Writes a zip file, which is the container of Word documents.
struct ZipArchive {
    private struct Entry {
        let name: Data
        let checksum: UInt32
        let method: UInt16
        let compressedSize: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private var contents = Data()
    private var entries: [Entry] = []

    mutating func add(_ name: String, _ data: Data) {
        // The system calls it zlib, but what it writes is the plain deflate stream that zip files use.
        let deflated = try? (data as NSData).compressed(using: .zlib) as Data
        let isSmaller = deflated.map { $0.count < data.count } ?? false
        let stored = isSmaller ? deflated ?? data : data
        let entry = Entry(
            name: Data(name.utf8), checksum: Self.checksum(of: data), method: isSmaller ? 8 : 0,
            compressedSize: UInt32(stored.count), size: UInt32(data.count), offset: UInt32(contents.count))
        entries.append(entry)
        contents.append(littleEndian: UInt32(0x0403_4B50))
        contents.append(Self.commonHeader(of: entry))
        contents.append(entry.name)
        contents.append(stored)
    }

    /// The whole file, with its index at the end.
    var data: Data {
        var directory = Data()
        for entry in entries {
            directory.append(littleEndian: UInt32(0x0201_4B50))
            directory.append(littleEndian: UInt16(20))
            directory.append(Self.commonHeader(of: entry))
            // No comment, first disk, no attributes.
            directory.append(Data(count: 10))
            directory.append(littleEndian: entry.offset)
            directory.append(entry.name)
        }
        var result = contents
        result.append(directory)
        result.append(littleEndian: UInt32(0x0605_4B50))
        result.append(littleEndian: UInt32(0))
        result.append(littleEndian: UInt16(entries.count))
        result.append(littleEndian: UInt16(entries.count))
        result.append(littleEndian: UInt32(directory.count))
        result.append(littleEndian: UInt32(contents.count))
        result.append(littleEndian: UInt16(0))
        return result
    }

    /// Fields that a file has both next to its data and in the index.
    private static func commonHeader(of entry: Entry) -> Data {
        var header = Data()
        header.append(littleEndian: UInt16(20))
        header.append(littleEndian: UInt16(0))
        header.append(littleEndian: entry.method)
        // Midnight of January 1, 1980, the first date a zip file can have.
        header.append(littleEndian: UInt16(0))
        header.append(littleEndian: UInt16(0x21))
        header.append(littleEndian: entry.checksum)
        header.append(littleEndian: entry.compressedSize)
        header.append(littleEndian: entry.size)
        header.append(littleEndian: UInt16(entry.name.count))
        header.append(littleEndian: UInt16(0))
        return header
    }

    private static let checksumTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    static func checksum(of data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { checksumTable[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ ($0 >> 8) }
    }
}

private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
