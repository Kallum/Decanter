import Foundation

struct BottleStorageLocation: Codable, Hashable, Identifiable, Sendable {
    var rootPath: String
    var name: String
    var id: String { URL(fileURLWithPath: rootPath).standardizedFileURL.path }
    var root: URL { URL(fileURLWithPath: rootPath, isDirectory: true) }

    static var local: BottleStorageLocation {
        BottleStorageLocation(rootPath: Paths.defaultBottles.path, name: "On My Mac")
    }

    var isAvailable: Bool {
        if root.path.hasPrefix("/Volumes/") {
            let parts = root.path.split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return false }
            return FileManager.default.fileExists(atPath: "/\(parts[0])/\(parts[1])")
        }
        // A folder on this Mac's own disk can always be created when the first bottle is made.
        return true
    }
}
