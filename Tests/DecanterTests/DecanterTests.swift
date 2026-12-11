import Foundation
import Testing
@testable import Decanter

@Suite struct TextHandling {
    static func lines(_ feed: (LineBuffer) -> Void) -> String {
        let seen = ProcessRunner.Collected()
        feed(LineBuffer(onLine: seen.append))
        return seen.text
    }

    @Test func promptsShowBeforeTheirLineEnds() {
        #expect(Self.lines { $0.feed("Steam Guard\nEnter the code: ") } == "Steam Guard\nEnter the code: ")
        #expect(Self.lines { $0.feed("Password:") } == "Password:")
        #expect(Self.lines { $0.feed("Loading: 40%") }.isEmpty)        // not a prompt: held for the rest
    }

    @Test func everyKindOfLineBreakEndsALine() {
        #expect(Self.lines { $0.feed("one\rtwo\r\nthree\n\n"); $0.flush() } == "one\ntwo\nthree")
        #expect(Self.lines { $0.feed("hal"); $0.feed("f\n") } == "half")
    }

    @Test func wordsOfACommandLine() {
        #expect("-windowed  -dx11".argumentWords == ["-windowed", "-dx11"])
        #expect(#"--map "Dust II" -cfg 'my settings.cfg'"#.argumentWords == ["--map", "Dust II", "-cfg", "my settings.cfg"])
        #expect(#"-title """#.argumentWords == ["-title", ""])
        #expect("   ".argumentWords.isEmpty)
        #expect(RunCommand.split(#"C:\Games\game.exe -x"#) == [#"C:\Games\game.exe"#, "-x"])
    }

    @Test func quotingForBash() {
        #expect("plain".shellQuoted == "'plain'")
        #expect("Tom's Game".shellQuoted == #"'Tom'"'"'s Game'"#)
    }

    @Test func namesSafeForFiles() {
        #expect("Half-Life 2: Episode One".fileSafe == "Half-Life 2 Episode One")
        #expect(#"a<b>c|d"#.fileSafe == "a b c d")
        #expect("///".fileSafe == "Game")
    }
}

@Suite struct Bottles {
    static func tempStore() -> BottleStore {
        BottleStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("decanter-bottles-\(UUID().uuidString)"))
    }

    /// The BottleError a call throws, or nil if it succeeds.
    static func thrown(_ body: () throws -> Void) -> BottleError? {
        do { try body(); return nil } catch let e as BottleError { return e } catch { return .damaged("unexpected \(error)") }
    }

    @Test func createAndList() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        #expect(store.list().bottles.isEmpty)
        let steam = try store.create(name: "Steam", kind: .launcher(recipeID: "steam"))
        let apps = try store.create(name: "  Apps  ")
        let listed = store.list()
        #expect(listed.bottles.map(\.displayName) == ["Apps", "Steam"])
        #expect(listed.damaged.isEmpty)
        #expect(listed.bottles.contains(steam) && listed.bottles.contains(apps))
        #expect(steam.state == .creating)
        #expect(steam.kind == .launcher(recipeID: "steam"))
        #expect(apps.windowsVersion == .win10)
    }

    @Test func idsAreStableAndNameFolders() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let a = try store.create(name: "A")
        let b = try store.create(name: "B")
        #expect(a.id != b.id)
        #expect(try store.load(a.id).id == a.id)
        #expect(BottleStore(root: store.root).list().bottles.first { $0.displayName == "A" }?.id == a.id)
        #expect(store.directory(for: a.id).lastPathComponent == a.id.uuidString)
        #expect(store.prefixURL(for: a.id).path == store.root.path + "/" + a.id.uuidString + "/prefix")
    }

    @Test func renameKeepsPathAndPrefix() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let b = try store.create(name: "Old Name")
        let marker = store.prefixURL(for: b.id).appendingPathComponent("drive_c/marker.txt")
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: marker)
        let prefixBefore = store.prefixURL(for: b.id)

        let renamed = try store.rename(b.id, to: "New Name")
        #expect(renamed.id == b.id)
        #expect(renamed.displayName == "New Name")
        #expect(renamed.createdAt == b.createdAt)
        #expect(store.prefixURL(for: renamed.id) == prefixBefore)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(try store.load(b.id).displayName == "New Name")
        #expect(store.list().bottles.count == 1)
    }

    @Test func rejectsBadAndDuplicateNames() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let b = try store.create(name: "Steam")
        let other = try store.create(name: "Other")
        if case .invalidName = Self.thrown({ try store.create(name: "   ") }) {} else { Issue.record("empty name accepted") }
        if case .invalidName = Self.thrown({ try store.create(name: "a\nb") }) {} else { Issue.record("newline accepted") }
        if case .invalidName = Self.thrown({ try store.create(name: String(repeating: "x", count: 65)) }) {} else { Issue.record("long name accepted") }
        #expect(Self.thrown { try store.create(name: "steam") } == .duplicateName("steam"))
        #expect(Self.thrown { try store.rename(other.id, to: "STEAM") } == .duplicateName("STEAM"))
        #expect(Self.thrown { try store.rename(b.id, to: "steam") } == nil)   // a bottle may change its own capitalization
        #expect(store.list().bottles.count == 2)
    }

    @Test func namesNeverBecomePaths() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let b = try store.create(name: "../../evil/..")
        #expect(b.displayName == "../../evil/..")
        let entries = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
        #expect(entries == [b.id.uuidString])
        #expect(!FileManager.default.fileExists(atPath: store.root.deletingLastPathComponent().appendingPathComponent("evil").path))
    }

    @Test func windowsVersionPersists() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        #expect(WindowsVersion.allCases == [.win8, .win81, .win10, .win11])
        let b = try store.create(name: "Old Game", windowsVersion: .win81)
        #expect(try store.load(b.id).windowsVersion == .win81)
        var changed = try store.load(b.id)
        changed.windowsVersion = .win11
        changed.environment = ["DXVK_HUD": "fps"]
        try store.update(changed)
        let reloaded = try store.load(b.id)
        #expect(reloaded.windowsVersion == .win11)
        #expect(reloaded.environment == ["DXVK_HUD": "fps"])
    }

    @Test func damagedMetadataIsReportedNotDeleted() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let fm = FileManager.default
        let good = try store.create(name: "Good")
        let corrupt = try store.create(name: "Corrupt")
        let missing = try store.create(name: "Missing")
        let unsupported = try store.create(name: "Win7")
        try Data("{ not json".utf8).write(to: store.directory(for: corrupt.id).appendingPathComponent("bottle.json"))
        try fm.removeItem(at: store.directory(for: missing.id).appendingPathComponent("bottle.json"))
        let win7URL = store.directory(for: unsupported.id).appendingPathComponent("bottle.json")
        let win7 = try String(contentsOf: win7URL, encoding: .utf8).replacingOccurrences(of: "\"win10\"", with: "\"win7\"")
        try win7.write(to: win7URL, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: store.root.appendingPathComponent("not-a-bottle"), withIntermediateDirectories: true)

        let listing = store.list()
        #expect(listing.bottles.map(\.id) == [good.id])
        #expect(Set(listing.damaged.map(\.id)) == [corrupt.id.uuidString, missing.id.uuidString, unsupported.id.uuidString])
        for id in [corrupt.id, missing.id, unsupported.id] {
            #expect(fm.fileExists(atPath: store.directory(for: id).path))
        }
        #expect(fm.fileExists(atPath: store.root.appendingPathComponent("not-a-bottle").path))
        if case .damaged = Self.thrown({ _ = try store.load(missing.id) }) {} else { Issue.record("missing metadata loaded") }
    }

    @Test func rejectsMismatchedOrNewerMetadata() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let a = try store.create(name: "A")
        let b = try store.create(name: "B")
        // b's folder holding a's metadata must not be trusted as either bottle.
        let aMetadata = try Data(contentsOf: store.directory(for: a.id).appendingPathComponent("bottle.json"))
        try aMetadata.write(to: store.directory(for: b.id).appendingPathComponent("bottle.json"))
        if case .damaged = Self.thrown({ _ = try store.load(b.id) }) {} else { Issue.record("mismatched id accepted") }

        let aURL = store.directory(for: a.id).appendingPathComponent("bottle.json")
        let newer = try String(contentsOf: aURL, encoding: .utf8).replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 99")
        try newer.write(to: aURL, atomically: true, encoding: .utf8)
        if case .damaged = Self.thrown({ _ = try store.load(a.id) }) {} else { Issue.record("newer schema accepted") }
        #expect(Self.thrown { try store.rename(a.id, to: "Overwritten") } != nil)
        #expect(try String(contentsOf: aURL, encoding: .utf8).contains("\"schemaVersion\" : 99"))
    }

    @Test func olderMetadataGetsDefaults() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let id = UUID()
        try FileManager.default.createDirectory(at: store.directory(for: id), withIntermediateDirectories: true)
        let json = #"{"schemaVersion":1,"id":"\#(id.uuidString)","displayName":"Minimal","kind":{"general":{}},"windowsVersion":"win8"}"#
        try Data(json.utf8).write(to: store.directory(for: id).appendingPathComponent("bottle.json"))
        let b = try store.load(id)
        #expect(b.displayName == "Minimal")
        #expect(b.windowsVersion == .win8)
        #expect(b.graphics == .wined3d)
        #expect(b.state == .creating)
        #expect(b.environment.isEmpty)
    }

    @Test func updateOfDeletedBottleFails() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let b = try store.create(name: "Gone")
        try FileManager.default.removeItem(at: store.directory(for: b.id))
        #expect(Self.thrown { try store.update(b) } == .notFound(b.id))
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: b.id).path))
    }
}

@Suite struct BottleLifecycle {
    /// A stand-in for Wine: `wineboot` writes system.reg, `winecfg -v X` stores X, `winecfg -v` prints it.
    /// "noboot" never finishes the prefix; "stuck" ignores version changes.
    static func fakeWine(_ behavior: String = "ok") throws -> URL {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("decanter-fakewine-\(UUID().uuidString)/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let wine = #"""
        #!/bin/bash
        [ -n "$WINEPREFIX" ] || exit 99
        mkdir -p "$WINEPREFIX"
        echo "$*" >> "$WINEPREFIX/calls.log"
        case "$1" in
          wineboot) [ BEHAVIOR = noboot ] && exit 1; mkdir -p "$WINEPREFIX/drive_c"; echo REGEDIT4 > "$WINEPREFIX/system.reg" ;;
          winecfg)
            if [ $# -eq 2 ]; then cat "$WINEPREFIX/winver" 2>/dev/null || echo win7
            elif [ BEHAVIOR = stuck ]; then exit 0
            else case "$3" in win8|win81|win10|win11) echo "$3" > "$WINEPREFIX/winver" ;; *) echo "Invalid Windows version"; exit 1 ;; esac
            fi ;;
        esac
        exit 0
        """#.replacingOccurrences(of: "BEHAVIOR", with: behavior)
        try wine.write(to: bin.appendingPathComponent("wine"), atomically: true, encoding: .utf8)
        try "#!/bin/bash\nexit 0\n".write(to: bin.appendingPathComponent("wineserver"), atomically: true, encoding: .utf8)
        for tool in ["wine", "wineserver"] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent(tool).path)
        }
        return bin.appendingPathComponent("wine")
    }

    static func cleanUp(_ store: BottleStore, _ wines: [URL]) {
        try? FileManager.default.removeItem(at: store.root)
        for w in wines { try? FileManager.default.removeItem(at: w.deletingLastPathComponent().deletingLastPathComponent()) }
    }

    static func winver(_ store: BottleStore, _ id: UUID) -> String? {
        (try? String(contentsOf: store.prefixURL(for: id).appendingPathComponent("winver"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func createSetsUpPrefixAndVersion() async throws {
        let store = Bottles.tempStore(), wine = try Self.fakeWine()
        defer { Self.cleanUp(store, [wine]) }
        let manager = BottleManager(store: store)
        var bottle = try await manager.create(name: "Apps", windowsVersion: .win81, wine: wine, log: { _ in })
        #expect(bottle.state == .ready)
        #expect(try store.load(bottle.id).state == .ready)
        #expect(Wine.prefixReady(at: store.prefixURL(for: bottle.id)))
        #expect(Self.winver(store, bottle.id) == "win81")
        bottle.customWinePath = wine.path
        try store.update(bottle)
        #expect(store.issues(for: bottle).isEmpty)
    }

    @Test func prefixesAreIndependent() async throws {
        let store = Bottles.tempStore(), wine = try Self.fakeWine()
        defer { Self.cleanUp(store, [wine]) }
        let manager = BottleManager(store: store)
        let a = try await manager.create(name: "A", windowsVersion: .win8, wine: wine, log: { _ in })
        let b = try await manager.create(name: "B", windowsVersion: .win11, wine: wine, log: { _ in })
        #expect(store.prefixURL(for: a.id) != store.prefixURL(for: b.id))
        #expect(Self.winver(store, a.id) == "win8")
        #expect(Self.winver(store, b.id) == "win11")
        _ = try await manager.setWindowsVersion(.win10, for: a.id, wine: wine, log: { _ in })
        #expect(Self.winver(store, a.id) == "win10")
        #expect(Self.winver(store, b.id) == "win11")
        #expect(try store.load(a.id).windowsVersion == .win10)
        #expect(try store.load(b.id).windowsVersion == .win11)
    }

    @Test func failedSetupKeepsBottleForRetry() async throws {
        let store = Bottles.tempStore(), broken = try Self.fakeWine("noboot"), wine = try Self.fakeWine()
        defer { Self.cleanUp(store, [broken, wine]) }
        let manager = BottleManager(store: store)
        do {
            _ = try await manager.create(name: "Flaky", wine: broken, log: { _ in })
            Issue.record("setup should have failed")
        } catch {}
        let listing = store.list()
        #expect(listing.bottles.count == 1)
        guard let bottle = listing.bottles.first else { return }
        #expect(bottle.state == .creating)
        #expect(store.issues(for: bottle).contains(.setupIncomplete))
        #expect(FileManager.default.fileExists(atPath: store.prefixURL(for: bottle.id).path))
        #expect(!(await manager.isBusy(bottle.id)))

        let retried = try await manager.setUp(bottle.id, wine: wine, log: { _ in })
        #expect(retried.state == .ready)
        #expect(retried.id == bottle.id)
    }

    @Test func rejectedVersionLeavesMetadataUnchanged() async throws {
        let store = Bottles.tempStore(), wine = try Self.fakeWine(), stuck = try Self.fakeWine("stuck")
        defer { Self.cleanUp(store, [wine, stuck]) }
        let manager = BottleManager(store: store)
        let bottle = try await manager.create(name: "Steady", windowsVersion: .win10, wine: wine, log: { _ in })
        do {
            _ = try await manager.setWindowsVersion(.win11, for: bottle.id, wine: stuck, log: { _ in })
            Issue.record("an unconfirmed version change should fail")
        } catch let e as BottleError {
            if case .wineFailed = e {} else { Issue.record("unexpected \(e)") }
        }
        #expect(try store.load(bottle.id).windowsVersion == .win10)
    }

    @Test func versionChangeNeedsFinishedSetup() async throws {
        let store = Bottles.tempStore(), wine = try Self.fakeWine()
        defer { Self.cleanUp(store, [wine]) }
        let manager = BottleManager(store: store)
        let bottle = try store.create(name: "Half")
        do {
            _ = try await manager.setWindowsVersion(.win11, for: bottle.id, wine: wine, log: { _ in })
            Issue.record("should refuse")
        } catch let e as BottleError {
            #expect(e == .setupIncomplete)
        }
        #expect(!FileManager.default.fileExists(atPath: store.prefixURL(for: bottle.id).appendingPathComponent("calls.log").path))
    }

    @Test func oneOperationPerBottle() async throws {
        let store = Bottles.tempStore()
        let manager = BottleManager(store: store)
        let id = UUID(), other = UUID()
        async let first: Void = manager.exclusive(id) { try await Task.sleep(nanoseconds: 400_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await manager.isBusy(id))
        do {
            try await manager.exclusive(id) {}
            Issue.record("second operation on a busy bottle should be refused")
        } catch let e as BottleError {
            #expect(e == .busy)
        }
        let ranOther = try await manager.exclusive(other) { true }
        #expect(ranOther)
        try await first
        #expect(!(await manager.isBusy(id)))
    }

    @Test func environmentAndSettings() throws {
        let store = Bottles.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        var bottle = try store.create(name: "Env")
        bottle.environment = ["DXVK_HUD": "fps", "MY_VAR": "a b"]
        bottle.dllOverrides = ["dxgi": "n,b", "d3d11": "n,b", "mshtml": ""]
        bottle = try store.update(bottle)
        let prefix = store.prefixURL(for: bottle.id)
        let env = BottleRuntime.environment(for: bottle, prefix: prefix)
        #expect(env["WINEPREFIX"] == prefix.path)
        #expect(env["DXVK_HUD"] == "fps")
        #expect(env["MY_VAR"] == "a b")
        #expect(env["WINEDLLOVERRIDES"] == "d3d11=n,b;dxgi=n,b;mshtml=")

        // A bottle must never be pointed at another prefix through its environment.
        var sneaky = bottle
        sneaky.environment["WINEPREFIX"] = "/tmp/elsewhere"
        #expect(BottleRuntime.environment(for: sneaky, prefix: prefix)["WINEPREFIX"] == prefix.path)
        for bad in [["WINEPREFIX": "/x"], ["WINEDLLOVERRIDES": "x=n"], ["1BAD": "x"], ["A=B": "x"]] {
            var b = bottle
            b.environment = bad
            if case .invalidSetting = Bottles.thrown({ try store.update(b) }) {} else { Issue.record("accepted env \(bad)") }
        }
        for bad in [["d3d11": "native"], ["../x": "n"], ["a;b": "n"]] {
            var b = bottle
            b.dllOverrides = bad
            if case .invalidSetting = Bottles.thrown({ try store.update(b) }) {} else { Issue.record("accepted override \(bad)") }
        }
        #expect(try store.load(bottle.id).environment == ["DXVK_HUD": "fps", "MY_VAR": "a b"])
    }

    @Test func parsesWinecfgVersion() {
        #expect(WindowsVersion.parseWinecfgOutput("win10\n") == .win10)
        #expect(WindowsVersion.parseWinecfgOutput("  WIN81 \r\n") == .win81)
        #expect(WindowsVersion.parseWinecfgOutput("some noise\nwin11") == .win11)
        #expect(WindowsVersion.parseWinecfgOutput("win7") == nil)
        #expect(WindowsVersion.parseWinecfgOutput("") == nil)
    }

    /// Runs against real Wine only when asked: DECANTER_WINE=/path/to/wine swift test --filter realWine
    @Test func realWine() async throws {
        guard let path = ProcessInfo.processInfo.environment["DECANTER_WINE"] else { return }
        let wine = URL(fileURLWithPath: path)
        let store = Bottles.tempStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let manager = BottleManager(store: store)
        let log: @Sendable (String) -> Void = { print("  wine: \($0)") }
        let a = try await manager.create(name: "Real A", windowsVersion: .win81, wine: wine, log: log)
        let b = try await manager.create(name: "Real B", windowsVersion: .win11, wine: wine, log: log)
        #expect(await BottleManager.currentWindowsVersion(wine: wine, prefix: store.prefixURL(for: a.id)) == .win81)
        #expect(await BottleManager.currentWindowsVersion(wine: wine, prefix: store.prefixURL(for: b.id)) == .win11)
        _ = try await manager.setWindowsVersion(.win8, for: a.id, wine: wine, log: log)
        _ = try await manager.setWindowsVersion(.win10, for: a.id, wine: wine, log: log)
        #expect(await BottleManager.currentWindowsVersion(wine: wine, prefix: store.prefixURL(for: a.id)) == .win10)
        #expect(await BottleManager.currentWindowsVersion(wine: wine, prefix: store.prefixURL(for: b.id)) == .win11)
        for id in [a.id, b.id] {
            await ProcessRunner.run(Wine.wineserver(for: wine), ["-k"], env: Wine.environment(prefix: store.prefixURL(for: id)))
        }
    }
}

@Suite struct BottleLibraryState {
    /// A fake wine whose wineboot takes a moment, so tests can act while setup is running.
    static func slowWine() throws -> URL {
        let wine = try BottleLifecycle.fakeWine()
        let script = try String(contentsOf: wine, encoding: .utf8)
            .replacingOccurrences(of: "wineboot) ", with: "wineboot) sleep 0.5; ")
        try script.write(to: wine, atomically: true, encoding: .utf8)
        return wine
    }

    @Test func createShowsBottleAtOnceThenReady() async throws {
        let store = Bottles.tempStore(), wine = try Self.slowWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine)
        let (bottle, setup) = try await library.create(name: "Office", windowsVersion: .win11)
        #expect(await library.bottles.map(\.id) == [bottle.id])
        #expect(await library.status(of: bottle) == .working("Setting up…"))
        await setup.value
        let done = try #require(await library.bottle(bottle.id))
        #expect(done.state == .ready)
        #expect(done.windowsVersion == .win11)
        #expect(await library.status(of: done) == .ready)
        #expect(await library.activity.isEmpty)
    }

    @Test func renameDuringSetupIsKept() async throws {
        let store = Bottles.tempStore(), wine = try Self.slowWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine)
        let (bottle, setup) = try await library.create(name: "Before", windowsVersion: .win10)
        try await library.rename(bottle.id, to: "After")
        await setup.value
        let done = try store.load(bottle.id)
        #expect(done.displayName == "After")
        #expect(done.state == .ready)
        #expect(await library.bottle(bottle.id)?.displayName == "After")
    }

    @Test func secondOperationWhileBusyIsRefused() async throws {
        let store = Bottles.tempStore(), wine = try Self.slowWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine)
        let (bottle, setup) = try await library.create(name: "Busy", windowsVersion: .win10)
        await library.setWindowsVersion(.win8, for: bottle.id).value
        #expect(await library.errorMessage == BottleError.busy.localizedDescription)
        await setup.value
        #expect(try store.load(bottle.id).windowsVersion == .win10)
    }

    @Test func failuresAreReportedAndStateStaysOnDisk() async throws {
        let store = Bottles.tempStore(), broken = try BottleLifecycle.fakeWine("noboot")
        defer { BottleLifecycle.cleanUp(store, [broken]) }
        let library = await BottleLibrary(store: store, wineOverride: broken)
        let (bottle, setup) = try await library.create(name: "Broken", windowsVersion: .win10)
        await setup.value
        #expect(await library.errorMessage != nil)
        let shown = try #require(await library.bottle(bottle.id))
        #expect(shown.state == .creating)
        if case .needsAttention = await library.status(of: shown) {} else { Issue.record("should need attention") }
        #expect(await library.issues[bottle.id]?.contains(.setupIncomplete) == true)
    }

    @Test func nameErrorsReachTheCaller() async throws {
        let store = Bottles.tempStore(), wine = try BottleLifecycle.fakeWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine)
        let (_, setup) = try await library.create(name: "Steam", windowsVersion: .win10)
        await setup.value
        do {
            _ = try await library.create(name: "steam", windowsVersion: .win10)
            Issue.record("duplicate accepted")
        } catch let e as BottleError {
            #expect(e == .duplicateName("steam"))
        }
        #expect(await library.bottles.count == 1)
    }
}

@Suite struct InstallCatalogue {
    @Test func catalogueRules() {
        let ids = Catalog.recipes.map(\.id)
        #expect(Set(ids).count == ids.count)
        for r in Catalog.recipes {
            #expect(!r.compatibilityNote.isEmpty)
            #expect(r.support.canInstall == (r.install != nil))       // only implemented recipes can install
            if let plan = r.install {
                #expect(plan.installerURL.scheme == "https")
                #expect(BottleProgram(name: r.name, path: plan.launcherPath).executableURL(prefix: URL(fileURLWithPath: "/p")) != nil)
            }
        }
        #expect(Catalog.recipe("steam")?.support == .experimental)   // not Available until sign-in and games are tested
        #expect(Catalog.recipe("steam")?.install?.windowsVersion == .win10)
        #expect(Catalog.recipe("steam")?.install?.graphics == .d3dmetal)    // Steam bottles start on D3DMetal
        #expect(Catalog.recipe("msstore")?.support == .unsupported)
        #expect(Catalog.recipe("riot")?.support == .unsupported)
        #expect(!Catalog.recipes.contains { $0.name.localizedCaseInsensitiveContains("bethesda") })
        #expect(!Catalog.recipes.contains { $0.support == .available })
    }

    @Test func search() {
        #expect(Catalog.search("").count == Catalog.recipes.count)
        #expect(Catalog.search("warcraft").map(\.id) == ["battlenet"])
        #expect(Catalog.search("GENSHIN").map(\.id) == ["hoyoplay"])
        #expect(Catalog.search("world of").map(\.id).sorted() == ["battlenet", "wargaming"])
        #expect(Catalog.search("valve").map(\.id) == ["steam"])
        #expect(Catalog.search("publisher").contains { $0.id == "ea" })
        #expect(Catalog.search("no such launcher").isEmpty)
        let stores = Catalog.search("").filter { $0.category == .gameStore }
        #expect(stores.first?.id == "steam")                                 // best support first
        #expect(stores.last?.support == .unsupported)
    }

    @Test func programPathsStayInsideTheBottle() {
        let prefix = URL(fileURLWithPath: "/b/prefix")
        for bad in ["../../etc/passwd", "/Applications/x.exe", "a/../../x.exe", "Program Files\\x.exe", "", "./x.exe"] {
            #expect(BottleProgram(name: "x", path: bad).executableURL(prefix: prefix) == nil)
        }
        #expect(BottleProgram(name: "x", path: "Program Files (x86)/Steam/steam.exe").executableURL(prefix: prefix)?.path
                == "/b/prefix/drive_c/Program Files (x86)/Steam/steam.exe")
    }
}

@Suite struct LauncherInstalls {
    /// Fake wine whose "installer" creates `creates` inside drive_c (or nothing, if nil).
    static func installingWine(creates: String?) throws -> URL {
        let wine = try BottleLifecycle.fakeWine()
        let branch = #"""
          *.exe) f="$(dirname "$0")/creates"; if [ -f "$f" ]; then t="$WINEPREFIX/drive_c/$(cat "$f")"; mkdir -p "$(dirname "$t")"; echo MZ > "$t"; fi ;;
        esac
        exit 0
        """#
        let script = try String(contentsOf: wine, encoding: .utf8).replacingOccurrences(of: "esac\nexit 0", with: branch)
        try script.write(to: wine, atomically: true, encoding: .utf8)
        if let creates { try creates.write(to: wine.deletingLastPathComponent().appendingPathComponent("creates"), atomically: true, encoding: .utf8) }
        return wine
    }

    static let fakeInstaller: @Sendable (URL, URL) async throws -> Void = { _, dest in try Data("MZ fake installer".utf8).write(to: dest) }
    static let steamPath = "Program Files (x86)/Steam/steam.exe"

    @Test func installsLauncherIntoItsOwnBottle() async throws {
        let store = Bottles.tempStore(), wine = try Self.installingWine(creates: Self.steamPath)
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine, downloadOverride: Self.fakeInstaller)
        let steam = try #require(Catalog.recipe("steam"))
        let (created, task) = try await library.install(steam)
        await task.value
        #expect(await library.errorMessage == nil)
        let bottle = try store.load(created.id)
        #expect(bottle.displayName == "Steam")
        #expect(bottle.kind == .launcher(recipeID: "steam"))
        #expect(bottle.state == .ready)
        #expect(bottle.windowsVersion == .win10)
        #expect(bottle.programs.count == 1)
        #expect(bottle.programs.first?.isLauncher == true)
        #expect(bottle.programs.first?.path == Self.steamPath)
        // Steam gets no CEF flags of its own: they don't reach steamwebhelper.exe, so SteamCEFWrapper applies them,
        // and -no-browser would switch Steam's interface off entirely.
        #expect(bottle.programs.first?.arguments == Wine.steamFlags)
        #expect(bottle.programs.first?.arguments.contains("-no-browser") == false)
        #expect(await library.issues[bottle.id] == [])
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: bottle.id).appendingPathComponent("staging/SteamSetup.exe").path))

        // A second install makes a separate bottle rather than touching the first.
        let (second, task2) = try await library.install(steam)
        await task2.value
        #expect(try store.load(second.id).displayName == "Steam 2")
        #expect(store.prefixURL(for: second.id) != store.prefixURL(for: bottle.id))
        #expect(try store.load(bottle.id).programs == bottle.programs)
    }

    @Test func failedInstallKeepsBottleAndCanBeRetried() async throws {
        let store = Bottles.tempStore()
        let broken = try Self.installingWine(creates: nil), good = try Self.installingWine(creates: Self.steamPath)
        defer { BottleLifecycle.cleanUp(store, [broken, good]) }
        let steam = try #require(Catalog.recipe("steam"))
        let failing = await BottleLibrary(store: store, wineOverride: broken, downloadOverride: Self.fakeInstaller)
        let (bottle, task) = try await failing.install(steam)
        await task.value
        #expect(await failing.errorMessage?.contains("didn't install") == true)
        #expect(try store.load(bottle.id).state == .ready)
        #expect(try store.load(bottle.id).programs.isEmpty)
        #expect(await failing.issues[bottle.id] == [.launcherMissing("Steam")])

        let fixed = await BottleLibrary(store: store, wineOverride: good, downloadOverride: Self.fakeInstaller)
        await fixed.reinstall(steam, into: bottle.id).value
        #expect(await fixed.errorMessage == nil)
        #expect(try store.load(bottle.id).programs.count == 1)
        #expect(store.list().bottles.count == 1)                         // retried in place, no new bottle
        #expect(await fixed.issues[bottle.id] == [])
    }

    @Test func rejectsADownloadThatIsNotAWindowsProgram() async throws {
        let store = Bottles.tempStore(), wine = try Self.installingWine(creates: Self.steamPath)
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let html: @Sendable (URL, URL) async throws -> Void = { _, dest in try Data("<html>error</html>".utf8).write(to: dest) }
        let library = await BottleLibrary(store: store, wineOverride: wine, downloadOverride: html)
        let (bottle, task) = try await library.install(try #require(Catalog.recipe("steam")))
        await task.value
        #expect(await library.errorMessage?.contains("isn't a Windows program") == true)
        #expect(try store.load(bottle.id).programs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.prefixURL(for: bottle.id).appendingPathComponent("drive_c/" + Self.steamPath).path))
    }

    @Test func plannedRecipesCannotBeInstalled() async throws {
        let store = Bottles.tempStore(), wine = try BottleLifecycle.fakeWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let library = await BottleLibrary(store: store, wineOverride: wine, downloadOverride: Self.fakeInstaller)
        for id in ["epic", "riot", "msstore"] {
            do {
                _ = try await library.install(try #require(Catalog.recipe(id)))
                Issue.record("\(id) should not install")
            } catch let e as BottleError {
                if case .notInstallable = e {} else { Issue.record("unexpected \(e)") }
            }
        }
        #expect(store.list().bottles.isEmpty)
    }

    @Test func launchNeedsTheProgramFile() async throws {
        let store = Bottles.tempStore(), wine = try BottleLifecycle.fakeWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let manager = BottleManager(store: store)
        var bottle = try await manager.create(name: "Apps", wine: wine, log: { _ in })
        let program = BottleProgram(name: "Gone", path: "Program Files/Gone/gone.exe")
        bottle.programs = [program]
        try store.update(bottle)
        do {
            try await manager.launch(program.id, in: bottle.id, wine: wine)
            Issue.record("launched a missing program")
        } catch let e as BottleError {
            #expect(e == .programMissing("Gone"))
        }
    }
}

@Suite struct SteamWindowFix {
    /// A fake bottle prefix and a fake Wine install that has a 64-bit winmm.dll.
    static func fixture() throws -> (root: URL, prefix: URL, wine: URL, proxy: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-cef-\(UUID().uuidString)", isDirectory: true)
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let wine = root.appendingPathComponent("wine/bin/wine")
        let winmm = SteamCEFFix.wineWinmm(for: wine)
        try fm.createDirectory(at: winmm.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ wine winmm".utf8).write(to: winmm)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/system32"), withIntermediateDirectories: true)
        try Data("MZ wine placeholder".utf8).write(to: prefix.appendingPathComponent("drive_c/windows/system32/winmm.dll"))
        let proxy = root.appendingPathComponent("proxy.dll")
        try Data("MZ DECANTER_STEAM_CEF_FIX_V1".utf8).write(to: proxy)
        return (root, prefix, wine, proxy)
    }

    @Test func installsBothDLLsOnceAndRepairsThem() throws {
        let f = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let system32 = f.prefix.appendingPathComponent("drive_c/windows/system32")
        #expect(try SteamCEFFix.installFiles(prefix: f.prefix, wine: f.wine, proxy: f.proxy))
        #expect(try Data(contentsOf: system32.appendingPathComponent("winmm.dll")) == Data(contentsOf: f.proxy))
        #expect(try Data(contentsOf: system32.appendingPathComponent("winmm_orig.dll")) == Data("MZ wine winmm".utf8))
        #expect(try SteamCEFFix.installFiles(prefix: f.prefix, wine: f.wine, proxy: f.proxy) == false)   // nothing to do

        // Wine resetting system32 (prefix update) is repaired on the next Steam launch.
        try Data("MZ wine placeholder".utf8).write(to: system32.appendingPathComponent("winmm.dll"))
        #expect(try SteamCEFFix.installFiles(prefix: f.prefix, wine: f.wine, proxy: f.proxy))
        #expect(try Data(contentsOf: system32.appendingPathComponent("winmm.dll")) == Data(contentsOf: f.proxy))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: system32.path).filter { $0.hasSuffix("partial") }
        #expect(leftovers.isEmpty)
    }

    @Test func refusesWithoutItsPieces() throws {
        let f = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let withoutDLL = (try? SteamCEFFix.installFiles(prefix: f.prefix, wine: f.wine, proxy: nil)) != nil
        #expect(!withoutDLL)
        try FileManager.default.removeItem(at: SteamCEFFix.wineWinmm(for: f.wine))
        let withoutWineWinmm = (try? SteamCEFFix.installFiles(prefix: f.prefix, wine: f.wine, proxy: f.proxy)) != nil
        #expect(!withoutWineWinmm)
    }

    @Test func readsTheOverrideFromUserReg() throws {
        let f = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let reg = f.prefix.appendingPathComponent("user.reg")
        #expect(!SteamCEFFix.overrideIsSet(prefix: f.prefix))
        try #"""
        [Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides] 1796248631
        "winmm"="native,builtin"

        [Software\\Wine\\Mac Driver] 1796248631
        """#.write(to: reg, atomically: true, encoding: .utf8)
        #expect(SteamCEFFix.overrideIsSet(prefix: f.prefix))
        // The value under a different key doesn't count.
        try #"""
        [Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides] 1796248631
        "d3d11"="native"

        [Software\\Wine\\DllOverrides] 1796248631
        "winmm"="native,builtin"
        """#.write(to: reg, atomically: true, encoding: .utf8)
        #expect(!SteamCEFFix.overrideIsSet(prefix: f.prefix))
    }

    @Test func bundledDLLMatchesItsSource() throws {
        // Both test runners start in the repository root; the Command Line Tools one compiles a copy of this file elsewhere.
        let name = "Resources/decanter-steam-cef-winmm.dll"
        let fromRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(name)
        let fromSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(name)
        let dll = try Data(contentsOf: FileManager.default.fileExists(atPath: fromRoot.path) ? fromRoot : fromSource)
        #expect(dll.prefix(2) == Data("MZ".utf8))
        #expect(dll.range(of: Data("DECANTER_STEAM_CEF_FIX_V1".utf8)) != nil)
        #expect(dll.range(of: Data("winmm_orig.timeGetTime".utf8)) != nil)   // forwards to Wine's own winmm
    }
}

@Suite struct Launchers {
    @Test func unchangedLauncherIsNotRebuilt() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-launcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let exe = prefix.appendingPathComponent("drive_c/Program Files/App/app.exe")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)
        let wine = URL(fileURLWithPath: "/opt/wine/bin/wine")
        let apps = root.appendingPathComponent("apps", isDirectory: true)
        var program = BottleProgram(name: "App", path: "Program Files/App/app.exe")
        let bottle = Bottle(displayName: "Apps", state: .ready)

        let first = try await MainActor.run { try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine, appsRoot: apps) }
        let plist = first.appendingPathComponent("Contents/Info.plist")
        let stamp = try fm.attributesOfItem(atPath: plist.path)[.modificationDate] as? Date
        try await Task.sleep(nanoseconds: 1_100_000_000)
        let second = try await MainActor.run { try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine, appsRoot: apps) }
        #expect(second == first)
        #expect(try fm.attributesOfItem(atPath: plist.path)[.modificationDate] as? Date == stamp)   // left alone

        program.arguments = ["-windowed"]
        _ = try await MainActor.run { try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix, wine: wine, appsRoot: apps) }
        let script = try String(contentsOf: first.appendingPathComponent("Contents/MacOS/launch"), encoding: .utf8)
        #expect(script.contains("'-windowed'"))                                                          // rebuilt when it changed
    }
}

@Suite struct RunningBottles {
    /// Wine's server for a prefix lives in /tmp/.wine-<uid>/server-<device>-<inode> and holds a
    /// write lock on its `lock` file. A helper process stands in for wineserver here.
    @Test func detectsALiveServerByItsLock() async throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("decanter-running-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: prefix) }
        #expect(!Wine.serverRunning(prefix: prefix))                       // no server folder

        let attributes = try fm.attributesOfItem(atPath: prefix.path)
        let device = UInt64(UInt32(truncatingIfNeeded: (attributes[.systemNumber] as! NSNumber).int64Value))
        let inode = (attributes[.systemFileNumber] as! NSNumber).uint64Value
        let folder = URL(fileURLWithPath: String(format: "/tmp/.wine-%u/server-%llx-%llx", getuid(), device, inode))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let lock = folder.appendingPathComponent("lock")
        try Data().write(to: lock)
        #expect(!Wine.serverRunning(prefix: prefix))                       // folder left by a server that exited

        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-c", "import fcntl,sys,time; f=open(sys.argv[1],'a'); fcntl.lockf(f, fcntl.LOCK_EX); print('locked', flush=True); time.sleep(30)", lock.path]
        let output = Pipe()
        holder.standardOutput = output
        try holder.run()
        defer { holder.terminate() }
        _ = output.fileHandleForReading.availableData                      // waits for "locked"
        #expect(Wine.serverRunning(prefix: prefix))

        holder.terminate()
        holder.waitUntilExit()
        #expect(!Wine.serverRunning(prefix: prefix))
    }
}

@Suite struct SteamGames {
    static let steamPath = "Program Files (x86)/Steam/steam.exe"

    static func manifest(_ appID: String, _ name: String, _ folder: String, flags: Int = 4) -> String {
        """
        "AppState"
        {
        \t"appid"\t\t"\(appID)"
        \t"name"\t\t"\(name)"
        \t"StateFlags"\t\t"\(flags)"
        \t"installdir"\t\t"\(folder)"
        \t"InstalledDepots"
        \t{
        \t\t"1"\t\t{ "manifest" "2" }
        \t}
        }
        """
    }

    /// A prefix with Steam, two installed games, one still downloading and Steam's redistributables.
    static func steamPrefix() throws -> URL {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("decanter-steamlib-\(UUID().uuidString)/prefix", isDirectory: true)
        let steam = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let apps = steam.appendingPathComponent("steamapps", isDirectory: true)
        try fm.createDirectory(at: apps.appendingPathComponent("common/Pummel Party/Data"), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steam.appendingPathComponent("steam.exe"))
        try Data("MZ game".utf8).write(to: apps.appendingPathComponent("common/Pummel Party/PummelParty.exe"))
        try Data("MZ".utf8).write(to: apps.appendingPathComponent("common/Pummel Party/UnityCrashHandler64.exe"))
        try manifest("880940", "Pummel Party", "Pummel Party").write(to: apps.appendingPathComponent("appmanifest_880940.acf"), atomically: true, encoding: .utf8)
        let cache = steam.appendingPathComponent("appcache/librarycache/880940")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        for name in ["header.jpg", "0e2e222010d009ca46b575cc5c53a23250434341.jpg"] { try Data("jpg".utf8).write(to: cache.appendingPathComponent(name)) }
        try manifest("228980", "Steamworks Common Redistributables", "Steamworks Shared").write(to: apps.appendingPathComponent("appmanifest_228980.acf"), atomically: true, encoding: .utf8)
        try manifest("400", "Portal", "Portal", flags: 1026).write(to: apps.appendingPathComponent("appmanifest_400.acf"), atomically: true, encoding: .utf8)
        try manifest("620", "Portal 2", "../../evil").write(to: apps.appendingPathComponent("appmanifest_620.acf"), atomically: true, encoding: .utf8)

        // A second library on drive D:, linked the way Wine does it.
        let other = prefix.deletingLastPathComponent().appendingPathComponent("SteamLibrary", isDirectory: true)
        try fm.createDirectory(at: other.appendingPathComponent("steamapps/common/Valheim"), withIntermediateDirectories: true)
        try manifest("892970", "Valheim", "Valheim").write(to: other.appendingPathComponent("steamapps/appmanifest_892970.acf"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/d:").path, withDestinationPath: other.path)
        try #"""
        "libraryfolders"
        {
        	"0"
        	{
        		"path"		"C:\\Program Files (x86)\\Steam"
        		"apps" { "880940" "0" }
        	}
        	"1"
        	{
        		"path"		"D:\\"
        	}
        }
        """#.write(to: apps.appendingPathComponent("libraryfolders.vdf"), atomically: true, encoding: .utf8)
        return prefix
    }

    @Test func parsesValvesKeyValues() {
        let parsed = VDF.parse(#""a" { "b" "c\\d" // note"# + "\n" + #" "e" { } }"#)
        #expect(parsed?["a"]?.object?["b"]?.string == #"c\d"#)
        #expect(parsed?["a"]?.object?["e"]?.object == [:])
        #expect(VDF.parse(#""a" { "b""#) == nil)
    }

    @Test func findsInstalledGamesInEveryLibrary() throws {
        let prefix = try Self.steamPrefix()
        defer { try? FileManager.default.removeItem(at: prefix.deletingLastPathComponent()) }
        let games = SteamLibrary.installedGames(prefix: prefix, steamPath: Self.steamPath)
        // Not the redistributables, not a game still downloading, not one whose folder leaves the library.
        #expect(games.map(\.appID) == ["880940", "892970"])
        #expect(games.first?.name == "Pummel Party")
        let icon = games.first.flatMap { SteamLibrary.iconExecutable(in: $0.folder, hasIcon: { _ in true }) }
        #expect(icon?.lastPathComponent == "PummelParty.exe")
    }

    @Test func tilesLaunchThroughSteamAndKeepTheirPlace() throws {
        let prefix = try Self.steamPrefix()
        defer { try? FileManager.default.removeItem(at: prefix.deletingLastPathComponent()) }
        let steam = BottleProgram(name: "Steam", path: Self.steamPath, isLauncher: true, recipeID: Catalog.steamRecipeID)
        let games = SteamLibrary.installedGames(prefix: prefix, steamPath: Self.steamPath)
        var programs = SteamLibrary.merge(games, into: [steam], steamPath: Self.steamPath, prefix: prefix)
        #expect(programs.count == 3)
        #expect(programs[0] == steam)
        let pummel = try #require(programs.first { $0.steamAppID == "880940" })
        #expect(pummel.path == Self.steamPath)                                   // started by Steam…
        #expect(pummel.arguments == ["-silent", "steam://rungameid/880940"])   // without Steam's window
        // The fake .exe files have no icon, so the tile uses the icon Steam caches for the game.
        #expect(pummel.iconPath == "Program Files (x86)/Steam/appcache/librarycache/880940/0e2e222010d009ca46b575cc5c53a23250434341.jpg")
        #expect(!pummel.isLauncher && pummel.recipeID == nil)

        programs[1].desktopPosition = BottleProgramPosition(x: 10, y: 20)
        let moved = programs[1]
        let again = SteamLibrary.merge(games, into: programs, steamPath: Self.steamPath, prefix: prefix)
        #expect(again == programs)                                               // nothing to change
        let uninstalled = SteamLibrary.merge(games.filter { $0.appID != moved.steamAppID }, into: programs,
                                             steamPath: Self.steamPath, prefix: prefix)
        #expect(uninstalled.count == 2 && !uninstalled.contains { $0.id == moved.id })
    }

    @Test func syncSavesGameTilesToTheBottle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("decanter-steamsync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BottleStore(root: root)
        var bottle = try store.create(name: "Steam")
        let source = try Self.steamPrefix()
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        try? FileManager.default.removeItem(at: store.prefixURL(for: bottle.id))
        try FileManager.default.moveItem(at: source, to: store.prefixURL(for: bottle.id))
        bottle.state = .ready
        bottle.programs = [BottleProgram(name: "Steam", path: Self.steamPath, isLauncher: true, recipeID: Catalog.steamRecipeID)]
        _ = try store.update(bottle)

        let manager = BottleManager(store: store, appsRoot: root.appendingPathComponent("apps"))
        #expect(try await manager.syncSteamGames(in: bottle.id))
        #expect(try await !manager.syncSteamGames(in: bottle.id))               // already up to date
        let saved = try store.load(bottle.id)
        #expect(saved.programs.compactMap(\.steamAppID) == ["880940", "892970"])
        #expect(saved.programs.first?.isLauncher == true)                       // Steam itself stays first
    }
}

@Suite struct GraphicsBackends {
    @Test func switchingToWineD3DRestoresWinesOwnDLLsAndOverrides() async throws {
        let fm = FileManager.default
        let wine = try BottleLifecycle.fakeWine()
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-graphics-\(UUID().uuidString)", isDirectory: true)
        let store = BottleStore(root: root)
        defer { BottleLifecycle.cleanUp(store, [wine]) }

        // Wine's own Direct3D DLLs, where a real Wine keeps them (…/lib/wine/<arch>-windows).
        let lib = wine.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/wine")
        for arch in ["x86_64-windows", "i386-windows"] {
            try fm.createDirectory(at: lib.appendingPathComponent(arch), withIntermediateDirectories: true)
            for dll in BottleGraphics.dxvkDLLs { try Data("wine \(arch) \(dll)".utf8).write(to: lib.appendingPathComponent("\(arch)/\(dll).dll")) }
        }

        var bottle = try store.create(name: "Games")
        let prefix = store.prefixURL(for: bottle.id)
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)   // no syswow64: skipped
        try Data("dxvk".utf8).write(to: system32.appendingPathComponent("d3d11.dll"))
        bottle.state = .ready
        bottle.graphics = .dxvk
        _ = try store.update(bottle)

        let manager = BottleManager(store: store, appsRoot: root.appendingPathComponent("apps"))
        let saved = try await manager.setGraphics(.wined3d, for: bottle.id, wine: wine, log: { _ in })
        #expect(saved.graphics == .wined3d)
        #expect(try store.load(bottle.id).graphics == .wined3d)
        for dll in BottleGraphics.dxvkDLLs {
            #expect(try String(contentsOf: system32.appendingPathComponent("\(dll).dll"), encoding: .utf8) == "wine x86_64-windows \(dll)")
        }
        #expect(!fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/windows/syswow64").path))
        let calls = try String(contentsOf: prefix.appendingPathComponent("calls.log"), encoding: .utf8)
        #expect(calls.contains(#"reg delete HKCU\Software\Wine\DllOverrides /v d3d11 /f"#))
        #expect(!calls.contains("steamwebhelper"))                                   // no Steam in this bottle
        #expect(try !BottleGraphics.installFiles(.wined3d, prefix: prefix, wine: wine))  // already in place
    }
}

@Suite struct SteamGameLaunchers {
    @Test func gameLauncherAsksSteamAndShutsItDownAfterward() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-gamelauncher-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let steamExe = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
        try fm.createDirectory(at: steamExe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steamExe)
        var game = BottleProgram(name: "Pummel Party", path: "Program Files (x86)/Steam/steam.exe",
                                 arguments: ["-silent", "steam://rungameid/880940"])
        game.steamAppID = "880940"
        game.steamInstallDir = "Pummel Party"
        let bottle = Bottle(displayName: "Steam", state: .ready)

        let app = try await MainActor.run {
            try BottleLauncher.build(program: game, bottle: bottle, prefix: prefix,
                                     wine: URL(fileURLWithPath: "/opt/wine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
        }
        let launch = app.appendingPathComponent("Contents/MacOS/launch")
        let script = try String(contentsOf: launch, encoding: .utf8)
        #expect(script.contains(#""$WINE" "$EXE" '-silent' 'steam://rungameid/880940' "$@""#))   // started by Steam
        #expect(script.contains(#"GAME_FOLDER='steamapps\common\Pummel Party\'"#))
        #expect(script.contains(#""$WINE" "$EXE" -shutdown >>"$LOG" 2>&1 &"#))   // not waited on
        #expect(script.contains(#"windows_processes() { ps -axo command= | grep -E '^[A-Za-z]:\\'; }"#))   // only Windows processes count
        #expect(script.contains(#"grep -qF -- 'steamapps\common\'"#))      // waits for every Steam game, not just this one
        #expect(script.contains(#"grep -qF '] Shutdown'"#))
        #expect(script.contains(#"trap 'kill "$SPINNER" 2>/dev/null' EXIT"#))   // the spinner never outlives a finished launch                   // ends Wine's teardown once Steam has saved
        let shutdown = try #require(script.range(of: "-shutdown"))
        #expect(script[shutdown.upperBound...].contains(#""$WINESERVER" -k"#))   // only if Steam hangs after -shutdown

        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/bash")
        check.arguments = ["-n", launch.path]
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)                  // valid bash
        let info = try #require(NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))
        #expect(info["LSUIElement"] as? Bool == true)
    }
}

@Suite struct PointerSpinner {
    @Test func launchersStartTheSpinnerInTheBackground() {
        let spinner = URL(fileURLWithPath: "/Applications/Decanter.app/Contents/MacOS/decanter-spinner")
        let line = BottleLauncher.spinnerLine(match: #"steamapps\common\Pummel Party\"#, watchLauncher: false, spinner: spinner)
        #expect(line == #"[ -x '/Applications/Decanter.app/Contents/MacOS/decanter-spinner' ] && '/Applications/Decanter.app/Contents/MacOS/decanter-spinner' 'steamapps\common\Pummel Party\' 0 >/dev/null 2>&1 &"#)
        #expect(BottleLauncher.spinnerLine(match: "app.exe", watchLauncher: true, spinner: spinner).contains("'app.exe' $$ "))
        #expect(BottleLauncher.spinnerLine(match: "app.exe", watchLauncher: true, spinner: nil).isEmpty)   // not in Decanter.app
    }
}


@Suite struct GameFilesAndFolders {
    @Test func findsAnUnrealGamesIconExecutableDeepDown() throws {
        let fm = FileManager.default
        let game = fm.temporaryDirectory.appendingPathComponent("decanter-unreal-\(UUID().uuidString)/Prominence Poker", isDirectory: true)
        defer { try? fm.removeItem(at: game.deletingLastPathComponent()) }
        let shipping = game.appendingPathComponent("Prominence/Binaries/Win64/Prominence-Win64-Shipping.exe")
        let engine = game.appendingPathComponent("Engine/Binaries/Win64/UnrealCEFSubProcess.exe")
        for file in [shipping, engine] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x4D, count: file == engine ? 9000 : 5000).write(to: file)
        }
        // Four folders down, and Unreal's Engine folder is skipped even though its .exe is bigger.
        #expect(SteamLibrary.iconExecutable(in: game, hasIcon: { _ in true })?.lastPathComponent == "Prominence-Win64-Shipping.exe")
        #expect(SteamLibrary.iconExecutable(in: game, hasIcon: { _ in false }) == nil)      // no icon anywhere
    }

    @Test func bottlesGetTheirOwnDesktopAndDocuments() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-folders-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let macDesktop = root.appendingPathComponent("Mac Desktop", isDirectory: true)
        try fm.createDirectory(at: macDesktop, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: macDesktop.appendingPathComponent("mine.txt"))
        let user = root.appendingPathComponent("prefix/drive_c/users/kallum", isDirectory: true)
        try fm.createDirectory(at: user.appendingPathComponent("AppData"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: user.appendingPathComponent("Desktop"), withDestinationURL: macDesktop)
        try fm.createDirectory(at: user.appendingPathComponent("Documents"), withIntermediateDirectories: true)

        let replaced = BottleFolders.isolate(prefix: root.appendingPathComponent("prefix"))
        #expect(replaced.map(\.lastPathComponent) == ["Desktop"])
        #expect((try? fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Desktop").path)) == nil)
        #expect(try fm.contentsOfDirectory(atPath: user.appendingPathComponent("Desktop").path).isEmpty)
        #expect(fm.fileExists(atPath: macDesktop.appendingPathComponent("mine.txt").path))   // the Mac's files are untouched
        #expect(BottleFolders.isolate(prefix: root.appendingPathComponent("prefix")).isEmpty)  // nothing left to do
    }

    @Test func launchersOfRemovedProgramsAreDeleted() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let exe = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)
        let apps = root.appendingPathComponent("apps", isDirectory: true)
        let wine = URL(fileURLWithPath: "/opt/wine/bin/wine")
        let steam = BottleProgram(name: "Steam", path: "Program Files (x86)/Steam/steam.exe", isLauncher: true, recipeID: Catalog.steamRecipeID)
        var game = BottleProgram(name: "ROB RUN", path: "Program Files (x86)/Steam/steam.exe")
        game.steamAppID = "1"
        var bottle = Bottle(displayName: "Steam", state: .ready)
        bottle.programs = [steam, game]
        let (steamApp, gameApp) = try await MainActor.run {
            (try BottleLauncher.build(program: steam, bottle: bottle, prefix: prefix, wine: wine, appsRoot: apps),
             try BottleLauncher.build(program: game, bottle: bottle, prefix: prefix, wine: wine, appsRoot: apps))
        }
        let unrelated = apps.appendingPathComponent(bottle.id.uuidString).appendingPathComponent("Mine.app")
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: true)

        bottle.programs = [steam]                                            // the game was uninstalled
        BottleLauncher.removeStaleLaunchers(for: bottle, appsRoot: apps)
        #expect(!fm.fileExists(atPath: gameApp.path))
        #expect(fm.fileExists(atPath: steamApp.path))
        #expect(fm.fileExists(atPath: unrelated.path))                      // not Decanter's, left alone
    }
}

@Suite struct D3DMetalBottles {
    @Test func steamGamesStartDirectlyInD3DMetalBottles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-d3dm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let steamExe = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
        try fm.createDirectory(at: steamExe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steamExe)
        var game = BottleProgram(name: "Prominence Poker", path: "Program Files (x86)/Steam/steam.exe",
                                 arguments: ["-silent", "steam://rungameid/384180"])
        game.steamAppID = "384180"
        game.steamInstallDir = "Prominence Poker"
        game.iconPath = "Program Files (x86)/Steam/steamapps/common/Prominence Poker/Prominence/Binaries/Win64/Prominence-Win64-Shipping.exe"
        var bottle = Bottle(displayName: "Steam", state: .ready)
        bottle.graphics = .d3dmetal

        let app = try await MainActor.run {
            try BottleLauncher.build(program: game, bottle: bottle, prefix: prefix,
                                     wine: URL(fileURLWithPath: "/opt/engine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
        }
        let launch = app.appendingPathComponent("Contents/MacOS/launch")
        let script = try String(contentsOf: launch, encoding: .utf8)
        #expect(script.contains(#""$WINE" "$EXE" -applaunch "$APP_ID""#))     // Steam starts the game: overlay works
        #expect(script.contains("Prominence-Win64-Shipping.exe"))
        #expect(script.contains(#""$WINE" "$EXE" -silent"#))                    // Steam started in the menu bar
        #expect(script.contains(#"grep -qF '[Logged On'"#))                    // …and signed in first
        #expect(script.contains("steam://open/main"))                          // a needed sign-in is shown, not waited on
        #expect(!script.contains("steam://rungameid"))                         // -applaunch, not a steam:// link
        #expect(script.contains(#"grep -qF -- 'steamapps\common\'"#))

        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/bash")
        check.arguments = ["-n", launch.path]
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)

        // Without a known .exe it falls back to asking Steam.
        game.iconPath = "Program Files (x86)/Steam/appcache/librarycache/384180/x.jpg"
        let fallback = try await MainActor.run {
            try BottleLauncher.build(program: game, bottle: bottle, prefix: prefix,
                                     wine: URL(fileURLWithPath: "/opt/engine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
        }
        #expect(try String(contentsOf: fallback.appendingPathComponent("Contents/MacOS/launch"), encoding: .utf8).contains("steam://rungameid/384180"))
    }

    @Test func importedD3DMetalIsInstalledTheWayTheEngineExpects() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-d3dm-assemble-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        // A Game Porting Toolkit "redist/lib" with D3DMetal's files.
        let lib = root.appendingPathComponent("Evaluation/redist/lib", isDirectory: true)
        let framework = lib.appendingPathComponent("external/D3DMetal.framework/Resources", isDirectory: true)
        try fm.createDirectory(at: framework, withIntermediateDirectories: true)
        try (["CFBundleShortVersionString": "3.0"] as NSDictionary).write(to: framework.appendingPathComponent("Info.plist"))
        try Data("dylib".utf8).write(to: lib.appendingPathComponent("external/libd3dshared.dylib"))
        try fm.createDirectory(at: lib.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
        for dll in ["d3d11", "dxgi", "d3d12"] { try Data("D3DM \(dll)".utf8).write(to: lib.appendingPathComponent("wine/x86_64-windows/\(dll).dll")) }
        #expect(D3DMetalRuntime.findRedist(in: root)?.standardizedFileURL == lib.standardizedFileURL)

        // An engine with Wine's own d3d11.dll.
        let engine = root.appendingPathComponent("engine", isDirectory: true)
        try fm.createDirectory(at: engine.appendingPathComponent("lib/wine/x86_64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: engine.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        try Data("wine d3d11".utf8).write(to: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll"))

        try D3DMetalRuntime.assemble(engine: engine, imported: lib)
        #expect(try String(contentsOf: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll"), encoding: .utf8) == "D3DM d3d11")
        #expect(try fm.destinationOfSymbolicLink(atPath: engine.appendingPathComponent("lib/wine/x86_64-unix/dxgi.so").path)
                == "../../external/libd3dshared.dylib")                         // links, never copies
        #expect(fm.fileExists(atPath: engine.appendingPathComponent("lib/external/D3DMetal.framework/Resources/Info.plist").path))
        #expect(D3DMetalRuntime.version(ofFramework: engine.appendingPathComponent("lib/external/D3DMetal.framework")) == "3.0")
        #expect(!fm.fileExists(atPath: engine.appendingPathComponent("lib/wine/x86_64-unix/nvapi64.so").path))   // only DLLs it has
    }

    @Test func d3dmetalSetupsCanBeSharedWithoutBottles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-d3dm-share-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        // Apple's toolkit: the licence at the top of the disk, D3DMetal in redist/lib.
        let disk = root.appendingPathComponent("disk", isDirectory: true)
        let lib = disk.appendingPathComponent("redist/lib", isDirectory: true)
        let framework = lib.appendingPathComponent("external/D3DMetal.framework/Resources", isDirectory: true)
        try fm.createDirectory(at: framework, withIntermediateDirectories: true)
        try (["CFBundleShortVersionString": "4.0"] as NSDictionary).write(to: framework.appendingPathComponent("Info.plist"))
        try Data("dylib".utf8).write(to: lib.appendingPathComponent("external/libd3dshared.dylib"))
        try fm.createDirectory(at: lib.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
        try Data("D3DM d3d11".utf8).write(to: lib.appendingPathComponent("wine/x86_64-windows/d3d11.dll"))
        try Data("Apple licence".utf8).write(to: disk.appendingPathComponent("License.rtf"))
        let licence = D3DMetalRuntime.findLicence(near: lib, upTo: disk)
        #expect(licence?.lastPathComponent == "License.rtf")

        // This Mac's setup: an engine with D3DMetal installed, and the imported copy with the licence.
        let mine = root.appendingPathComponent("mine", isDirectory: true)
        let engine = mine.appendingPathComponent("engine", isDirectory: true)
        try fm.createDirectory(at: engine.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: engine.appendingPathComponent("lib/wine/x86_64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: engine.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: engine.appendingPathComponent("bin/wine"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.appendingPathComponent("bin/wine").path)
        let imported = mine.appendingPathComponent("imported", isDirectory: true)
        try fm.copyItem(at: lib, to: imported)
        try fm.copyItem(at: licence!, to: imported.appendingPathComponent("License.rtf"))
        try D3DMetalRuntime.assemble(engine: engine, imported: imported)

        let zip = root.appendingPathComponent("setup.zip")
        try await D3DMetalRuntime.exportSetup(to: zip, engine: engine, imported: imported,
                                              work: root.appendingPathComponent("work"), log: { _ in })
        #expect(fm.fileExists(atPath: zip.path))

        // A friend's Mac imports it.
        let friend = root.appendingPathComponent("friend", isDirectory: true)
        let manifest = try await D3DMetalRuntime.importSetup(from: zip, root: friend, log: { _ in })
        #expect(manifest.d3dmetalVersion == "4.0")
        #expect(manifest.engineVersion == D3DMetalRuntime.engineVersion)
        #expect(fm.isExecutableFile(atPath: friend.appendingPathComponent("engine/bin/wine").path))
        #expect(fm.fileExists(atPath: friend.appendingPathComponent("imported/License.rtf").path))   // Apple's notice travels with it
        #expect(fm.fileExists(atPath: friend.appendingPathComponent("engine/lib/external/D3DMetal.framework/Resources/Info.plist").path))
        #expect(try fm.destinationOfSymbolicLink(atPath: friend.appendingPathComponent("engine/lib/wine/x86_64-unix/d3d11.so").path)
                == "../../external/libd3dshared.dylib")
        #expect(!fm.fileExists(atPath: friend.appendingPathComponent(".shared-import").path))

        // Anything else is refused.
        let junk = root.appendingPathComponent("junk.zip")
        try Data("not a zip".utf8).write(to: junk)
        var refused = false
        do { try await D3DMetalRuntime.importSetup(from: junk, root: root.appendingPathComponent("other"), log: { _ in }) }
        catch { refused = error is DecanterError }
        #expect(refused)
    }

    @Test func builtInD3DMetalInstallsItselfOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-d3dm-bundled-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        func makeD3DMetal(at folder: URL, version: String) throws {
            let resources = folder.appendingPathComponent("external/D3DMetal.framework/Resources", isDirectory: true)
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try (["CFBundleShortVersionString": version] as NSDictionary).write(to: resources.appendingPathComponent("Info.plist"))
            try Data("dylib".utf8).write(to: folder.appendingPathComponent("external/libd3dshared.dylib"))
            try fm.createDirectory(at: folder.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
            try Data("D3DM \(version)".utf8).write(to: folder.appendingPathComponent("wine/x86_64-windows/d3d11.dll"))
        }
        let app = root.appendingPathComponent("Decanter.app/Contents/Resources/D3DMetal", isDirectory: true)
        try makeD3DMetal(at: app, version: "4.0b3")
        let engine = root.appendingPathComponent("support/engine", isDirectory: true)
        try fm.createDirectory(at: engine.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: engine.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: engine.appendingPathComponent("bin/wine"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.appendingPathComponent("bin/wine").path)
        let imported = root.appendingPathComponent("support/imported", isDirectory: true)

        #expect(try D3DMetalRuntime.installBundled(from: app, engine: engine, imported: imported))
        #expect(try String(contentsOf: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll"), encoding: .utf8) == "D3DM 4.0b3")
        #expect(try !D3DMetalRuntime.installBundled(from: app, engine: engine, imported: imported))      // already there
        #expect(try !D3DMetalRuntime.installBundled(from: nil, engine: engine, imported: imported))      // build without it

        // A newer Decanter carrying another version replaces it.
        try fm.removeItem(at: app)
        try makeD3DMetal(at: app, version: "4.1")
        #expect(try D3DMetalRuntime.installBundled(from: app, engine: engine, imported: imported))
        #expect(D3DMetalRuntime.version(ofFramework: imported.appendingPathComponent("external/D3DMetal.framework")) == "4.1")
    }

    @Test func crossoverUserIsMergedBackIntoTheRealUser() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("decanter-cxuser-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: prefix) }
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        let stray = users.appendingPathComponent("crossover/AppData/Local/Steam", isDirectory: true)
        let real = users.appendingPathComponent("kallum/AppData/Local/Steam", isDirectory: true)
        try fm.createDirectory(at: stray, withIntermediateDirectories: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("old sign-in".utf8).write(to: real.appendingPathComponent("local.vdf"))
        try Data("new sign-in".utf8).write(to: stray.appendingPathComponent("local.vdf"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: real.appendingPathComponent("local.vdf").path)
        try Data("mine".utf8).write(to: real.appendingPathComponent("settings.vdf"))
        try Data("stale".utf8).write(to: stray.appendingPathComponent("settings.vdf"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: stray.appendingPathComponent("settings.vdf").path)
        try Data("new".utf8).write(to: stray.appendingPathComponent("htmlcache.txt"))
        try fm.createDirectory(at: users.appendingPathComponent("crossover/Saved Games/Game"), withIntermediateDirectories: true)
        let reg = #"""
        [Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Shell Folders]
        "AppData"="C:\\users\\crossover\\AppData\\Roaming"
        "Desktop"="C:\\users\\CrossOver"
        "Other"="C:\\users\\crossoverfan\\x"
        """#
        try reg.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)

        #expect(BottleFolders.repairCrossOverUser(prefix: prefix, user: "kallum", engineUsesRealName: false))
        #expect(try String(contentsOf: real.appendingPathComponent("local.vdf"), encoding: .utf8) == "new sign-in")  // newer wins
        #expect(try String(contentsOf: real.appendingPathComponent("settings.vdf"), encoding: .utf8) == "mine")       // …either way
        #expect(fm.fileExists(atPath: real.appendingPathComponent("htmlcache.txt").path))                           // missing ones move over
        #expect(fm.fileExists(atPath: users.appendingPathComponent("kallum/Saved Games/Game").path))
        let fixed = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        #expect(fixed.contains(#""AppData"="C:\\users\\kallum\\AppData\\Roaming""#))
        #expect(fixed.contains(#""Desktop"="C:\\users\\kallum""#))
        #expect(fixed.contains("crossoverfan"))                                                                   // only that exact user
        #expect(try fm.destinationOfSymbolicLink(atPath: users.appendingPathComponent("crossover").path) == "kallum")  // one profile
        let aside = users.appendingPathComponent(".crossover-leftovers/AppData/Local/Steam", isDirectory: true)
        #expect(try String(contentsOf: aside.appendingPathComponent("local.vdf"), encoding: .utf8) == "old sign-in")  // older kept, set aside
        #expect(try String(contentsOf: aside.appendingPathComponent("settings.vdf"), encoding: .utf8) == "stale")
        #expect(!BottleFolders.repairCrossOverUser(prefix: prefix, user: "kallum", engineUsesRealName: false))      // nothing left to do
    }

    @Test func engineUsesTheMacUserNameForTheWindowsProfile() throws {
        let fm = FileManager.default
        let engine = fm.temporaryDirectory.appendingPathComponent("decanter-profile-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: engine) }
        func utf16(_ s: String) -> Data { Data(s.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }) }
        for arch in D3DMetalRuntime.profileNameArchs {
            let dll = engine.appendingPathComponent("lib/wine/\(arch)/shell32.dll")
            try fm.createDirectory(at: dll.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data(repeating: 0x90, count: 100)
            data.append(utf16("crossover")); data.append(Data(count: 2)); data.append(utf16("_SHExpand"))
            try data.write(to: dll)
        }
        #expect(!D3DMetalRuntime.canUseProfileName("kallumsmith"))             // 11 characters: too long
        #expect(!D3DMetalRuntime.canUseProfileName("crossover"))
        #expect(try D3DMetalRuntime.patchProfileName("kallum", engine: engine))
        #expect(D3DMetalRuntime.usesProfileName("kallum", engine: engine))
        #expect(try !D3DMetalRuntime.patchProfileName("kallum", engine: engine))   // already done
        for arch in D3DMetalRuntime.profileNameArchs {
            let data = try Data(contentsOf: engine.appendingPathComponent("lib/wine/\(arch)/shell32.dll"))
            var expected = utf16("kallum"); expected.append(Data(count: 8))
            #expect(data.range(of: expected) != nil)
            #expect(data.range(of: utf16("crossover")) == nil)
            #expect(data.range(of: utf16("_SHExpand")) != nil)                  // neighbours untouched
            #expect(data.count == 100 + 20 + 18)
        }
        // A setup shared from another Mac (another name) is rewritten for this one.
        #expect(try D3DMetalRuntime.patchProfileName("sam", engine: engine))
        #expect(D3DMetalRuntime.usesProfileName("sam", engine: engine))
        #expect(try !D3DMetalRuntime.patchProfileName("kallumsmith", engine: engine))
        #expect(D3DMetalRuntime.usesProfileName("sam", engine: engine))

        // Bottles drop the old link once the engine uses the real name, and keep it otherwise.
        let prefix = engine.appendingPathComponent("prefix", isDirectory: true)
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        try fm.createDirectory(at: users.appendingPathComponent("sam"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: users.appendingPathComponent("crossover").path, withDestinationPath: "sam")
        #expect(!BottleFolders.repairCrossOverUser(prefix: prefix, user: "sam", engineUsesRealName: false))
        #expect(BottleFolders.repairCrossOverUser(prefix: prefix, user: "sam", engineUsesRealName: true))
        #expect((try? fm.attributesOfItem(atPath: users.appendingPathComponent("crossover").path)) == nil)

        // Stray registry paths are fixed even with no crossover folder.
        try #""Desktop"="C:\\users\\crossover\\Desktop""#.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
        #expect(BottleFolders.repairCrossOverUser(prefix: prefix, user: "sam", engineUsesRealName: true))
        #expect(try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8) == #""Desktop"="C:\\users\\sam\\Desktop""#)
        #expect(!BottleFolders.repairCrossOverUser(prefix: prefix, user: "sam", engineUsesRealName: true))
    }

    @Test func d3dmetalBottlesNeedTheirRuntime() {
        var bottle = Bottle(displayName: "Games", state: .ready)
        bottle.graphics = .d3dmetal
        if !D3DMetalRuntime.isReady {
            #expect(BottleRuntime.wine(for: bottle) == nil)
        }
        bottle.customWinePath = "/bin/sh"                                       // a custom Wine always wins
        #expect(BottleRuntime.wine(for: bottle)?.path == "/bin/sh")
    }
}

@Suite struct Updates {
    @Test func versionsCompareNumerically() {
        #expect(Updater.isNewer("0.10.0", than: "0.9.2"))
        #expect(Updater.isNewer("1.0.1", than: "1.0"))
        #expect(!Updater.isNewer("1.0", than: "1.0.0"))
        #expect(!Updater.isNewer("0.1.0", than: "0.2.0"))
        #expect(Updater.isNewer("4.8.8", than: "4.8.7"))
    }

    @Test func updateLinksMustBeSecure() {
        #expect(Updater.directLink("http://example.com/update.json") == nil)
        #expect(Updater.directLink("file:///etc/passwd") == nil)
        #expect(Updater.directLink("http://127.0.0.1:8765/update.json") != nil)          // testing on this Mac
        #expect(Updater.directLink("https://example.com/update.json")?.absoluteString == "https://example.com/update.json")
        #expect(Updater.directLink("https://www.dropbox.com/scl/fi/abc/update.json?rlkey=x&dl=0")?.absoluteString
                == "https://www.dropbox.com/scl/fi/abc/update.json?rlkey=x&dl=1")
    }

    @Test func feedDecodes() throws {
        let json = #"{"decanter":{"version":"0.2.0","url":"https://e.com/P.zip","sha256":"ab"},"d3dmetal":{"version":"4.0b3","engine":"4.8.7","url":"https://e.com/D.zip","sha256":"cd"},"notes":"Hi"}"#
        let feed = try JSONDecoder().decode(UpdateFeed.self, from: Data(json.utf8))
        #expect(feed.decanter?.version == "0.2.0")
        #expect(feed.d3dmetal?.engine == "4.8.7")
        #expect(feed.notes == "Hi")
        #expect(try JSONDecoder().decode(UpdateFeed.self, from: Data("{}".utf8)) == UpdateFeed())
    }

    @Test func downloadedAppIsCheckedThenSwappedIn() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        func makeApp(_ app: URL, version: String, id: String = "io.github.decanter") async throws {
            try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/Decanter"))
            try (["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Decanter",
                  "CFBundlePackageType": "APPL"] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
            let signed = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", app.path])
            #expect(signed == 0)
        }
        func zip(_ app: URL, to file: URL) async {
            _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", "--keepParent", app.path, file.path])
        }
        let build = root.appendingPathComponent("build", isDirectory: true)
        let updates = root.appendingPathComponent("updates", isDirectory: true)
        try fm.createDirectory(at: updates, withIntermediateDirectories: true)

        try await makeApp(build.appendingPathComponent("Decanter.app"), version: "0.2.0")
        let good = updates.appendingPathComponent("good.zip")
        await zip(build.appendingPathComponent("Decanter.app"), to: good)
        let staged = try await Updater.stageApp(from: good, expecting: "0.2.0", bundleID: "io.github.decanter")
        #expect(fm.fileExists(atPath: staged.appendingPathComponent("Contents/Info.plist").path))

        // Wrong version or another app: refused.
        var refused = 0
        do { _ = try await Updater.stageApp(from: good, expecting: "0.3.0", bundleID: "io.github.decanter") } catch { refused += 1 }
        do { _ = try await Updater.stageApp(from: good, expecting: "0.2.0", bundleID: "com.example.other") } catch { refused += 1 }
        #expect(refused == 2)
        let restaged = try await Updater.stageApp(from: good, expecting: "0.2.0", bundleID: "io.github.decanter")

        // The swap runs once Decanter (here: a finished process) has quit.
        let installed = root.appendingPathComponent("Applications/Decanter.app", isDirectory: true)
        try await makeApp(installed, version: "0.1.0")
        let script = root.appendingPathComponent("swap.sh")
        try Updater.swapScript(pid: 999_999, app: installed, staged: restaged, reopen: false)
            .write(to: script, atomically: true, encoding: .utf8)
        let swapped = await ProcessRunner.run(URL(fileURLWithPath: "/bin/bash"), [script.path])
        #expect(swapped == 0)
        #expect(Bundle(url: installed)?.infoDictionary?["CFBundleShortVersionString"] as? String == "0.2.0")
        #expect(!fm.fileExists(atPath: restaged.path))
        #expect(!fm.fileExists(atPath: good.path))                              // the download is cleaned up

        // If the new app can't be moved in, the old one goes back.
        try Updater.swapScript(pid: 999_999, app: installed, staged: root.appendingPathComponent("missing.app"), reopen: false)
            .write(to: script, atomically: true, encoding: .utf8)
        _ = await ProcessRunner.run(URL(fileURLWithPath: "/bin/bash"), [script.path])
        #expect(Bundle(url: installed)?.infoDictionary?["CFBundleShortVersionString"] as? String == "0.2.0")
    }
}

@Suite struct WineServerFolder {
    @Test func launchersMakeTheServerFolderPrivate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-wsf-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let exe = prefix.appendingPathComponent("drive_c/app.exe")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)
        let program = BottleProgram(name: "App", path: "app.exe")
        let bottle = Bottle(displayName: "Apps", state: .ready)
        let app = try await MainActor.run {
            try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix,
                                     wine: URL(fileURLWithPath: "/opt/wine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
        }
        let script = try String(contentsOf: app.appendingPathComponent("Contents/MacOS/launch"), encoding: .utf8)
        #expect(script.contains(#"chmod 700 "$WS""#))
        #expect(script.contains(#"[ -O "$WS" ]"#))                 // only a folder of ours
    }
}

@Suite struct SteamDockIcon {
    @Test func steamStartsSilentlyThenOpensItsWindow() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-steamdock-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let exe = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)
        var steam = BottleProgram(name: "Steam", path: "Program Files (x86)/Steam/steam.exe", isLauncher: true,
                                  recipeID: Catalog.steamRecipeID)
        steam.arguments = ["-no-browser", "-cef-disable-gpu"]                 // saved by an old version
        let bottle = Bottle(displayName: "Steam", state: .ready)
        let app = try await MainActor.run {
            try BottleLauncher.build(program: steam, bottle: bottle, prefix: prefix,
                                     wine: URL(fileURLWithPath: "/opt/wine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
        }
        let launch = app.appendingPathComponent("Contents/MacOS/launch")
        let script = try String(contentsOf: launch, encoding: .utf8)
        #expect(script.contains(#""$WINE" "$EXE" -silent"#))               // no splash, so no second Dock icon
        #expect(script.contains("steam://open/main"))                      // …then Steam's window
        #expect(script.contains(#"wait "$STEAM_PID""#))
        #expect(!script.contains("-no-browser"))                           // old flags never reach Steam
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/bash")
        check.arguments = ["-n", launch.path]
        try check.run(); check.waitUntilExit()
        #expect(check.terminationStatus == 0)
    }
}

@Suite struct YourOwnApplications {
    @Test func recognisesInstallersAndNamesBottles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("decanter-kind-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let exe = dir.appendingPathComponent("vlc-3.0.21-win64-setup.exe"), msi = dir.appendingPathComponent("Tool.msi")
        let fake = dir.appendingPathComponent("photo.exe"), text = dir.appendingPathComponent("notes.txt")
        try Data("MZ\u{0}\u{0}".utf8).write(to: exe)
        try Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0]).write(to: msi)
        try Data("not a program".utf8).write(to: fake)
        try Data("MZ".utf8).write(to: text)
        #expect(ApplicationInstaller.kind(of: exe) == .exe)
        #expect(ApplicationInstaller.kind(of: msi) == .msi)
        #expect(ApplicationInstaller.kind(of: fake) == nil)                      // renamed non-program
        #expect(ApplicationInstaller.kind(of: text) == nil)
        #expect(ApplicationInstaller.command(for: .msi, staged: msi).prefix(2) == ["msiexec", "/i"])
        #expect(ApplicationInstaller.suggestedName(for: exe) == "Vlc")
        #expect(ApplicationInstaller.suggestedName(for: URL(fileURLWithPath: "/x/Notepad++ Installer x64.exe")) == "Notepad++")
        #expect(ApplicationInstaller.driveCPath(fromWindows: #"C:\Program Files\VLC\vlc.exe"#) == "Program Files/VLC/vlc.exe")
        #expect(ApplicationInstaller.driveCPath(fromWindows: #"D:\Games\x.exe"#) == nil)
        #expect(ApplicationInstaller.driveCPath(fromWindows: #"C:\..\x.exe"#) == nil)
        #expect(ApplicationInstaller.isHelper("Program Files/VLC/uninstall.exe"))
        #expect(ApplicationInstaller.isHelper("Program Files/App/unins000.exe"))
        #expect(!ApplicationInstaller.isHelper("Program Files/VLC/vlc.exe"))
    }

    /// A minimal Windows shortcut: header, then LinkInfo with a local base path.
    static func shortcut(to target: String) -> Data {
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        var header = Data(count: 0x4C)
        header.replaceSubrange(0..<4, with: u32(0x4C))
        header.replaceSubrange(0x14..<0x18, with: u32(0x2))                      // HasLinkInfo
        let volume = u32(0x10) + u32(3) + u32(0x1234) + u32(0x10)               // VolumeID, empty label
        let path = Data(target.utf8) + Data([0])
        let headerSize = 0x1C
        let volumeOffset = headerSize, pathOffset = headerSize + volume.count, suffixOffset = pathOffset + path.count
        var info = u32(0) + u32(headerSize) + u32(1) + u32(volumeOffset) + u32(pathOffset) + u32(0) + u32(suffixOffset)
        info += volume + path + Data([0])
        info.replaceSubrange(0..<4, with: u32(info.count))
        return header + info
    }

    @Test func findsAppsFromShortcutsOrProgramFiles() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("decanter-find-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: prefix) }
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        func put(_ path: String, _ data: Data = Data("MZ".utf8)) throws {
            let url = driveC.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try put("Program Files/Old/old.exe")
        let lnkData = Self.shortcut(to: #"C:\Program Files\Tool\tool.exe"#)
        let lnkFile = driveC.appendingPathComponent("x.lnk")
        try lnkData.write(to: lnkFile)
        #expect(ApplicationInstaller.shortcutTarget(lnkFile) == #"C:\Program Files\Tool\tool.exe"#)
        try fm.removeItem(at: lnkFile)

        let before = ApplicationInstaller.snapshot(prefix: prefix)
        // An installer that makes a Start Menu shortcut, plus an uninstaller.
        try put("Program Files/Tool/tool.exe")
        try put("Program Files/Tool/uninstall.exe")
        try put("ProgramData/Microsoft/Windows/Start Menu/Programs/Tool/Tool Deluxe.lnk", lnkData)
        let found = ApplicationInstaller.newPrograms(prefix: prefix, before: before)
        #expect(found.map(\.name) == ["Tool Deluxe"])
        #expect(found.map(\.path) == ["Program Files/Tool/tool.exe"])

        // No shortcuts: the shallowest new programs, without helpers.
        let before2 = ApplicationInstaller.snapshot(prefix: prefix)
        try put("Program Files (x86)/Pad/pad.exe")
        try put("Program Files (x86)/Pad/plugins/deep/thing.exe")
        try put("Program Files (x86)/Pad/updater.exe")
        let fallback = ApplicationInstaller.newPrograms(prefix: prefix, before: before2)
        #expect(fallback.map(\.path) == ["Program Files (x86)/Pad/pad.exe"])
    }

    @Test func installsIntoANewBottleAndAddsATile() async throws {
        let fm = FileManager.default
        let store = Bottles.tempStore(), wine = try LauncherInstalls.installingWine(creates: "Program Files/Tool/tool.exe")
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let dir = fm.temporaryDirectory.appendingPathComponent("decanter-inst-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let installer = dir.appendingPathComponent("tool-setup-1.2.exe")
        try Data("MZ installer".utf8).write(to: installer)

        let library = await BottleLibrary(store: store, wineOverride: wine, downloadOverride: LauncherInstalls.fakeInstaller)
        let (bottle, task) = try await library.installApplicationInNewBottle(installer, name: "Tool", windowsVersion: .win10)
        await task.value
        #expect(await library.errorMessage == nil)
        let saved = try store.load(bottle.id)
        #expect(saved.displayName == "Tool")
        #expect(saved.programs.map(\.path) == ["Program Files/Tool/tool.exe"])
        #expect(saved.programs.first?.name == "tool")
        #expect(fm.fileExists(atPath: installer.path))                           // the original is untouched
        #expect(!fm.fileExists(atPath: store.directory(for: bottle.id).appendingPathComponent("staging/tool-setup-1.2.exe").path))

        // Installing the same thing again adds no duplicate tile.
        await library.installApplication(installer, into: bottle.id).value
        #expect(try store.load(bottle.id).programs.count == 1)

        // Uninstalled (its program is gone): the tile goes.
        try fm.removeItem(at: store.prefixURL(for: bottle.id).appendingPathComponent("drive_c/Program Files/Tool/tool.exe"))
        let removed = try BottleManager.removeUninstalledPrograms(in: bottle.id, store: store, appsRoot: dir)
        #expect(removed.map(\.name) == ["tool"])
        #expect(try store.load(bottle.id).programs.isEmpty)
    }

    @Test func refusesFilesThatArentInstallers() async throws {
        let store = Bottles.tempStore(), wine = try BottleLifecycle.fakeWine()
        defer { BottleLifecycle.cleanUp(store, [wine]) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("decanter-photo-\(UUID().uuidString).exe")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("JPEG".utf8).write(to: file)
        let library = await BottleLibrary(store: store, wineOverride: wine, downloadOverride: LauncherInstalls.fakeInstaller)
        var refused = false
        do { _ = try await library.installApplicationInNewBottle(file, name: "X", windowsVersion: .win10) } catch { refused = true }
        #expect(refused)
        #expect(store.list().bottles.isEmpty)                                    // no bottle made for it
    }
}

@Suite struct ChromiumAppsAndDependencies {
    @Test func chromiumAppsStartWithSoftwareDrawing() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("decanter-chromium-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        // A Squirrel app: a starter Chatter.exe, and the app in app-2.1.0 with resources/app.asar.
        let local = prefix.appendingPathComponent("drive_c/users/me/AppData/Local/Chatter", isDirectory: true)
        try fm.createDirectory(at: local.appendingPathComponent("app-2.1.0/resources"), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: local.appendingPathComponent("Chatter.exe"))
        try Data("asar".utf8).write(to: local.appendingPathComponent("app-2.1.0/resources/app.asar"))
        let plain = prefix.appendingPathComponent("drive_c/Program Files/Pad/pad.exe")
        try fm.createDirectory(at: plain.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: plain)
        #expect(ApplicationInstaller.isChromiumApp(local.appendingPathComponent("Chatter.exe")))
        #expect(!ApplicationInstaller.isChromiumApp(plain))

        let bottle = Bottle(displayName: "Apps", state: .ready)
        func script(_ path: String) async throws -> String {
            let program = BottleProgram(name: "X", path: path)
            let app = try await MainActor.run {
                try BottleLauncher.build(program: program, bottle: bottle, prefix: prefix,
                                         wine: URL(fileURLWithPath: "/opt/wine/bin/wine"), appsRoot: root.appendingPathComponent("apps"))
            }
            return try String(contentsOf: app.appendingPathComponent("Contents/MacOS/launch"), encoding: .utf8)
        }
        #expect(try await script("users/me/AppData/Local/Chatter/Chatter.exe").contains("'--use-angle=swiftshader' '--in-process-gpu'"))
        #expect(try await !script("Program Files/Pad/pad.exe").contains("swiftshader"))
    }

    @Test func dependenciesOnlyComeFromMicrosoft() {
        #expect(Dependency.isMicrosoftHost("download.visualstudio.microsoft.com"))
        #expect(Dependency.isMicrosoftHost("download.microsoft.com"))
        #expect(!Dependency.isMicrosoftHost("microsoft.com.evil.example"))
        #expect(!Dependency.isMicrosoftHost("notmicrosoft.com"))
        let vc = URL(string: "https://download.visualstudio.microsoft.com/download/pr/e96/CC0FF0EB1DC3F5188AE6300FAEF32BF5BEEBA4BDD6E8E445A9184072096B713B/VC_redist.x64.exe")!
        #expect(Dependency.checksum(inPath: vc) == "cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b")
        #expect(Dependency.checksum(inPath: URL(string: "https://download.microsoft.com/a/b/NDP48.exe")!) == nil)
        #expect(Dependency.allCases.allSatisfy { $0.url.scheme == "https" })
    }

    @Test func bottlesRememberTheirDependencies() throws {
        var bottle = Bottle(displayName: "Apps", state: .ready)
        bottle.dependencies = [.dotnet48]
        let decoded = try JSONDecoder().decode(Bottle.self, from: JSONEncoder().encode(bottle))
        #expect(decoded.dependencies == [.dotnet48])
        // Files from before dependencies existed still load.
        let old = #"{"schemaVersion":1,"id":"\#(UUID().uuidString)","displayName":"Old","kind":{"general":{}},"windowsVersion":"win10"}"#
        #expect(try JSONDecoder().decode(Bottle.self, from: Data(old.utf8)).dependencies.isEmpty)
    }
}

@Suite struct DependencyFiles {
    @Test func realRuntimesAreToldApartFromWinesStandIns() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("decanter-depfiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: prefix) }
        let windows = prefix.appendingPathComponent("drive_c/windows", isDirectory: true)
        try fm.createDirectory(at: windows.appendingPathComponent("system32"), withIntermediateDirectories: true)
        try fm.createDirectory(at: windows.appendingPathComponent("syswow64"), withIntermediateDirectories: true)
        var stub = Data("MZ".utf8); stub.append(Data(count: 62)); stub.append(Data("Wine builtin DLL".utf8))
        try stub.write(to: windows.appendingPathComponent("system32/vcruntime140.dll"))
        try Data("MZ microsoft".utf8).write(to: windows.appendingPathComponent("syswow64/vcruntime140.dll"))
        #expect(!Dependency.vcRedistX64.isPresent(prefix: prefix))               // Wine's stand-in
        #expect(Dependency.vcRedistX86.isPresent(prefix: prefix))                // Microsoft's file
        #expect(!Dependency.dotnet48.isPresent(prefix: prefix))
        let clr = windows.appendingPathComponent("Microsoft.NET/Framework64/v4.0.30319/clr.dll")
        try fm.createDirectory(at: clr.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: clr)
        #expect(!Dependency.dotnet48.isPresent(prefix: prefix))                  // runtime, but no loader yet
        try stub.write(to: windows.appendingPathComponent("system32/mscoree.dll"))
        #expect(!Dependency.dotnet48.isPresent(prefix: prefix))                  // Wine's stand-in loader
        try Data("MZ microsoft".utf8).write(to: windows.appendingPathComponent("system32/mscoree.dll"))
        #expect(Dependency.dotnet48.isPresent(prefix: prefix))
    }
}

@Suite struct LeftoverProcesses {
    @Test func findsWhichBottleEachWineProcessBelongsTo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("decanter-proc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let prefix = dir.appendingPathComponent("prefix")
        // macOS hides the environment of its own system programs; Wine isn't one, and neither is this copy.
        let sleeper = dir.appendingPathComponent("sleeper")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: sleeper)
        _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", sleeper.path])
        let child = Process()
        child.executableURL = sleeper
        child.arguments = ["20"]
        child.environment = ["WINEPREFIX": prefix.path]
        try child.run()
        defer { child.terminate() }
        try await Task.sleep(for: .milliseconds(300))
        let found = WineProcesses.all().filter { $0.pid == child.processIdentifier }
        #expect(found.map(\.prefix) == [prefix.standardizedFileURL.path])
        #expect(WineProcesses.environment(of: child.processIdentifier)["WINEPREFIX"] == prefix.path)
        #expect(WineProcesses.arguments(of: child.processIdentifier) == [sleeper.path, "20"])
        #expect(!WineProcesses.launcherRunning(forBottle: UUID()))
        WineProcesses.terminate([child.processIdentifier])
        try await Task.sleep(for: .milliseconds(300))
        #expect(!child.isRunning)
    }
}

@Suite struct FrameRateLimits {
    @Test func limitsReachD3DMetalAndDXVKOnly() throws {
        var bottle = Bottle(displayName: "Games", state: .ready)
        let prefix = URL(fileURLWithPath: "/tmp/p")
        bottle.graphics = .d3dmetal
        #expect(BottleRuntime.environment(for: bottle, prefix: prefix)["D3DM_MAX_FPS"] == nil)      // off by default
        bottle.frameRateLimit = .fps60
        #expect(BottleRuntime.environment(for: bottle, prefix: prefix)["D3DM_MAX_FPS"] == "60")
        bottle.graphics = .dxvk
        #expect(BottleRuntime.environment(for: bottle, prefix: prefix)["DXVK_FRAME_RATE"] == "60")
        bottle.graphics = .wined3d                                                              // no cap there
        #expect(BottleRuntime.environment(for: bottle, prefix: prefix)["D3DM_MAX_FPS"] == nil)
        let decoded = try JSONDecoder().decode(Bottle.self, from: JSONEncoder().encode(bottle))
        #expect(decoded.frameRateLimit == .fps60)
        #expect(FrameRateLimit.allCases.map(\.label) == ["Off", "30 fps", "60 fps", "120 fps"])
    }
}

@Suite struct RunCommands {
    @Test func splitsCommandsKeepingQuotedSpacesAndBackslashes() {
        #expect(RunCommand.split(#""/Users/me/My Games/Setup.exe" /S"#) == ["/Users/me/My Games/Setup.exe", "/S"])
        #expect(RunCommand.split(#"C:\Program Files\App\app.exe --flag"#) == [#"C:\Program"#, #"Files\App\app.exe"#, "--flag"])
        #expect(RunCommand.split(#""C:\Program Files\App\app.exe" 'two words'"#) == [#"C:\Program Files\App\app.exe"#, "two words"])
        #expect(RunCommand.split("   ") == [])
        #expect(RunCommand.split(#"cmd /c "" x"#) == ["cmd", "/c", "", "x"])
    }

    @Test func installersGoThroughWindowsInstaller() {
        #expect(RunCommand.wineArguments(for: ["/tmp/Setup.MSI", "/quiet"]) == ["msiexec", "/i", "/tmp/Setup.MSI", "/quiet"])
        #expect(RunCommand.wineArguments(for: ["notepad"]) == ["notepad"])
        #expect(RunCommand.wineArguments(for: []) == [])
    }

    @Test func environmentVariablesAreCheckedAndParsed() throws {
        #expect(try RunCommand.environment(from: #"DXVK_HUD=fps MY_PATH="C:\a b" EMPTY="#)
                == ["DXVK_HUD": "fps", "MY_PATH": #"C:\a b"#, "EMPTY": ""])
        #expect(try RunCommand.environment(from: "") == [:])
        for bad in ["NOEQUALS", "1ABC=x", "BAD-NAME=x", "=x"] {
            do { _ = try RunCommand.environment(from: bad); Issue.record("accepted \(bad)") } catch {}
        }
    }

    @Test func loggingChannels() {
        #expect(RunCommand.wineDebug(logging: false, channels: "+seh") == "-all")
        #expect(RunCommand.wineDebug(logging: true, channels: "") == "err+all,warn+all,fixme-all")
        #expect(RunCommand.wineDebug(logging: true, channels: "+loaddll, +seh") == "err+all,warn+all,fixme-all,+loaddll,+seh")
    }

    @Test func onlyProgramsInsideTheBottleBecomeLaunchers() {
        let prefix = URL(fileURLWithPath: "/tmp/bottle/prefix")
        let inside = RunCommand.program(for: ["/tmp/bottle/prefix/drive_c/Program Files/App/App.exe", "-safe"], prefix: prefix)
        #expect(inside?.path == "Program Files/App/App.exe")
        #expect(inside?.name == "App")
        #expect(inside?.arguments == ["-safe"])
        #expect(RunCommand.program(for: [#"C:\Games\Game.exe"#], prefix: prefix)?.path == "Games/Game.exe")
        #expect(RunCommand.program(for: ["/Users/me/Desktop/Setup.exe"], prefix: prefix) == nil)        // outside the bottle
        #expect(RunCommand.program(for: ["/tmp/bottle/prefix/drive_c/../escape.exe"], prefix: prefix) == nil)
        #expect(RunCommand.program(for: [#"D:\Game.exe"#], prefix: prefix) == nil)                       // other drive
        #expect(RunCommand.program(for: ["notepad"], prefix: prefix) == nil)
    }
}

@Suite struct HighResolutionMode {
    @Test func savedWithTheBottleAndOffForOlderBottles() throws {
        var bottle = Bottle(displayName: "Games", state: .ready)
        #expect(bottle.retinaMode == false)
        bottle.retinaMode = true
        #expect(try JSONDecoder().decode(Bottle.self, from: JSONEncoder().encode(bottle)).retinaMode == true)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bottle)) as! [String: Any]
        json.removeValue(forKey: "retinaMode")
        let older = try JSONDecoder().decode(Bottle.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.retinaMode == false)
        #expect(Wine.retinaDPI == 2 * Wine.standardDPI)
    }

    @Test func installPageStarsFollowSupport() {
        #expect(InstallerRecipe.Support.available.stars > InstallerRecipe.Support.experimental.stars)
        #expect(InstallerRecipe.Support.planned.stars == 0)
        #expect([InstallerRecipe.Support.available, .experimental, .planned, .unsupported].allSatisfy { (0...5).contains($0.stars) && !$0.rating.isEmpty })
    }
}

@Suite struct GraphicsOptions {
    @Test func listedWithD3DMetalFirstAndWineD3DLast() {
        #expect(Graphics.allCases == [.d3dmetal, .dxmt, .dxvk, .wined3d])
        #expect(Graphics.dxmt.usesCrossOverEngine && Graphics.d3dmetal.usesCrossOverEngine)
        #expect(!Graphics.dxvk.usesCrossOverEngine && !Graphics.wined3d.usesCrossOverEngine)
        #expect(Graphics.dxmt.supportsDLSS && Graphics.d3dmetal.supportsDLSS && !Graphics.dxvk.supportsDLSS)
        #expect(!Graphics.dxmt.supportsFrameRateLimit)       // DXMT has no frame cap
    }

    @Test func switchesReachTheEnvironment() {
        let prefix = URL(fileURLWithPath: "/tmp/p")
        var bottle = Bottle(displayName: "Games", state: .ready)
        bottle.graphics = .d3dmetal
        var env = BottleRuntime.environment(for: bottle, prefix: prefix)
        #expect(env["WINEMSYNC"] == "1" && env["MTL_HUD_ENABLED"] == nil)
        #expect(env["D3DM_ENABLE_METALFX"] == nil && env["WINEDLLOVERRIDES"] == "nvngx=")   // DLSS bridge off

        bottle.dlss = true; bottle.metalHUD = true; bottle.msync = false
        env = BottleRuntime.environment(for: bottle, prefix: prefix)
        #expect(env["D3DM_ENABLE_METALFX"] == "1" && env["WINEDLLOVERRIDES"] == "nvngx=b")
        #expect(env["MTL_HUD_ENABLED"] == "1" && env["WINEMSYNC"] == "0" && env["WINEESYNC"] == "0")

        bottle.graphics = .dxmt
        env = BottleRuntime.environment(for: bottle, prefix: prefix)
        #expect(env["DXMT_ENABLE_NVEXT"] == "1" && env["D3DM_ENABLE_METALFX"] == nil)

        bottle.graphics = .dxvk                                  // no DLSS there: nothing set
        env = BottleRuntime.environment(for: bottle, prefix: prefix)
        #expect(env["WINEDLLOVERRIDES"] == nil && env["D3DM_ENABLE_METALFX"] == nil && env["DXMT_ENABLE_NVEXT"] == nil)

        bottle.dllOverrides = ["nvngx": "n"]                     // a bottle's own override wins
        bottle.graphics = .d3dmetal
        #expect(BottleRuntime.environment(for: bottle, prefix: prefix)["WINEDLLOVERRIDES"] == "nvngx=n")
    }

    @Test func newSettingsDefaultForOlderBottles() throws {
        let bottle = Bottle(displayName: "Old", state: .ready)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bottle)) as! [String: Any]
        for key in ["dlss", "metalHUD", "msync"] { json.removeValue(forKey: key) }
        let older = try JSONDecoder().decode(Bottle.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.msync && !older.dlss && !older.metalHUD)
    }

    @Test func dxmtGoesIntoACopyOfTheEngine() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("dxmt-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let engine = root.appendingPathComponent("d3dmetal-engine"), copy = root.appendingPathComponent("dxmt-engine")
        let release = root.appendingPathComponent("release/v0.80")
        for folder in ["bin", "lib/wine/x86_64-windows", "lib/wine/i386-windows", "lib/wine/x86_64-unix"] {
            try fm.createDirectory(at: engine.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for folder in ["x86_64-windows", "i386-windows", "x86_64-unix"] {
            try fm.createDirectory(at: release.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("d3dmetal".utf8).write(to: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll"))
        try fm.createSymbolicLink(atPath: engine.appendingPathComponent("lib/wine/x86_64-unix/d3d11.so").path,
                                  withDestinationPath: "../../external/libd3dshared.dylib")
        try Data("d3d12".utf8).write(to: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d12.dll"))
        for dll in ["d3d11", "dxgi", "winemetal"] {
            try Data("dxmt-\(dll)".utf8).write(to: release.appendingPathComponent("x86_64-windows/\(dll).dll"))
        }
        try Data("dxmt-32".utf8).write(to: release.appendingPathComponent("i386-windows/d3d11.dll"))
        try Data("so".utf8).write(to: release.appendingPathComponent("x86_64-unix/winemetal.so"))

        #expect(DXMTRuntime.folder(containing: "x86_64-windows", in: root.appendingPathComponent("release"))?
                    .resolvingSymlinksInPath().path == release.resolvingSymlinksInPath().path)
        try DXMTRuntime.build(from: release, source: engine, destination: copy)
        let read = { (path: String) in try? String(contentsOf: copy.appendingPathComponent(path), encoding: .utf8) }
        #expect(read("lib/wine/x86_64-windows/d3d11.dll") == "dxmt-d3d11")
        #expect(read("lib/wine/i386-windows/d3d11.dll") == "dxmt-32")
        #expect(read("lib/wine/x86_64-windows/d3d12.dll") == "d3d12")          // D3DMetal's DirectX 12 kept
        #expect(read("lib/wine/x86_64-unix/winemetal.so") == "so")
        #expect((try? fm.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("lib/wine/x86_64-unix/d3d11.so").path)) == nil)
        #expect(read("lib/wine/x86_64-windows/d3d11.dll") != nil)
        let original = try String(contentsOf: engine.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll"), encoding: .utf8)
        #expect(original == "d3dmetal")                                           // the D3DMetal engine is untouched
    }

    @Test func dlssBridgeComesFromAppleRedistUnderItsOwnName() {
        #expect(D3DMetalRuntime.graphicsDLLs.contains("nvngx"))
        #expect(D3DMetalRuntime.redistNames["nvngx"] == "nvngx-on-metalfx")
    }

    @Test func installersShowTheirWindows() {
        #expect(Catalog.recipes.first { $0.id == Catalog.steamRecipeID }?.install?.installerArguments == [])
        #expect(Dependency.vcRedistX64.installerArguments.contains("/passive"))
        #expect(!Dependency.dotnet48.installerArguments.contains("/q"))
    }
}

@Suite struct SwitchingWine {
    @Test func prefixIsMarkedCurrentForTheNewWine() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mark-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let wine = root.appendingPathComponent("wine/bin/wine"), inf = root.appendingPathComponent("wine/share/wine/wine.inf")
        let prefix = root.appendingPathComponent("prefix")
        for dir in [wine.deletingLastPathComponent(), inf.deletingLastPathComponent(), prefix] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: inf)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_795_706_393)], ofItemAtPath: inf.path)
        let stamp = prefix.appendingPathComponent(".update-timestamp")

        Wine.markPrefixCurrent(prefix, for: wine)                       // never set up: left alone
        #expect(!fm.fileExists(atPath: stamp.path))

        try "1790349735\n".write(to: stamp, atomically: true, encoding: .utf8)
        Wine.markPrefixCurrent(prefix, for: wine)
        #expect(try String(contentsOf: stamp, encoding: .utf8) == "1795706393\n")

        try "disable\n".write(to: stamp, atomically: true, encoding: .utf8)   // turned off by hand: kept
        Wine.markPrefixCurrent(prefix, for: wine)
        #expect(try String(contentsOf: stamp, encoding: .utf8) == "disable\n")
    }
}

@Suite struct MoreDependencies {
    @Test func everyDownloadIsMicrosoftsAndChecked() {
        for dependency in Dependency.allCases {
            // aka.ms is Microsoft's link shortener: the host the download ends at is what's checked.
            #expect(dependency.url.host == "aka.ms" || Dependency.isMicrosoftHost(dependency.url.host))
            #expect(dependency.url.scheme == "https")
            // Fixed releases carry a pinned checksum; the others are checked by their link (VC++
            // 2015–2022) or are Microsoft's moving .NET download.
            if ![.vcRedistX64, .vcRedistX86, .dotnet48].contains(dependency) {
                #expect(dependency.sha256?.count == 64)
            }
        }
        #expect(Set(Dependency.allCases.map(\.fileName)).count == Dependency.allCases.count)   // no clashes in staging
        #expect(Dependency.recommended == [.vcRedistX64, .vcRedistX86, .directX, .dotnet48])
        #expect(Dependency.allCases.last == .dotnet48)                                          // slowest last
    }

    @Test func directXIsJudgedByMicrosoftsFilesAndOverridesOnlyHelpers() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("dx-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: prefix) }
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)
        let microsoft = Data("MZ".utf8) + Data(repeating: 0, count: 64)
        let wine = Data("MZ".utf8) + Data("Wine builtin DLL".utf8)
        #expect(!Dependency.directX.isPresent(prefix: prefix))
        for name in ["d3dx11_43", "d3dcompiler_43", "d3dx9_43", "d3dcompiler_33"] {
            try microsoft.write(to: system32.appendingPathComponent("\(name).dll"))
        }
        try wine.write(to: system32.appendingPathComponent("d3dx10_43.dll"))          // Wine's: not overridden
        try microsoft.write(to: system32.appendingPathComponent("xinput1_3.dll"))     // controllers stay Wine's
        try microsoft.write(to: system32.appendingPathComponent("d3dcompiler_47.dll"))// newer than DirectX 2010
        #expect(Dependency.directX.isPresent(prefix: prefix))                         // no 32-bit side here
        #expect(Dependency.directXHelperNames(inSystem32: system32) == ["d3dcompiler_33", "d3dcompiler_43", "d3dx11_43", "d3dx9_43"])
        let reg = Dependency.nativeOverridesRegistry(["d3dx11_43"])
        #expect(reg.hasPrefix("Windows Registry Editor Version 5.00\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\r\n"))
        #expect(reg.contains("\"d3dx11_43\"=\"native,builtin\"\r\n"))
        #expect(!Dependency.vcRedist2013X64.isPresent(prefix: prefix))
        try microsoft.write(to: system32.appendingPathComponent("msvcr120.dll"))
        #expect(Dependency.vcRedist2013X64.isPresent(prefix: prefix))
    }
}
