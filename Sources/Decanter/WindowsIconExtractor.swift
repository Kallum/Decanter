import Foundation
import ImageIO

/// Reads the largest Windows icon resource from a PE executable, as PNG data.
/// PNG-compressed icons are returned as they are; bitmap (DIB) icons are converted with ImageIO.
enum WindowsIconExtractor {
    static func pngIcon(from executable: URL) -> Data? {
        guard let data = try? Data(contentsOf: executable, options: .mappedIfSafe),
              data.count > 0x100,
              let peRaw = u32(data, 0x3C), peRaw < data.count else { return nil }
        let pe = Int(peRaw)
        guard
              data.slice(pe, 4) == Data([0x50, 0x45, 0, 0]),
              let sectionCount = u16(data, pe + 6),
              let optionalSize = u16(data, pe + 20) else { return nil }

        let optional = pe + 24
        guard let magic = u16(data, optional) else { return nil }
        let directories = optional + (magic == 0x20B ? 112 : 96)
        guard let resourceRVA = u32(data, directories + 16), resourceRVA > 0 else { return nil }
        let sectionsStart = optional + Int(optionalSize)
        var sections: [(rva: Int, virtualSize: Int, rawSize: Int, rawOffset: Int)] = []
        for index in 0..<Int(sectionCount) {
            let section = sectionsStart + index * 40
            guard let virtualSize = u32(data, section + 8), let rva = u32(data, section + 12),
                  let rawSize = u32(data, section + 16), let rawOffset = u32(data, section + 20) else { return nil }
            sections.append((Int(rva), Int(virtualSize), Int(rawSize), Int(rawOffset)))
        }
        func fileOffset(_ rva: Int) -> Int? {
            guard let section = sections.first(where: { rva >= $0.rva && rva < $0.rva + max($0.virtualSize, $0.rawSize) }) else { return nil }
            let offset = section.rawOffset + rva - section.rva
            return offset < section.rawOffset + section.rawSize && offset < data.count ? offset : nil
        }
        guard let root = fileOffset(Int(resourceRVA)) else { return nil }

        func entries(_ relative: Int) -> [(id: Int, target: Int, directory: Bool)] {
            let base = root + relative
            guard let named = u16(data, base + 12), let ids = u16(data, base + 14) else { return [] }
            let count = Int(named) + Int(ids)
            return (0..<count).compactMap { i in
                let entry = base + 16 + i * 8
                guard let name = u32(data, entry), let target = u32(data, entry + 4) else { return nil }
                return (name & 0x80000000 == 0 ? Int(name & 0xFFFF) : -1,
                        Int(target & 0x7FFFFFFF), target & 0x80000000 != 0)
            }
        }
        func directory(_ parent: Int, id: Int) -> Int? {
            entries(parent).first(where: { $0.id == id && $0.directory })?.target
        }
        func resourceData(_ parent: Int, id: Int? = nil) -> Data? {
            guard let selected = entries(parent).first(where: { (id == nil || $0.id == id!) && !$0.directory }) else { return nil }
            let record = root + selected.target
            guard let rva = u32(data, record), let size = u32(data, record + 4), let offset = fileOffset(Int(rva)) else { return nil }
            return data.slice(offset, Int(size))
        }

        guard let groupDirectory = directory(0, id: 14),
              let groupName = entries(groupDirectory).first(where: { $0.directory })?.target,
              let group = resourceData(groupName), group.count >= 20,
              u16(group, 2) == 1, let count = u16(group, 4) else { return nil }
        let icons = Array(0..<Int(count)).compactMap { index -> (id: Int, area: Int, size: Int, entry: Int)? in
            let entry = 6 + index * 14
            guard let size = u32(group, entry + 8), let id = u16(group, entry + 12) else { return nil }
            let width = group[entry] == 0 ? 256 : Int(group[entry])
            let height = group[entry + 1] == 0 ? 256 : Int(group[entry + 1])
            return (Int(id), width * height, Int(size), entry)
        }.sorted { $0.area > $1.area }

        guard let iconDirectory = directory(0, id: 3) else { return nil }
        func image(_ icon: (id: Int, area: Int, size: Int, entry: Int)) -> Data? {
            guard let nameDirectory = directory(iconDirectory, id: icon.id) else { return nil }
            return resourceData(nameDirectory)
        }
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        for icon in icons {
            if let data = image(icon), data.count >= 8, data.prefix(8) == png { return data }
        }
        // Many programs (Unity games, for one) store icons as Windows bitmaps instead of PNG. Wrap the
        // largest in a one-image .ico file and let ImageIO turn it into a PNG.
        for icon in icons {
            guard let bitmap = image(icon), bitmap.count >= 40, let header = group.slice(icon.entry, 12) else { continue }
            var ico = Data([0, 0, 1, 0, 1, 0])
            ico.append(header.prefix(8))
            ico.append(contentsOf: withUnsafeBytes(of: UInt32(bitmap.count).littleEndian, Array.init))
            ico.append(contentsOf: withUnsafeBytes(of: UInt32(22).littleEndian, Array.init))
            ico.append(bitmap)
            if let converted = pngData(fromImageFile: ico) { return converted }
        }
        return nil
    }

    private static func pngData(fromImageFile data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }
}

private extension Data {
    func slice(_ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset + count <= self.count else { return nil }
        return self.subdata(in: offset..<(offset + count))
    }
}
