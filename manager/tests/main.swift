import Foundation
import Dispatch

func waitUntil(_ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    try expect(condition(), "timed out waiting for asynchronous callback")
}
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: @autoclosure () throws -> Bool, _ message: String, line: Int = #line) throws {
    if try !condition() { throw TestFailure(description: "line \(line): \(message)") }
}

func readPlist(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! [String: Any]
}

/// Deep property-list equality after a serialization round trip of both sides (swift-corelibs
/// NSDictionary.isEqual is asymmetric between Swift values and decoded NSNumbers).
func plistEqual(_ a: Any, _ b: Any) throws -> Bool {
    func normalized(_ value: Any) throws -> NSDictionary {
        let data = try PropertyListSerialization.data(fromPropertyList: ["v": value], format: .xml, options: 0)
        return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! NSDictionary
    }
    return try normalized(a).isEqual(normalized(b))
}

func writePlist(_ value: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    try data.write(to: url)
}

final class FailOneModeChange: FileManager, @unchecked Sendable {
    var fail = true
    override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        if fail {
            fail = false
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: nil)
        }
        try super.setAttributes(attributes, ofItemAtPath: path)
    }
}

let fm = FileManager.default
let temporary = fm.temporaryDirectory.appendingPathComponent("lhc-preferences-tests-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
// Only this newly-created test directory is ever removed.
defer { try? fm.removeItem(at: temporary) }
var passed = 0

func test(_ name: String, _ body: (URL) throws -> Void) throws {
    let directory = temporary.appendingPathComponent(name, isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    try body(directory)
    passed += 1
    print("PASS: \(name)")
}

do {
    try test("opening-and-registering-never-writes") { directory in
        let url = directory.appendingPathComponent("not-created/org.coolstar.libhooker.plist")
        let store = LHUserDefaults(url: url)
        store.register(defaults: ["tweaksEnabled": true, "webProcessTweaks": true])
        try expect(store.bool(forKey: "tweaksEnabled"), "registered global default")
        try expect(store.bool(forKey: "webProcessTweaks"), "registered web default")
        try expect(store.synchronize(), "no-op synchronize succeeds")
        try expect(!fm.fileExists(atPath: url.deletingLastPathComponent().path), "opening must not create even a directory")
    }

    try test("existing-file-is-not-rewritten-on-open") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["webProcessTweaks": false, "sentinel": "unchanged"], to: url)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let before = try Data(contentsOf: url)
        let beforeAttributes = try fm.attributesOfItem(atPath: url.path)
        let store = LHUserDefaults(url: url)
        store.register(defaults: ["webProcessTweaks": true, "tweaksEnabled": true])
        try expect(!store.bool(forKey: "webProcessTweaks"), "persisted false overrides registration")
        try expect(store.synchronize(), "no-op synchronize")
        let after = try Data(contentsOf: url)
        let afterAttributes = try fm.attributesOfItem(atPath: url.path)
        try expect(before == after, "original bytes preserved")
        try expect(beforeAttributes[.modificationDate] as? Date == afterAttributes[.modificationDate] as? Date, "mtime preserved")
        try expect((afterAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "no chmod before an edit")
    }

    try test("first-edit-is-atomic-0644-and-excludes-registration") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let store = LHUserDefaults(url: url)
        store.register(defaults: ["tweaksEnabled": true, "webProcessTweaks": true])
        store.set(false, forKey: "tweaksEnabled")
        try expect(store.synchronize(), "first save")
        let result = try readPlist(url)
        let attributes = try fm.attributesOfItem(atPath: url.path)
        try expect(result["tweaksEnabled"] as? Bool == false, "global gate saved")
        try expect(result["webProcessTweaks"] == nil, "registration must never be persisted incidentally")
        try expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644, "engine-readable mode 0644")
        try expect(try fm.contentsOfDirectory(atPath: directory.path).filter { !$0.hasSuffix(".lock") } == ["prefs.plist"], "no temporary file left")
        let reopened = LHUserDefaults(url: url)
        try expect(!reopened.bool(forKey: "tweaksEnabled"), "round-trip false")
    }

    try test("save-preserves-latest-unrelated-keys-and-deletions") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["external": 1, "tweakconfigs": ["default": ["enableTweaks": false]]], to: url)
        let store = LHUserDefaults(url: url)
        try writePlist(["external": 2, "newExternalKey": "keep", "tweakconfigs": ["default": ["enableTweaks": false]]], to: url)
        store.set(true, forKey: "webProcessTweaks")
        store.set(nil, forKey: "tweakconfigs")
        try expect(store.synchronize(), "save after independent writer")
        let result = try readPlist(url)
        try expect(result["external"] as? Int == 2 && result["newExternalKey"] as? String == "keep", "latest other keys preserved")
        try expect(result["tweakconfigs"] == nil, "explicit deletion persisted")
    }

    try test("bad-plist-is-ignored-like-the-engine-and-never-clobbered") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let broken = Data("not a plist".utf8)
        try broken.write(to: url)
        let store = LHUserDefaults(url: url)
        try expect(store.lastError == nil && store.problem?.kind == .invalidPlist && !store.canWrite,
                   "unparsable file reads as empty with a problem, like the engine")
        store.register(defaults: ["tweaksEnabled": true])
        store.set(false, forKey: "tweaksEnabled")
        try expect(!store.synchronize(), "ordinary edit refused")
        try expect(store.lastError != nil && store.bool(forKey: "tweaksEnabled"), "failed edit reverted")
        try expect(try Data(contentsOf: url) == broken, "bad file not replaced")
        store.backUpBeforeSaving()
        store.replaceWholeFile(with: [:])
        try expect(store.synchronize() && store.problem == nil && (try readPlist(url)).isEmpty, "reset replaces it")
        let backups = LHConfigMigration.backups(of: url)
        try expect(backups.count == 1 && (try Data(contentsOf: backups[0])) == broken, "the broken bytes were backed up first")
    }

    try test("non-dictionary-plist-is-ignored-like-the-engine") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["array", "instead of dictionary"], to: url)
        let before = try Data(contentsOf: url)
        let store = LHUserDefaults(url: url)
        try expect(store.lastError == nil && store.problem?.kind == .invalidPlist, "top-level array is an ignored file")
        store.set(true, forKey: "tweaksEnabled")
        try expect(!store.synchronize() && store.lastError != nil, "ordinary edit refused")
        try expect(try Data(contentsOf: url) == before, "non-dictionary file preserved")
        store.replaceWholeFile(with: ["configurationMode": 1])
        try expect(store.synchronize() && store.mode == .allow, "restore replaces it")
    }

    try test("serialization-failure-keeps-the-old-file") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["sentinel": "old"], to: url)
        let before = try Data(contentsOf: url)
        let store = LHUserDefaults(url: url)
        store.set(URL(fileURLWithPath: "/not-a-property-list-value"), forKey: "bad")
        try expect(!store.synchronize() && store.lastError != nil, "invalid property list value rejected")
        try expect(try Data(contentsOf: url) == before, "failed serialization preserves old bytes")
    }

    try test("atomic-mode-failure-preserves-old-bytes-and-reverts-edit") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["tweaksEnabled": true], to: url)
        let before = try Data(contentsOf: url)
        let manager = FailOneModeChange()
        let store = LHUserDefaults(urlProvider: { url }, fileManager: manager)
        store.set(false, forKey: "tweaksEnabled")
        try expect(!store.synchronize() && store.lastError != nil, "chmod failure surfaced")
        try expect(store.bool(forKey: "tweaksEnabled"), "UI can read the old value after failure")
        try expect(try Data(contentsOf: url) == before, "failure before rename preserves old bytes")
        try expect(try fm.contentsOfDirectory(atPath: directory.path).filter { !$0.hasSuffix(".lock") } == ["prefs.plist"], "failed temporary file removed")
        store.set(false, forKey: "tweaksEnabled")
        try expect(store.synchronize() && store.lastError == nil, "retry succeeds and clears error")
    }

    try test("current-preference-location-is-resolved-at-save") { directory in
        let first = directory.appendingPathComponent("first.plist")
        let second = directory.appendingPathComponent("second.plist")
        try writePlist(["root": "first"], to: first)
        try writePlist(["root": "second"], to: second)
        let original = try Data(contentsOf: first)
        var current = first
        let store = LHUserDefaults(urlProvider: { current })
        current = second
        store.set(false, forKey: "webProcessTweaks")
        try expect(store.synchronize(), "write through current resolver")
        try expect(try Data(contentsOf: first) == original, "old bootstrap left intact")
        let result = try readPlist(second)
        try expect(result["root"] as? String == "second", "new root's unrelated keys kept")
        try expect(result["webProcessTweaks"] as? Bool == false, "new root received edit")
    }

    try test("whole-record-precedence-and-built-in-fallback") { _ in
        let path = "/usr/sbin/exampled"
        let configs: [String: Any] = [
            "default": ["enableTweaks": false, "customConfig": true],
            "paths": [path: ["customConfig": false]],
            "bundles": ["example.app": [:] as [String: Any]]
        ]
        let bundle = LHProcessConfiguration.record(in: configs, bundle: "example.app", path: path)!
        try expect(bundle.isEmpty, "even empty bundle record wins as a whole")
        try expect((bundle["enableTweaks"] as? Bool ?? true), "missing field uses built-in true, not default false")
        let executable = LHProcessConfiguration.record(in: configs, bundle: "missing.bundle", path: path)!
        try expect(executable["customConfig"] as? Bool == false, "nonmatching bundle falls through to path")
        try expect(executable["enableTweaks"] == nil, "path fields not merged with default")
        let fallback = LHProcessConfiguration.record(in: configs, bundle: "missing.bundle", path: "/missing")!
        try expect(fallback["enableTweaks"] as? Bool == false, "default record fallback")
        try expect(LHProcessConfiguration.record(in: [:], bundle: "", path: "") == nil, "no record means built-ins")
    }

    try test("logical-path-normalization-and-inheritance-deletion") { _ in
        try expect(LHPaths.preferences == "/var/mobile/Library/Preferences/org.coolstar.libhooker.plist", "fixed domain independent of app identity")
        try expect(LHPaths.normalizeRootFSPath("/rootfs/System/Library/../Library/test") == "/System/Library/test", "system rootfs prefix normalized")
        try expect(LHPaths.normalizeRootFSPath("/usr/sbin/exampled") == "/usr/sbin/exampled", "bootstrap API logical result unchanged")
        try expect(LHPaths.normalizeRootFSPath("/rootfs-other/test") == "/rootfs-other/test", "prefix boundary respected")
        try expect(LHPaths.normalizeRootFSPath("/rootfs") == "/", "root normalized")
        try expect(LHPaths.normalizeRootFSPath("/private/var/containers/Bundle/x") == "/private/var/containers/Bundle/x", "private prefix kept to match engine")
        var configs = LHProcessConfiguration.setting(["enableTweaks": false], in: [:], bundle: "", path: "/rootfs/usr/sbin/exampled")
        let paths = configs["paths"] as! [String: Any]
        try expect(paths["/usr/sbin/exampled"] != nil && paths["/rootfs/usr/sbin/exampled"] == nil, "only logical key persisted")
        configs["default"] = ["customConfig": false]
        configs = LHProcessConfiguration.setting(nil, in: configs, bundle: "", path: "/usr/sbin/exampled")
        let inherited = LHProcessConfiguration.record(in: configs, bundle: "", path: "/usr/sbin/exampled")!
        try expect(inherited["customConfig"] as? Bool == false, "removing path record restores inheritance")
        configs = LHProcessConfiguration.setting([:], in: configs, bundle: "example.app", path: "/usr/sbin/exampled")
        configs = LHProcessConfiguration.setting(nil, in: configs, bundle: "example.app", path: "/usr/sbin/exampled")
        try expect((configs["bundles"] as! [String: Any])["example.app"] == nil, "bundle override removed")
        try expect(configs["default"] != nil, "inherit action preserves default")
    }

    try test("exact-dylib-keys-and-allow-deny-round-trip") { directory in
        for valid in ["Tweak.dylib", "A.B.dylib", "Case Sensitive.dylib"] {
            try expect(LHProcessConfiguration.isTweakFilename(valid), "exact filename accepted: \(valid)")
        }
        for invalid in [".dylib", "Tweak.plist", "Tweak.dylib.bak", "/usr/lib/Tweak.dylib", "folder/Tweak.dylib"] {
            try expect(!LHProcessConfiguration.isTweakFilename(invalid), "non-filename rejected: \(invalid)")
        }
        let url = directory.appendingPathComponent("prefs.plist")
        let store = LHUserDefaults(url: url)
        for mode in [0, 1] {
            let record: [String: Any] = ["enableTweaks": true, "customConfig": true, "allowDeny": mode,
                                         "tweakConfigs": ["A.B.dylib": true, "Uninstalled.dylib": false]]
            store.set(LHProcessConfiguration.setting(record, in: [:], bundle: "example.app", path: ""), forKey: "tweakconfigs")
            try expect(store.synchronize(), "save mode \(mode)")
            let configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
            let result = LHProcessConfiguration.record(in: configs, bundle: "example.app", path: "")!
            try expect(result["allowDeny"] as? Int == mode, "mode not reversed")
            let tweaks = result["tweakConfigs"] as! [String: Bool]
            try expect(tweaks["A.B.dylib"] == true && tweaks["Uninstalled.dylib"] == false && tweaks["A"] == nil, "full and orphan filename keys preserved")
        }
    }

    try test("deferred-read-coalesces-and-never-writes") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["tweaksEnabled": false], to: url)
        let before = try Data(contentsOf: url)
        var resolutions = 0
        let queue = DispatchQueue(label: "test.deferred")
        let store = LHUserDefaults(urlProvider: { resolutions += 1; return url },
                                   loadImmediately: false, reloadQueue: queue)
        store.register(defaults: ["tweaksEnabled": true])
        try expect(resolutions == 0 && !store.hasLoaded, "init and registration perform no read")
        queue.suspend()
        var resumed = false
        defer { if !resumed { queue.resume() } }
        var callbacks = 0
        var successful = true
        for _ in 0..<3 {
            store.reloadAsync { success in
                successful = successful && success && Thread.isMainThread
                callbacks += 1
            }
        }
        try expect(store.isReloading && callbacks == 0 && resolutions == 1, "one background read, no blocking caller")
        queue.resume(); resumed = true
        try waitUntil { callbacks == 3 }
        try expect(successful && store.hasLoaded && !store.isReloading, "all callbacks on main after completion")
        try expect(!store.bool(forKey: "tweaksEnabled"), "persisted false replaces placeholder default")
        try expect(try Data(contentsOf: url) == before, "async opening preserves bytes")
    }

    try test("late-async-read-never-overwrites-new-save") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["tweaksEnabled": false], to: url)
        let queue = DispatchQueue(label: "test.stale-read")
        let store = LHUserDefaults(urlProvider: { url }, reloadQueue: queue)
        var finished = false
        store.reloadAsync { _ in finished = true }
        queue.sync {} // Snapshot captured, but its main-queue publication has not run.
        store.set(true, forKey: "tweaksEnabled")
        try expect(store.synchronize(), "new edit saved before old result publication")
        try waitUntil { finished }
        try expect(store.bool(forKey: "tweaksEnabled"), "old result discarded by generation")
        try expect(try readPlist(url)["tweaksEnabled"] as? Bool == true, "disk still holds new edit")
    }

    try test("async-refresh-failure-keeps-snapshot-and-retries") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["tweaksEnabled": false], to: url)
        let store = LHUserDefaults(url: url)
        // An unreadable file is a real read failure (a broken plist is an ignored file, read as empty).
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        var result: Bool?
        if geteuid() != 0 {
            store.reloadAsync { result = $0 }
            try waitUntil { result != nil }
            try expect(result == false && store.lastError != nil && !store.bool(forKey: "tweaksEnabled"),
                       "failed refresh retains last good values and exposes error")
        }
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try writePlist(["tweaksEnabled": true], to: url)
        result = nil
        store.reloadAsync { result = $0 }
        try waitUntil { result != nil }
        try expect(result == true && store.lastError == nil && store.bool(forKey: "tweaksEnabled"),
                   "later foreground refresh sees external edits")
    }

    try test("single-process-save-preserves-external-process-edits") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let store = LHUserDefaults(url: url)
        let external: [String: Any] = ["bundles": ["other.app": ["enableTweaks": false]],
                                        "default": ["customConfig": true]]
        try writePlist(["tweakconfigs": external, "external": "keep"], to: url)
        store.setProcessConfiguration(["enableTweaks": true], bundle: "our.app", path: "")
        try expect(store.synchronize(), "single record edit")
        let configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        let bundles = configs["bundles"] as! [String: Any]
        try expect(bundles["other.app"] != nil && bundles["our.app"] != nil && configs["default"] != nil,
                   "merge against latest nested tree, not old UI snapshot")
        store.setProcessConfiguration(nil, bundle: "our.app", path: "")
        try expect(store.synchronize(), "inherit edit")
        let next = store.dictionary(forKey: "tweakconfigs")!["bundles"] as! [String: Any]
        try expect(next["our.app"] == nil && next["other.app"] != nil, "inherit only removes selected process")
    }

    try test("reset-clears-queued-process-edits") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let store = LHUserDefaults(url: url)
        store.setProcessConfiguration(["enableTweaks": false], bundle: "our.app", path: "")
        store.set(nil, forKey: "tweakconfigs")
        try expect(store.synchronize(), "reset succeeds")
        // Nothing to reset in a missing file: no file is written at all.
        let resetFile = fm.fileExists(atPath: url.path) ? try readPlist(url) : [:]
        try expect(store.dictionary(forKey: "tweakconfigs") == nil && resetFile["tweakconfigs"] == nil,
                   "reset publishes empty snapshot without an extra read")
    }

    try test("failed-process-edit-is-discarded") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["external": "keep"], to: url)
        let before = try Data(contentsOf: url)
        let store = LHUserDefaults(urlProvider: { url }, fileManager: FailOneModeChange())
        store.setProcessConfiguration(["enableTweaks": false], bundle: "our.app", path: "")
        try expect(!store.synchronize(), "failed atomic save")
        try expect(try Data(contentsOf: url) == before, "old bytes kept")
        store.set(true, forKey: "tweaksEnabled")
        try expect(store.synchronize(), "later independent edit succeeds")
        try expect((try readPlist(url))["tweakconfigs"] == nil, "failed pending record never leaks into next save")
    }


    try test("extension-records-follow-host-like-the-engine") { _ in
        let host = "com.example.app", widget = "com.example.app.widget"
        let path = "/private/var/containers/Bundle/Application/UUID/App.app/PlugIns/Widget.appex/Widget"
        var configs: [String: Any] = ["default": ["customConfig": true], "bundles": [host: ["enableTweaks": false]]]
        typealias P = LHProcessConfiguration
        try expect(P.effectiveRecord(in: configs, bundle: widget, path: path)?["customConfig"] as? Bool == true,
                   "no extension record uses default, never the host")
        configs = P.setting([P.inheritBundleKey: host, "enableTweaks": true], in: configs, bundle: widget, path: path)
        try expect(P.effectiveRecord(in: configs, bundle: widget, path: path)?["enableTweaks"] as? Bool == false,
                   "follower uses the host's whole record, ignoring its own fields")
        try expect(P.record(in: configs, bundle: widget, path: path)?[P.inheritBundleKey] as? String == host,
                   "record(in:) still returns the stored follower record")
        configs = P.setting(nil, in: configs, bundle: host, path: "")
        configs["paths"] = [path: ["enableTweaks": false]]
        try expect(P.effectiveRecord(in: configs, bundle: widget, path: path)?["customConfig"] as? Bool == true,
                   "missing host falls back to default, not to a path record")
        configs = P.setting([P.inheritBundleKey: "com.example.other"], in: configs, bundle: host, path: "")
        configs = P.setting(["enableTweaks": false], in: configs, bundle: "com.example.other", path: "")
        try expect(P.effectiveRecord(in: configs, bundle: widget, path: path)?["customConfig"] as? Bool == true,
                   "exactly one hop: a host that itself follows counts as no host record (default)")
        try expect(!P.processEnabled(in: configs, bundle: widget, path: path, allowlist: true),
                   "chained follow is blocked in allowlist mode")
        for invalid: Any in [widget, "", true, 1] {
            configs = P.setting([P.inheritBundleKey: invalid, "enableTweaks": false], in: configs, bundle: widget, path: path)
            try expect(P.inheritedHost(of: P.ownRecord(in: configs, bundle: widget), bundle: widget) == nil,
                       "self, empty and non-string redirects are ordinary records")
            try expect(P.effectiveRecord(in: configs, bundle: widget, path: path)?["enableTweaks"] as? Bool == false,
                       "ordinary record selected")
        }
    }


    try test("strict-types-match-the-engine") { directory in
        let url = directory.appendingPathComponent("types.plist")
        try writePlist(["t": true, "f": false, "zero": 0, "one": 1, "real": 1.0, "big": 4_294_967_296, "neg": -1, "s": "1"], to: url)
        let v = try readPlist(url)
        try expect(LHStrict.bool(v["t"]) == true && LHStrict.bool(v["f"]) == false, "plist booleans")
        try expect(LHStrict.bool(v["zero"]) == nil && LHStrict.bool(v["one"]) == nil && LHStrict.bool(v["s"]) == nil,
                   "integers and strings are not booleans")
        try expect(LHStrict.int(v["zero"]) == 0 && LHStrict.int(v["one"]) == 1 && LHStrict.int(v["neg"]) == -1, "integers")
        try expect(LHStrict.int(v["f"]) == nil && LHStrict.int(v["t"]) == nil, "<false/> is not allowDeny 0")
        try expect(LHStrict.int(v["real"]) == nil && LHStrict.int(v["big"]) == nil && LHStrict.int(v["s"]) == nil,
                   "floats, out-of-Int32 and strings are not integers")
        try expect(LHStrict.bool(true) == true && LHStrict.int(0) == 0 && LHStrict.int(false) == nil, "Swift values")
        for (value, mode) in [(1, LHConfigMode.allow), (0, .deny), (2, .deny)] as [(Any, LHConfigMode)] {
            try expect(LHConfigMode.current(in: [LHConfigMode.key: value]) == mode, "mode \(value)")
        }
        try writePlist([LHConfigMode.key: true, "tweaksEnabled": 1], to: url)
        let store = LHUserDefaults(url: url)
        store.register(defaults: ["tweaksEnabled": true])
        try expect(store.mode == .deny, "boolean configurationMode is the denylist")
        try expect(store.bool(forKey: "tweaksEnabled"), "malformed global falls back to the default like the engine")
        try writePlist([LHConfigMode.key: 1.0], to: url)
        try expect(LHUserDefaults(url: url).mode == .deny, "float configurationMode is the denylist")
    }

    try test("effect-normalizes-disabled-leftovers") { _ in
        typealias P = LHProcessConfiguration
        let leftover: [String: Any] = ["enableTweaks": false, "customConfig": true, "allowDeny": 0, "tweakConfigs": ["A.dylib": true]]
        try expect(P.effect(of: leftover) == P.effect(of: ["enableTweaks": false]), "disabled record has no other effect")
        try expect(!P.differsFromInherited(leftover, bundle: "a.app", path: "", configs: ["default": ["enableTweaks": false]], allowlist: false),
                   "a disabled leftover equal to a disabled default is dropped")
        try expect(!P.differsFromInherited(leftover, bundle: "a.app", path: "", configs: ["default": ["enableTweaks": true]], allowlist: true),
                   "allowlist: a disabled record equals not being allowed, whatever default says")
        try expect(P.differsFromInherited(["enableTweaks": true], bundle: "a.app", path: "", configs: ["default": ["enableTweaks": false]], allowlist: true),
                   "allowlist: an enabled record is kept")
        try expect(P.effect(of: ["allowDeny": false, "customConfig": true]).allowList == false, "<false/> allowDeny is Deny, as in the engine")
        try expect(P.effect(of: ["customConfig": 1]).custom == false, "integer customConfig is ignored")
    }

    try test("allowlist-selection-ignores-default") { _ in
        typealias P = LHProcessConfiguration
        let configs: [String: Any] = ["default": ["enableTweaks": true],
                                      "bundles": ["com.apple.springboard": ["enableTweaks": true],
                                                  "x.app.widget": [P.inheritBundleKey: "x.app"],
                                                  "y.app.widget": [P.inheritBundleKey: "com.apple.springboard"]],
                                      "paths": ["/usr/libexec/d": ["enableTweaks": true]]]
        try expect(!P.processEnabled(in: configs, bundle: "other.app", path: "/x", allowlist: true), "unlisted blocked even if default allows")
        try expect(P.processEnabled(in: configs, bundle: "other.app", path: "/x", allowlist: false), "denylist uses default")
        try expect(P.processEnabled(in: configs, bundle: "com.apple.springboard", path: "", allowlist: true), "listed allowed")
        try expect(P.processEnabled(in: configs, bundle: "", path: "/usr/libexec/d", allowlist: true), "listed daemon path allowed")
        try expect(!P.processEnabled(in: configs, bundle: "x.app.widget", path: "", allowlist: true), "follower of an unlisted host blocked")
        try expect(P.processEnabled(in: configs, bundle: "y.app.widget", path: "", allowlist: true), "follower of an allowed host allowed")
    }

    try test("ordered-root-and-process-edits-and-size-limit") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["tweaksEnabled": true, "tweakconfigs": ["bundles": ["deny.app": ["enableTweaks": false]]]], to: url)
        let store = LHUserDefaults(url: url)
        store.update(LHConfigMigration.switching(to: .allow, seed: .keep))
        store.setProcessConfiguration(["enableTweaks": true], bundle: "com.apple.springboard", path: "")
        try expect(store.synchronize(), "switch then edit in one write")
        var root = try readPlist(url)
        let active = root["tweakconfigs"] as! [String: Any]
        let stash = root[LHConfigMode.stashKey] as! [String: Any]
        try expect(LHConfigMode.current(in: root) == .allow, "mode saved")
        try expect((active["bundles"] as? [String: Any])?["com.apple.springboard"] != nil, "process edit after switch lands in the active allowlist")
        try expect((stash["bundles"] as? [String: Any])?["deny.app"] != nil && (stash["bundles"] as? [String: Any])?["com.apple.springboard"] == nil,
                   "stash holds the untouched denylist")
        try expect(root["tweaksEnabled"] as? Bool == true, "globals untouched")
        let before = try Data(contentsOf: url)
        store.update { root in var root = root; root["padding"] = Data(count: LHPaths.maxConfigurationBytes); return root }
        try expect(!store.synchronize() && (store.lastError as NSError?)?.code == Int(EFBIG), "oversized write refused")
        try expect(try Data(contentsOf: url) == before, "oversized write keeps the old file")
        root = try readPlist(url)
        try expect(root["padding"] == nil, "nothing leaked")
    }

    try test("switching-twice-restores-both-sets") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let deny: [String: Any] = ["default": ["customConfig": true, "allowDeny": 1, "tweakConfigs": ["A.dylib": true]],
                                   "bundles": ["a.app": ["enableTweaks": false], "b.app": ["customConfig": true, "allowDeny": 0, "tweakConfigs": ["B.dylib": true]],
                                               "b.app.widget": [LHProcessConfiguration.inheritBundleKey: "b.app"]],
                                   "paths": ["/usr/libexec/d": ["enableTweaks": true]]]
        try writePlist(["tweakconfigs": deny, "webProcessTweaks": false], to: url)
        let store = LHUserDefaults(url: url)
        store.update(LHConfigMigration.switching(to: .allow, seed: .convert([LHProcessKey(bundle: "com.apple.Preferences", path: "")])))
        try expect(store.synchronize(), "deny → allow")
        let allow = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect(LHConfigMigration.allowDefaultIntact(allow), "allowlist default is blocked")
        let bundles = allow["bundles"] as! [String: Any]
        try expect(bundles["a.app"] == nil, "disabled record dropped: equals blocked")
        try expect(try plistEqual(bundles["b.app"]!, (deny["bundles"] as! [String: Any])["b.app"]!),
                   "records keep selecting the same record, custom list included")
        try expect(bundles["b.app.widget"] != nil && bundles["com.apple.Preferences"] != nil, "followers and seeds allowed")
        try expect((allow["paths"] as! [String: Any])["/usr/libexec/d"] != nil, "path records converted")
        store.update(LHConfigMigration.switching(to: .deny, seed: .keep))
        try expect(store.synchronize(), "allow → deny")
        store.update(LHConfigMigration.switching(to: .allow, seed: .keep))
        try expect(store.synchronize(), "deny → allow (restore)")
        store.update(LHConfigMigration.switching(to: .deny, seed: .keep))
        try expect(store.synchronize(), "allow → deny again")
        let root = try readPlist(url)
        try expect(try plistEqual(root["tweakconfigs"]!, deny), "denylist identical after two round trips")
        try expect(try plistEqual(root[LHConfigMode.stashKey]!, allow), "allowlist identical in the stash")
        try expect(root["webProcessTweaks"] as? Bool == false && LHConfigMode.current(in: root) == .deny, "globals and mode")
        store.update(LHConfigMigration.switching(to: .deny, seed: .keep))
        try expect(store.synchronize() && (try plistEqual(try readPlist(url), root)), "switching to the current mode is a no-op")
    }

    try test("allow-default-always-blocked-and-repair") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist([LHConfigMode.key: 0, LHConfigMode.stashKey: ["default": ["enableTweaks": true], "bundles": ["x.app": [:] as [String: Any]]]], to: url)
        let store = LHUserDefaults(url: url)
        store.update(LHConfigMigration.switching(to: .allow, seed: .keep))
        try expect(store.synchronize(), "restore a tampered allowlist")
        var active = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect(LHConfigMigration.allowDefaultIntact(active) && (active["bundles"] as? [String: Any])?["x.app"] != nil, "default enforced, records kept")
        let fresh = LHConfigMigration.switching(to: .allow, seed: .fresh([]))([:])
        try expect(LHConfigMigration.allowDefaultIntact(fresh["tweakconfigs"] as! [String: Any]), "empty allowlist blocks everything")
        store.setProcessConfiguration(["enableTweaks": true], bundle: "", path: "")   // e.g. an old Configurator
        try expect(store.synchronize(), "tamper")
        active = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect(!LHConfigMigration.allowDefaultIntact(active), "tamper detected")
        store.update(LHConfigMigration.repairingAllowDefault())
        try expect(store.synchronize() && LHConfigMigration.allowDefaultIntact(try readPlist(url)["tweakconfigs"] as! [String: Any]), "repaired")
        try expect(LHConfigMigration.allowedCount(active) == 1, "allowed count")
    }

    try test("backups-keep-three-and-restore") { directory in
        let url = directory.appendingPathComponent("org.coolstar.libhooker.plist")
        try expect(try LHConfigMigration.backup(url) == nil, "nothing to back up")
        for index in 0..<5 {
            try writePlist(["generation": index], to: url)
            try LHConfigMigration.backup(url, now: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
        }
        let backups = LHConfigMigration.backups(of: url)
        try expect(backups.count == 3, "only the newest three kept")
        try expect(try LHConfigMigration.readBackup(backups[0])["generation"] as? Int == 4, "newest first")
        let store = LHUserDefaults(url: url)
        try writePlist(["generation": 9], to: url)
        let tree = try LHConfigMigration.readBackup(backups[2])
        store.update { _ in tree }
        try expect(store.synchronize() && (try readPlist(url))["generation"] as? Int == 2, "restore replaces the whole tree atomically")
    }

    try test("effect-matches-engine-tweak-list-validation") { _ in
        typealias P = LHProcessConfiguration
        let unrestricted = P.effect(of: nil)
        try expect(P.effect(of: ["customConfig": true, "tweakConfigs": ["A.dylib": true, "bad": true]]) == unrestricted,
                   "one invalid entry voids the whole list")
        try expect(P.effect(of: ["customConfig": true, "tweakConfigs": ["A.dylib": 1]]) == unrestricted, "non-boolean value voids the list")
        try expect(P.effect(of: ["customConfig": true, "tweakConfigs": "x"]) == unrestricted, "malformed list is no restriction")
        try expect(P.effect(of: ["customConfig": true, "allowDeny": 1, "tweakConfigs": ["A.dylib": false]]) == unrestricted,
                   "deny list selecting nothing loads everything")
        try expect(P.effect(of: ["customConfig": true, "allowDeny": 0, "tweakConfigs": [String: Any]()]) != unrestricted,
                   "empty allow list loads nothing")
        try expect(P.hasIgnoredTweakList(["customConfig": true, "tweakConfigs": ["bad": true]]), "ignored list detected")
        // A malformed inherited list must not let differsFromInherited drop a real restriction.
        let configs: [String: Any] = ["default": ["customConfig": true, "allowDeny": 0, "tweakConfigs": ["A.dylib": true, "x": true]]]
        try expect(P.differsFromInherited(["customConfig": true, "allowDeny": 0, "tweakConfigs": ["A.dylib": true]],
                                          bundle: "com.example.app", path: "", configs: configs, allowlist: false),
                   "a valid list differs from an ignored inherited one")
    }

    try test("remove-from-allowlist-covers-path-records") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let exe = "/Applications/Example.app/Example"
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["com.example.app": ["enableTweaks": true]], "paths": [exe: ["enableTweaks": true]]]], to: url)
        let store = LHUserDefaults(url: url)
        store.removeFromAllowlist(bundle: "com.example.app", path: exe)
        try expect(store.synchronize(), "saved")
        var configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect(!LHProcessConfiguration.processEnabled(in: configs, bundle: "com.example.app", path: exe, allowlist: true),
                   "an enabled path record is covered by a blocking bundle record")
        try expect((configs["paths"] as? [String: Any])?[exe] != nil, "path record itself is kept")
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["com.example.app": ["enableTweaks": true]]]], to: url)
        let plain = LHUserDefaults(url: url)
        plain.removeFromAllowlist(bundle: "com.example.app", path: exe)
        try expect(plain.synchronize(), "saved")
        configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect((configs["bundles"] as? [String: Any])?["com.example.app"] == nil, "without a path record the entry is removed")
        // Same as CocoaReborn: other fields survive a remove (re-adding restores the custom tweak list).
        let custom: [String: Any] = ["enableTweaks": true, "customConfig": true, "allowDeny": 0, "tweakConfigs": ["A.dylib": true]]
        configs = LHProcessConfiguration.removingFromAllowlist(["default": ["enableTweaks": false], "bundles": ["com.example.app": custom]],
                                                               bundle: "com.example.app", path: exe)
        let kept = (configs["bundles"] as? [String: Any])?["com.example.app"] as? [String: Any]
        try expect(LHStrict.bool(kept?["enableTweaks"]) == false && LHStrict.bool(kept?["customConfig"]) == true &&
                   kept?["tweakConfigs"] != nil && kept?.count == 4, "a record with other fields is kept as enableTweaks: false")
        try expect(!LHProcessConfiguration.processEnabled(in: configs, bundle: "com.example.app", path: exe, allowlist: true), "and blocks")
        configs = LHProcessConfiguration.removingFromAllowlist(["default": ["enableTweaks": false],
            "bundles": ["com.example.app.widget": LHProcessConfiguration.followRecord(host: "com.example.app")]],
            bundle: "com.example.app.widget", path: "")
        try expect((configs["bundles"] as? [String: Any])?["com.example.app.widget"] == nil, "a follower is removed entirely")
    }

    try test("allowed-count-uses-engine-selection") { _ in
        let configs: [String: Any] = ["default": ["enableTweaks": false], "bundles": [
            "com.example.app": ["enableTweaks": true],
            "com.example.app.widget": ["inheritBundle": "com.example.app"],
            "com.example.other.widget": ["inheritBundle": "com.example.other"],
            "com.example.off": ["enableTweaks": false]]]
        try expect(LHConfigMigration.allowedCount(configs) == 2, "followers of unlisted hosts and disabled records are not counted")
    }


    try test("engine-ignored-files-read-as-empty-and-need-a-replacement") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let real = directory.appendingPathComponent("real.plist")
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false]]], to: real)
        try fm.createSymbolicLink(at: url, withDestinationURL: real)
        let store = LHUserDefaults(url: url)
        try expect(store.lastError == nil && store.mode == .deny, "a symlinked file reads as no configuration, like the engine")
        try expect(store.problem == LHPreferencesProblem(kind: .symbolicLink, targetReadable: true), "problem reported")
        try expect(!store.canWrite, "no ordinary writes")
        store.set(false, forKey: "tweaksEnabled")
        try expect(!store.synchronize(), "ordinary edit refused")
        try expect(try fm.destinationOfSymbolicLink(atPath: url.path) == real.path, "link untouched")
        let backup = try LHConfigMigration.backup(url)
        try expect(backup != nil && (try readPlist(backup!))["configurationMode"] as? Int == 1, "symlink backed up as a copy of its target")
        store.replaceWholeFile(with: nil)
        try expect(store.synchronize() && store.problem == nil, "replaced with a regular copy")
        try expect((try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil, "now a regular file")
        try expect(LHConfigMode.current(in: try readPlist(url)) == .allow && store.mode == .allow, "content kept")

        let big = directory.appendingPathComponent("big.plist")
        try Data(count: LHPaths.maxConfigurationBytes + 1).write(to: big)
        let oversized = LHUserDefaults(url: big)
        try expect(oversized.lastError == nil && oversized.problem?.kind == .tooLarge, "oversized file is ignored, like the engine")
        oversized.replaceWholeFile(with: [:])
        try expect(oversized.synchronize() && (try readPlist(big)).isEmpty, "reset replaces it")
    }

    try test("backups-are-unique-within-a-second-and-restore-keeps-the-chosen-one") { directory in
        let url = directory.appendingPathComponent("org.coolstar.libhooker.plist")
        let second = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<3 {
            try writePlist(["generation": index], to: url)
            try LHConfigMigration.backup(url, now: second)
        }
        var backups = LHConfigMigration.backups(of: url)
        try expect(backups.count == 3, "same-second backups do not overwrite each other")
        try expect(try LHConfigMigration.readBackup(backups[0])["generation"] as? Int == 2, "newest first within a second")
        try expect(LHConfigMigration.backupStamp(backups[0]) == ("20231114-221320", 2), "stamp and sequence")
        // Restore the oldest: back up first without pruning, restore, then prune around the chosen one.
        let chosen = backups[2]
        let tree = try LHConfigMigration.readBackup(chosen)
        try LHConfigMigration.backup(url, now: second.addingTimeInterval(60), prune: false)
        let store = LHUserDefaults(url: url)
        store.replaceWholeFile(with: tree)
        try expect(store.synchronize() && (try readPlist(url))["generation"] as? Int == 0, "restored")
        LHConfigMigration.pruneBackups(of: url, protecting: chosen)
        backups = LHConfigMigration.backups(of: url)
        try expect(backups.count == 3 && backups.contains(chosen), "pruned to three, the chosen backup kept")
        try expect(try LHConfigMigration.readBackup(backups[0])["generation"] as? Int == 2, "the pre-restore backup is newest")
    }

    try test("reset-uses-the-latest-mode-and-keeps-recommended") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["configurationMode": 0, "tweakconfigs": ["bundles": ["a.app": ["enableTweaks": false]]]], to: url)
        let store = LHUserDefaults(url: url)
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["a.app": ["enableTweaks": true]]], LHConfigMode.stashKey: ["x": 1]], to: url)
        store.update(LHConfigMigration.resettingActive())
        try expect(store.synchronize(), "reset")
        let root = try readPlist(url)
        let configs = root["tweakconfigs"] as! [String: Any]
        try expect(LHConfigMigration.allowDefaultIntact(configs), "the other app switched to allowlist: blocked default kept")
        for key in LHConfigMigration.recommended {
            try expect(LHProcessConfiguration.processEnabled(in: configs, bundle: key.bundle, path: key.path, allowlist: true),
                       "\(key.bundle) stays allowed")
        }
        try expect((configs["bundles"] as? [String: Any])?["a.app"] == nil && root[LHConfigMode.stashKey] != nil, "records reset, stash kept")
        try writePlist(["configurationMode": 0, "tweakconfigs": ["bundles": ["a.app": ["enableTweaks": false]]]], to: url)
        store.update(LHConfigMigration.resettingActive())
        try expect(store.synchronize() && (try readPlist(url))["tweakconfigs"] == nil, "denylist reset")
    }

    try test("bulk-edits-use-the-latest-file-and-engine-rules") { directory in
        typealias P = LHProcessConfiguration
        let url = directory.appendingPathComponent("prefs.plist")
        let keys = ["a.app", "b.app", "com.apple.springboard", "com.apple.Preferences", "w.app.widget"]
            .map { LHProcessKey(bundle: $0, path: "") }
        try writePlist(["tweakconfigs": ["default": ["enableTweaks": false]]], to: url)
        let store = LHUserDefaults(url: url)
        // Written by the other app after this store read the file.
        try writePlist(["tweakconfigs": ["default": ["enableTweaks": false], "bundles": [
            "a.app": ["enableTweaks": true, "customConfig": true, "allowDeny": 0, "tweakConfigs": ["A.dylib": true]],
            "w.app.widget": P.followRecord(host: "w.app")]]], to: url)
        store.updateActiveConfigs(in: .deny, LHConfigMigration.bulk(.enable, keys, mode: .deny))
        try expect(store.synchronize(), "enable all")
        var configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        var bundles = configs["bundles"] as! [String: Any]
        try expect(LHStrict.bool((bundles["a.app"] as? [String: Any])?["customConfig"]) == true, "already enabled record untouched")
        try expect(P.processEnabled(in: configs, bundle: "b.app", path: "", allowlist: false), "default off: an explicit record enables")
        try expect(P.inheritedHost(of: bundles["w.app.widget"] as? [String: Any], bundle: "w.app.widget") == "w.app", "followers left alone")
        store.updateActiveConfigs(in: .deny, LHConfigMigration.bulk(.disable, keys, mode: .deny))
        try expect(store.synchronize(), "disable all")
        configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        bundles = configs["bundles"] as? [String: Any] ?? [:]
        try expect(bundles["b.app"] == nil, "disabling to what default already does stores no record")
        try expect(!P.processEnabled(in: configs, bundle: "a.app", path: "", allowlist: false), "a.app disabled")
        try expect(P.processEnabled(in: configs, bundle: "com.apple.springboard", path: "", allowlist: false) &&
                   P.processEnabled(in: configs, bundle: "com.apple.Preferences", path: "", allowlist: false), "protected stay enabled")

        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false], "bundles": [
            "com.apple.springboard": ["enableTweaks": true], "a.app": ["enableTweaks": true]]]], to: url)
        let allow = LHUserDefaults(url: url)
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false], "bundles": [
            "com.apple.springboard": ["enableTweaks": true], "c.app": ["enableTweaks": true]]]], to: url)
        allow.updateActiveConfigs(in: .allow, LHConfigMigration.bulk(.remove, keys + [LHProcessKey(bundle: "c.app", path: "")], mode: .allow))
        try expect(allow.synchronize(), "remove all")
        configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        bundles = configs["bundles"] as? [String: Any] ?? [:]
        try expect(bundles["c.app"] == nil && bundles["com.apple.springboard"] != nil, "latest entries removed, SpringBoard protected")
        allow.updateActiveConfigs(in: .deny, LHConfigMigration.bulk(.enable, keys, mode: .deny))
        let before = try Data(contentsOf: url)
        try expect(allow.synchronize(), "a denylist edit against an allowlist file")
        try expect(try plistEqual(try readPlist(url), try PropertyListSerialization.propertyList(from: before, options: [], format: nil)),
                   "edits for the other mode are skipped")
    }

    try test("page-edits-and-removal-decide-against-the-latest-file") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        let exe = "/Applications/Example.app/Example"
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["com.example.app": ["enableTweaks": true]]]], to: url)
        let store = LHUserDefaults(url: url)
        // The other app added an enabled path record after this store read the file.
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["com.example.app": ["enableTweaks": true]], "paths": [exe: ["enableTweaks": true]]]], to: url)
        store.removeFromAllowlist(bundle: "com.example.app", path: exe)
        try expect(store.synchronize(), "removed")
        let configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
        try expect(!LHProcessConfiguration.processEnabled(in: configs, bundle: "com.example.app", path: exe, allowlist: true),
                   "the new path record is covered, so it really stops loading")
        store.setNormalizedProcessConfiguration(["enableTweaks": true], bundle: "other.app", path: "", mode: .deny)
        try expect(store.synchronize() && ((try readPlist(url))["tweakconfigs"] as! [String: Any])["bundles"].map { ($0 as! [String: Any])["other.app"] == nil } == true,
                   "a page edit for the other mode is skipped")
    }

    try test("turning-on-custom-selection-keeps-the-record") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        for (mode, file) in [(LHConfigMode.deny, ["configurationMode": 0, "tweakconfigs": ["default": ["enableTweaks": true]]] as [String: Any]),
                             (LHConfigMode.allow, ["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
                                                   "bundles": ["a.app": ["enableTweaks": true]]]] as [String: Any])] {
            try writePlist(file, to: url)
            let store = LHUserDefaults(url: url)
            store.setNormalizedProcessConfiguration(["enableTweaks": true, "customConfig": true, "allowDeny": 1,
                                                     "tweakConfigs": ["A.dylib": false]], bundle: "a.app", path: "", mode: mode)
            try expect(store.synchronize(), "saved")
            let configs = try readPlist(url)["tweakconfigs"] as! [String: Any]
            let record = (configs["bundles"] as? [String: Any])?["a.app"] as? [String: Any]
            try expect(LHStrict.bool(record?["customConfig"]) == true, "custom selection with nothing chosen yet stays on (\(mode))")
        }
    }

    try test("bulk-allow-leaves-followers-to-their-host") { _ in
        let configs: [String: Any] = ["default": ["enableTweaks": false], "bundles": [
            "h.app.widget": LHProcessConfiguration.followRecord(host: "h.app")]]
        let result = LHConfigMigration.bulk(.allow, [LHProcessKey(bundle: "h.app.widget", path: "")], mode: .allow)(configs)
        try expect(try plistEqual(result, configs), "the follow link is kept")
    }

    try test("backup-names-need-a-real-stamp") { directory in
        let url = directory.appendingPathComponent("org.coolstar.libhooker.plist")
        for suffix in ["whatever-123456", "20231114x221320", "2023111-4221320", "20231114-22132a", "20231114-221320-1x"] {
            try Data().write(to: directory.appendingPathComponent(url.lastPathComponent + ".bak-" + suffix))
        }
        try writePlist(["generation": 1], to: url)
        for _ in 0..<4 { try LHConfigMigration.backup(url, now: Date(timeIntervalSince1970: 1_700_000_000)) }
        try expect(LHConfigMigration.backups(of: url).count == 3, "only stamped backups are listed and pruned")
        try expect(fm.fileExists(atPath: url.path + ".bak-whatever-123456"), "unrelated files are never pruned")
    }

    try test("backup-is-taken-under-the-lock-from-the-latest-file") { directory in
        let url = directory.appendingPathComponent("org.coolstar.libhooker.plist")
        try writePlist(["generation": 0], to: url)
        for index in 0..<3 { try LHConfigMigration.backup(url, now: Date(timeIntervalSince1970: 1_600_000_000 + Double(index))) }
        let store = LHUserDefaults(url: url)
        try writePlist(["generation": 1, "tweakconfigs": ["bundles": ["a.app": ["enableTweaks": false]]]], to: url)   // the other app
        store.backUpBeforeSaving()
        store.update(LHConfigMigration.resettingActive())
        try expect(store.synchronize(), "reset")
        let backups = LHConfigMigration.backups(of: url)
        try expect(backups.count == 3 && (try LHConfigMigration.readBackup(backups[0]))["generation"] as? Int == 1,
                   "the backup holds the edit made after this store read the file, pruned after the save")
        try expect((try readPlist(url))["tweakconfigs"] == nil, "reset")
        // A condition decided against the latest file can skip the backup.
        store.backUpBeforeSaving(when: { _ in false })
        store.set(false, forKey: "tweaksEnabled")
        try expect(store.synchronize() && LHConfigMigration.backups(of: url) == backups, "no backup when not needed")
        // A failed backup aborts the save.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        if geteuid() != 0 {
            store.backUpBeforeSaving()
            store.set(true, forKey: "tweaksEnabled")
            try expect(!store.synchronize() && LHStrict.bool((try readPlist(url))["tweaksEnabled"]) == false, "nothing written without a backup")
        }
    }

    try test("unchanged-saves-do-not-rewrite-the-file") { directory in
        let url = directory.appendingPathComponent("prefs.plist")
        try writePlist(["configurationMode": 1, "tweakconfigs": ["default": ["enableTweaks": false],
            "bundles": ["a.app": ["enableTweaks": 1]]]], to: url)
        func inode() throws -> UInt64 {
            var info = stat()
            try expect(stat(url.path, &info) == 0, "stat")
            return UInt64(info.st_ino)
        }
        let before = try inode()
        let store = LHUserDefaults(url: url)
        store.updateActiveConfigs(in: .deny, LHConfigMigration.bulk(.enable, [LHProcessKey(bundle: "b.app", path: "")], mode: .deny))
        try expect(store.synchronize() && (try inode()) == before && store.mode == .allow, "a skipped edit writes nothing")
        // An integer 1 is not true: repairing the type is a change (NSNumber equality would call them equal).
        store.updateActiveConfigs(in: .allow, LHConfigMigration.bulk(.allow, [LHProcessKey(bundle: "a.app", path: "")], mode: .allow))
        try expect(store.synchronize() && (try inode()) != before, "a type change is written")
        try expect(LHProcessConfiguration.processEnabled(in: (try readPlist(url))["tweakconfigs"] as! [String: Any],
                                                         bundle: "a.app", path: "", allowlist: true), "now allowed")
    }

    try test("symlink-backup-never-reads-a-fifo-and-lock-never-follows-links") { directory in
        let url = directory.appendingPathComponent("org.coolstar.libhooker.plist")
        let fifo = directory.appendingPathComponent("fifo")
        try expect(mkfifo(fifo.path, 0o644) == 0, "mkfifo")
        try fm.createSymbolicLink(at: url, withDestinationURL: fifo)
        let backup = try LHConfigMigration.backup(url)
        try expect(backup != nil && (try? fm.destinationOfSymbolicLink(atPath: backup!.path)) == fifo.path, "the link itself is copied")

        let other = directory.appendingPathComponent("other.plist")
        let planted = directory.appendingPathComponent("elsewhere")
        try fm.createSymbolicLink(at: URL(fileURLWithPath: other.path + ".lock"), withDestinationURL: planted)
        let store = LHUserDefaults(url: other)
        store.set(false, forKey: "tweaksEnabled")
        try expect(!store.synchronize() && !fm.fileExists(atPath: planted.path) && !fm.fileExists(atPath: other.path),
                   "a symlinked lock file is refused and creates nothing")
        let hard = directory.appendingPathComponent("hard.plist")
        try Data().write(to: planted)
        try expect(link(planted.path, hard.path + ".lock") == 0, "link")
        let linked = LHUserDefaults(url: hard)
        linked.set(false, forKey: "tweaksEnabled")
        try expect(!linked.synchronize(), "a hard-linked lock file is refused")
    }

    try test("allowlist-fails-closed-on-wrongly-typed-enable") { _ in
        typealias P = LHProcessConfiguration
        let configs: [String: Any] = ["default": ["enableTweaks": false], "bundles": [
            "int.app": ["enableTweaks": 1], "string.app": ["enableTweaks": "true"], "empty.app": [String: Any](),
            "int.app.widget": P.followRecord(host: "int.app")]]
        try expect(!P.processEnabled(in: configs, bundle: "int.app", path: "", allowlist: true), "integer blocks in allowlist")
        try expect(!P.processEnabled(in: configs, bundle: "string.app", path: "", allowlist: true), "string blocks in allowlist")
        try expect(!P.processEnabled(in: configs, bundle: "int.app.widget", path: "", allowlist: true), "and its followers")
        try expect(P.processEnabled(in: configs, bundle: "empty.app", path: "", allowlist: true), "missing key stays allowed")
        try expect(P.processEnabled(in: configs, bundle: "int.app", path: "", allowlist: false), "denylist keeps the field default")
        let converted = LHConfigMigration.allow(fromDeny: configs, seeds: [])
        try expect(P.processEnabled(in: converted, bundle: "int.app", path: "", allowlist: true), "conversion keeps it loading")
        try expect(P.processEnabled(in: configs, bundle: "x.widget", path: "", allowlist: false) == false, "unlisted follows default")
        let follow: [String: Any] = ["bundles": ["h.app": ["enableTweaks": true], "h.app.widget": P.followRecord(host: "h.app")]]
        try expect(P.processEnabled(in: follow, bundle: "h.app.widget", path: "", allowlist: false), "enableTweaks in a follow record is ignored")
    }

    print("\(passed) Foundation preference/path contract tests passed")
} catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
}
