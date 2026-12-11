import Foundation

/// Gives each bottle its own Desktop, Documents, Downloads, Music, Pictures and Videos.
///
/// Wine links those folders in drive_c/users/<name>/ to the Mac user's own folders, so Windows
/// programs would put shortcuts on the Mac Desktop (a game's "Create desktop shortcut" → a .url file)
/// and files in the Mac's Documents. Decanter replaces each link with a real folder inside the bottle.
/// Only the links are removed; nothing in the Mac's folders is touched. Wine can put the links back
/// when it updates a prefix, so this runs again whenever Decanter starts a program or reloads.
enum BottleFolders {
    static let names = ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"]

    /// Returns the links it replaced (empty if the bottle already had its own folders).
    @discardableResult
    static func isolate(prefix: URL) -> [URL] {
        repairCrossOverUser(prefix: prefix)
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        var replaced: [URL] = []
        for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? [] where user != "Public" && !user.hasPrefix(".") {
            for name in names {
                let folder = users.appendingPathComponent(user, isDirectory: true).appendingPathComponent(name, isDirectory: true)
                guard (try? fm.destinationOfSymbolicLink(atPath: folder.path)) != nil else { continue }   // not a link
                do {
                    try fm.removeItem(at: folder)                      // removes the link itself, not its target
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                    replaced.append(folder)
                } catch {
                    continue
                }
            }
        }
        return replaced
    }

    /// CrossOver-based Wine names the Windows profile C:\\users\\crossover unless Decanter has written
    /// the Mac user name into its engine (D3DMetalRuntime.patchProfileName). Merges a "crossover"
    /// folder into the real user (newer files win) and points the registry back. Only while Wine
    /// isn't running in the bottle.
    @discardableResult
    static func repairCrossOverUser(prefix: URL, user: String = NSUserName(),
                                    engineUsesRealName: Bool = D3DMetalRuntime.usesProfileName()) -> Bool {
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        let stray = users.appendingPathComponent("crossover", isDirectory: true)
        guard user.lowercased() != "crossover", !user.isEmpty, !user.contains("\\"), !user.contains("\""),
              !Wine.serverRunning(prefix: prefix) else { return false }
        var changed = false
        let isLink = (try? fm.destinationOfSymbolicLink(atPath: stray.path)) != nil
        if isLink, engineUsesRealName {
            // A link from before the engine used the real name: no longer needed.
            try? fm.removeItem(at: stray)
            changed = true
        }
        guard !isLink, fm.fileExists(atPath: stray.path) else {
            return fixRegistry(prefix: prefix, user: user) || changed
        }

        let real = users.appendingPathComponent(user, isDirectory: true)
        let leftovers = users.appendingPathComponent(".crossover-leftovers", isDirectory: true)
        try? fm.createDirectory(at: real, withIntermediateDirectories: true)
        merge(stray, into: real, setAside: leftovers)
        // What's left is older than the real user's copies: kept, out of Wine's way.
        if ((try? fm.contentsOfDirectory(atPath: stray.path)) ?? []).filter({ $0 != ".DS_Store" }).isEmpty {
            try? fm.removeItem(at: stray)
        } else {
            merge(stray, into: leftovers, setAside: nil)
            try? fm.removeItem(at: stray)
        }
        // Only when the engine can't use the real name (a Mac user name over 9 characters): link
        // "crossover" to the real user so there's still one set of files.
        if !engineUsesRealName, (try? fm.attributesOfItem(atPath: stray.path)) == nil {
            try? fm.createSymbolicLink(atPath: stray.path, withDestinationPath: user)
        }
        fixRegistry(prefix: prefix, user: user)
        return true
    }

    /// Points registry paths at C:\\users\\crossover\\… (as Wine writes them, with doubled
    /// backslashes) back at the real user. Returns true if anything changed.
    @discardableResult
    private static func fixRegistry(prefix: URL, user: String) -> Bool {
        var changed = false
        let pattern = try! NSRegularExpression(pattern: #"(\\\\users\\\\)crossover(?=\\\\|")"#, options: [.caseInsensitive])
        for name in ["user.reg", "system.reg", "userdef.reg"] {
            let file = prefix.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard pattern.firstMatch(in: text, range: range) != nil else { continue }
            let fixed = pattern.stringByReplacingMatches(in: text, range: range,
                                                         withTemplate: "$1" + NSRegularExpression.escapedTemplate(for: user))
            if (try? fixed.write(to: file, atomically: true, encoding: .utf8)) != nil { changed = true }
        }
        return changed
    }

    /// Moves what's missing from `destination`, merges folders that are in both, and for files in
    /// both keeps the newer one (the program's latest state, such as a fresh Steam sign-in). The
    /// older copy goes to `setAside` at the same relative path; with no `setAside`, nothing is replaced.
    private static func merge(_ source: URL, into destination: URL, setAside: URL?) {
        let fm = FileManager.default
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: source.path)) ?? [] {
            let from = source.appendingPathComponent(name), to = destination.appendingPathComponent(name)
            let aside = setAside?.appendingPathComponent(name)
            if (try? fm.attributesOfItem(atPath: to.path)) == nil {
                try? fm.moveItem(at: from, to: to)
            } else if isRealFolder(from), isRealFolder(to) {
                merge(from, into: to, setAside: aside)
                if ((try? fm.contentsOfDirectory(atPath: from.path)) ?? []).isEmpty { try? fm.removeItem(at: from) }
            } else if let aside, modified(from) > modified(to) {
                try? fm.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: aside)
                if (try? fm.moveItem(at: to, to: aside)) != nil { try? fm.moveItem(at: from, to: to) }
            }
        }
    }

    private static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    private static func isRealFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }
}
