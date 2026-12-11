//
//  LHUserDefaults.swift
//  libhooker configurator
//
//  Created by CoolStar on 1/26/21.
//  Copyright © 2021 coolstar. All rights reserved.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Type checks exactly as strict as injector/config-policy.c: booleans are CFBoolean only, integers are
/// non-float CFNumbers in Int32 range. Never coerce one into the other (`as? Bool` accepts integer 0/1 and
/// `as? Int` accepts <false/> on Darwin, so the UI and the engine could read one record differently).
enum LHStrict {
    static func bool(_ value: Any?) -> Bool? {
        guard let value = value else { return nil }
        #if canImport(Darwin)
        let object = value as AnyObject
        guard CFGetTypeID(object) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((object as! CFBoolean))
        #else
        // swift-corelibs Foundation: plist booleans and Swift literals are Bool; integers are NSNumber/Int.
        return type(of: value) == Bool.self ? (value as! Bool) : nil
        #endif
    }

    static func int(_ value: Any?) -> Int? {
        guard let value = value else { return nil }
        var result: Int64
        #if canImport(Darwin)
        let object = value as AnyObject
        guard CFGetTypeID(object) == CFNumberGetTypeID(), !CFNumberIsFloatType((object as! CFNumber)) else { return nil }
        var parsed: Int64 = 0
        guard CFNumberGetValue((object as! CFNumber), .sInt64Type, &parsed) else { return nil }
        result = parsed
        #else
        if type(of: value) == Int.self { result = Int64(value as! Int) }
        else if type(of: value) != Bool.self, let number = value as? NSNumber,
                !["d", "f"].contains(String(cString: number.objCType)) { result = number.int64Value }
        else { return nil }
        #endif
        return result >= Int64(Int32.min) && result <= Int64(Int32.max) ? Int(result) : nil
    }

    /// Property-list equality with the same type distinctions: a boolean never equals an integer and an
    /// integer never equals a float (NSNumber.isEqual would say @YES == @1). Unknown values compare unequal,
    /// which only costs a redundant write.
    static func plistEqual(_ a: Any, _ b: Any) -> Bool {
        if let x = a as? [String: Any], let y = b as? [String: Any] {
            return x.count == y.count && x.allSatisfy { key, value in y[key].map { plistEqual(value, $0) } ?? false }
        }
        if let x = a as? [Any], let y = b as? [Any] {
            return x.count == y.count && zip(x, y).allSatisfy { plistEqual($0, $1) }
        }
        let boolA = bool(a), boolB = bool(b)
        if boolA != nil || boolB != nil { return boolA == boolB }
        if let x = a as? String, let y = b as? String { return x == y }
        if let x = a as? Data, let y = b as? Data { return x == y }
        if let x = a as? Date, let y = b as? Date { return x == y }
        let intA = int(a), intB = int(b)
        if intA != nil || intB != nil { return intA == intB }
        return false
    }
}

/// configurationMode (root key, read by the Configurator, CocoaReborn and — as a hardening — the engine):
/// integer 1 = allowlist (unlisted processes are blocked); anything else, including a missing, boolean,
/// float or string value, is the classic denylist (unlisted processes follow default).
enum LHConfigMode: Int {
    case deny = 0, allow = 1

    static let key = "configurationMode"
    /// The other mode's tweakconfigs. Never read by the engine.
    static let stashKey = "stashedTweakconfigs"

    static func current(in root: [String: Any]) -> LHConfigMode { LHStrict.int(root[key]) == 1 ? .allow : .deny }
}

/// Shared with LHConfigMigration (kept here so LHUserDefaults.swift compiles on its own).
enum LHConfigMigrationDefaults {
    static let blocked: [String: Any] = ["enableTweaks": false]
}

enum LHPaths {
    // The engine's domain is stable even when the app's Bundle ID changes.
    static let preferences = "/var/mobile/Library/Preferences/org.coolstar.libhooker.plist"
    /// Must equal MAX_CONFIGURATION_BYTES in injector/injector.c: a larger file is ignored by the engine
    /// (all tweaks load), which would silently disable the allowlist.
    static let maxConfigurationBytes = 4 * 1024 * 1024

    static func preferencesURL() -> URL {
        #if targetEnvironment(simulator)
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("org.coolstar.libhooker.plist")
        #else
        return URL(fileURLWithPath: jailbreak(preferences))
        #endif
    }

    static func jailbreak(_ path: String) -> String {
        #if LHC_TESTING
        return path
        #else
        return LHRootPath(path)
        #endif
    }

    static func logical(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        #if LHC_TESTING
        return normalizeRootFSPath(path)
        #else
        return normalizeRootFSPath(LHRootFSPath(path))
        #endif
    }

    static func normalizeRootFSPath(_ path: String) -> String {
        // Only fold "." and ".."; NSString.standardizingPath would also drop /private,
        // which the engine never does with _NSGetExecutablePath, so path records would miss.
        let normalized = URL(fileURLWithPath: path).standardized.path
        // RootHide rootfs() represents paths outside the bootstrap under /rootfs.
        if normalized == "/rootfs" { return "/" }
        if normalized.hasPrefix("/rootfs/") {
            return String(normalized.dropFirst("/rootfs".count))
        }
        return normalized
    }
}

/// The engine chooses one whole record; fields are never merged with defaults.
enum LHProcessConfiguration {
    static func record(in configs: [String: Any], bundle: String, path: String) -> [String: Any]? {
        if !bundle.isEmpty,
           let bundles = configs["bundles"] as? [String: Any],
           let record = bundles[bundle] as? [String: Any] {
            return record
        }
        let logicalPath = LHPaths.logical(path)
        if !logicalPath.isEmpty,
           let paths = configs["paths"] as? [String: Any],
           let record = paths[logicalPath] as? [String: Any] {
            return record
        }
        return configs["default"] as? [String: Any]
    }

    // MARK: App extensions following their host (injector/config-policy.c select_record)

    /// bundles[appex] = [inheritBundleKey: hostBundle] redirects the extension to the host's record.
    static let inheritBundleKey = "inheritBundle"

    /// The redirect target, or nil when the record is an ordinary record (same rules as the engine:
    /// only a nonempty string that names another bundle counts).
    static func inheritedHost(of record: [String: Any]?, bundle: String) -> String? {
        guard let host = record?[inheritBundleKey] as? String, !host.isEmpty, host != bundle else { return nil }
        return host
    }

    static func ownRecord(in configs: [String: Any], bundle: String) -> [String: Any]? {
        guard !bundle.isEmpty else { return nil }
        return (configs["bundles"] as? [String: Any])?[bundle] as? [String: Any]
    }

    /// The record the engine selects for this process: one redirect hop for a following extension,
    /// whose missing host means default (never a path record). Otherwise the same as record(in:).
    /// In allowlist mode the engine never falls back to default: nil then means "blocked".
    static func effectiveRecord(in configs: [String: Any], bundle: String, path: String,
                                allowlist: Bool = false) -> [String: Any]? {
        let fallback = allowlist ? nil : configs["default"] as? [String: Any]
        if let own = ownRecord(in: configs, bundle: bundle), let host = inheritedHost(of: own, bundle: bundle) {
            // A host record that itself inherits counts as no host record (engine: one hop only,
            // and never read as an empty "load everything" record).
            guard let hostRecord = ownRecord(in: configs, bundle: host),
                  inheritedHost(of: hostRecord, bundle: host) == nil else { return fallback }
            return hostRecord
        }
        if allowlist {
            if let own = ownRecord(in: configs, bundle: bundle) { return own }
            let logicalPath = LHPaths.logical(path)
            guard !logicalPath.isEmpty else { return nil }
            return (configs["paths"] as? [String: Any])?[logicalPath] as? [String: Any]
        }
        return record(in: configs, bundle: bundle, path: path)
    }

    /// Whether the engine loads tweaks into this process at all (process gate only, globals excluded).
    static func processEnabled(in configs: [String: Any], bundle: String, path: String, allowlist: Bool) -> Bool {
        guard let record = effectiveRecord(in: configs, bundle: bundle, path: path, allowlist: allowlist) else {
            return !allowlist
        }
        return recordEnabled(record, allowlist: allowlist)
    }

    /// A selected record's enableTweaks (config-policy.c record_enabled): missing = true; a present
    /// non-boolean is the default in the denylist but blocks in allowlist mode (fails closed).
    static func recordEnabled(_ record: [String: Any]?, allowlist: Bool) -> Bool {
        guard let value = record?["enableTweaks"] else { return true }
        return LHStrict.bool(value) ?? !allowlist
    }

    /// What a record does, normalized with the engine's strict rules. A disabled record's other fields
    /// have no effect and are zeroed, so {enableTweaks: false, customConfig: true, …} equals a plain
    /// disable (otherwise a leftover would count as "customized", e.g. as allowed in allowlist mode).
    struct Effect: Equatable {
        let enabled: Bool
        let custom: Bool
        let allowList: Bool
        let selected: Set<String>
    }

    /// The tweak list exactly as the engine accepts it (config-policy.c validate_entry): a dictionary
    /// whose every key is a tweak filename and every value a boolean. Anything else makes the engine
    /// ignore the whole list (no restriction), so nil here.
    static func validTweakList(_ value: Any?) -> [String: Bool]? {
        guard let raw = value as? [String: Any] else { return nil }
        var list: [String: Bool] = [:]
        for (name, value) in raw {
            guard isTweakFilename(name), let flag = LHStrict.bool(value) else { return nil }
            list[name] = flag
        }
        return list
    }

    /// True when customConfig is on but the engine ignores the list as malformed.
    static func hasIgnoredTweakList(_ record: [String: Any]?) -> Bool {
        guard let record, LHStrict.bool(record["customConfig"]) == true else { return false }
        return validTweakList(record["tweakConfigs"]) == nil
    }

    static func effect(of record: [String: Any]?, allowlist: Bool = false) -> Effect {
        let record = record ?? [:]
        let unrestricted = Effect(enabled: true, custom: false, allowList: false, selected: [])
        guard recordEnabled(record, allowlist: allowlist) else {
            return Effect(enabled: false, custom: false, allowList: false, selected: [])
        }
        guard LHStrict.bool(record["customConfig"]) ?? false,
              let list = validTweakList(record["tweakConfigs"]) else { return unrestricted }
        let allowList = LHStrict.int(record["allowDeny"]) == 0
        let selected = Set(list.filter { $0.value }.keys)
        // A deny list that selects nothing loads every tweak, the same as no list.
        if !allowList && selected.isEmpty { return unrestricted }
        return Effect(enabled: true, custom: true, allowList: allowList, selected: selected)
    }

    /// True when storing `record` for this process changes what the engine does compared with having no
    /// own record (the next path record, default, or — in allowlist mode — blocked).
    static func differsFromInherited(_ record: [String: Any], bundle: String, path: String,
                                     configs: [String: Any], allowlist: Bool) -> Bool {
        if bundle.isEmpty && path.isEmpty { return true }   // the default record itself
        let base = setting(nil, in: configs, bundle: bundle, path: path)
        let inherited = effectiveRecord(in: base, bundle: bundle, path: path, allowlist: allowlist)
            ?? (allowlist ? LHConfigMigrationDefaults.blocked : [:])
        return effect(of: record, allowlist: allowlist) != effect(of: inherited, allowlist: allowlist)
    }

    static func setting(_ record: [String: Any]?, in configs: [String: Any],
                        bundle: String, path: String) -> [String: Any] {
        var result = configs
        if !bundle.isEmpty {
            var bundles = configs["bundles"] as? [String: Any] ?? [:]
            bundles[bundle] = record
            result["bundles"] = bundles
        } else if !path.isEmpty {
            var paths = configs["paths"] as? [String: Any] ?? [:]
            paths[LHPaths.logical(path)] = record
            result["paths"] = paths
        } else {
            result["default"] = record
        }
        return result
    }

    static func isTweakFilename(_ name: String) -> Bool {
        name.hasSuffix(".dylib") && name.count > ".dylib".count &&
            !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}

extension LHProcessConfiguration {
    /// Allowlist "remove" (same as CocoaReborn): a record with other fields (a custom tweak list…) is kept
    /// as {enableTweaks: false, …} so a later re-add restores them. Otherwise the record is dropped; if an
    /// enabled path record would still let the process load tweaks, a blocking bundle record covers it
    /// instead (never delete the path record, which other processes sharing the executable may rely on).
    static func removingFromAllowlist(_ configs: [String: Any], bundle: String, path: String) -> [String: Any] {
        let own = bundle.isEmpty ? (configs["paths"] as? [String: Any])?[LHPaths.logical(path)] as? [String: Any]
                                 : ownRecord(in: configs, bundle: bundle)
        // A follower's own fields are ignored by the engine; nothing of it is worth keeping.
        var kept = !bundle.isEmpty && inheritedHost(of: own, bundle: bundle) != nil ? [:] : own ?? [:]
        kept.removeValue(forKey: inheritBundleKey)
        kept.removeValue(forKey: "enableTweaks")
        if !kept.isEmpty {
            kept["enableTweaks"] = false
            return setting(kept, in: configs, bundle: bundle, path: path)
        }
        let base = setting(nil, in: configs, bundle: bundle, path: path)
        let stillAllowed = processEnabled(in: base, bundle: bundle, path: path, allowlist: true)
        return stillAllowed && !bundle.isEmpty ? setting(LHConfigMigrationDefaults.blocked, in: configs, bundle: bundle, path: path) : base
    }

    /// A following extension record. enableTweaks: false is ignored by engines that know inheritBundle
    /// (config-policy.c never reads a follower's other fields) and makes older ones block the extension
    /// instead of treating the record as an empty "load everything" record.
    static func followRecord(host: String) -> [String: Any] {
        [inheritBundleKey: host, "enableTweaks": false]
    }
}

extension LHUserDefaults {
    /// Edits the active tweakconfigs inside synchronize(), against the latest file under the shared lock.
    /// Skipped when the file is no longer in `mode` (another writer or a restore switched it meanwhile),
    /// so an edit meant for one set never lands in the other.
    func updateActiveConfigs(in mode: LHConfigMode?, _ transform: @escaping ([String: Any]) -> [String: Any]) {
        update { root in
            if let mode = mode, LHConfigMode.current(in: root) != mode { return root }
            var root = root
            root["tweakconfigs"] = transform(root["tweakconfigs"] as? [String: Any] ?? [:])
            return root
        }
    }

    /// Allowlist "remove", decided against the latest file (see removingFromAllowlist).
    func removeFromAllowlist(bundle: String, path: String) {
        updateActiveConfigs(in: .allow) {
            LHProcessConfiguration.removingFromAllowlist($0, bundle: bundle, path: path)
        }
    }

    /// Stores a page edit, dropping it when it does the same as having no own record. The comparison
    /// uses the latest file (another writer may have added or removed the record it falls back to).
    func setNormalizedProcessConfiguration(_ record: [String: Any], bundle: String, path: String, mode: LHConfigMode) {
        updateActiveConfigs(in: mode) { configs in
            let allowlist = mode == .allow
            // 打开「自定义插件」后在还没选任何插件时（拒绝 + 空列表）效果与继承相同，但这是正在编辑的选择：
            // 保留记录，否则开关会被立刻拨回、永远打不开。
            let editingSelection = LHStrict.bool(record["customConfig"]) == true
                && LHProcessConfiguration.recordEnabled(record, allowlist: allowlist)
            let keep = editingSelection || LHProcessConfiguration.differsFromInherited(record, bundle: bundle, path: path,
                                                                                       configs: configs, allowlist: allowlist)
            return LHProcessConfiguration.setting(keep ? record : nil, in: configs, bundle: bundle, path: path)
        }
    }
}

/// Why the engine ignores the preference file (injector.c read_configuration): it then loads every
/// tweak everywhere, whatever the file says. The Configurator reads such a file as empty, the same.
struct LHPreferencesProblem: Equatable {
    /// invalidPlist: not a property list, or its root is not a dictionary.
    enum Kind: Equatable { case symbolicLink, notRegularFile, tooLarge, invalidPlist }
    let kind: Kind
    /// A symbolic link whose target is a readable, engine-sized property-list dictionary.
    let targetReadable: Bool
}

enum LHRawRead {
    case missing, symbolicLink, notRegularFile, tooLarge
    case data(Data)
}

/// The engine's read rules: O_NOFOLLOW (unless `follow`), a regular file, at most `maxBytes`.
/// O_NONBLOCK so a FIFO planted at the path cannot hang the caller.
func lhReadRegularFile(_ path: String, follow: Bool = false, maxBytes: Int) throws -> LHRawRead {
    let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (follow ? 0 : O_NOFOLLOW))
    if fd < 0 {
        let code = errno
        if code == ENOENT { return .missing }
        if code == ELOOP && !follow { return .symbolicLink }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: nil)
    }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil) }
    guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return .notRegularFile }
    guard info.st_size <= off_t(maxBytes) else { return .tooLarge }
    let length = Int(info.st_size)
    var data = Data(count: length)
    let failure: Int32 = data.withUnsafeMutableBytes { buffer -> Int32 in
        guard let base = buffer.baseAddress else { return 0 }
        var offset = 0
        while offset < length {
            let count = read(fd, base + offset, length - offset)
            if count < 0 && errno == EINTR { continue }
            if count < 0 { return errno }
            if count == 0 { return EIO }   // shrank while reading; the engine would skip it too
            offset += count
        }
        return 0
    }
    if failure != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure), userInfo: nil) }
    return .data(data)
}

final class LHUserDefaults {
    // UI loads this store explicitly in the background; opening/registering never writes.
    static let standard = LHUserDefaults(loadImmediately: false)

    private let urlProvider: () -> URL
    private let fileManager: FileManager
    private let reloadQueue: DispatchQueue
    private var persisted: [String: Any] = [:]
    private var registered: [String: Any] = [:]
    private var pending: [String: Any] = [:]
    private var removed = Set<String>()
    /// Edits applied in order to the freshly read file at synchronize(). Process edits always target the
    /// active tweakconfigs; root edits (mode switches) transform the whole tree.
    private enum Change {
        case process(record: [String: Any]?, bundle: String, path: String)
        case root(([String: Any]) -> [String: Any])
    }
    private var changes: [Change] = []
    private var generation: UInt = 0
    private var reloadCallbacks: [(Bool) -> Void] = []
    private(set) var isReloading = false
    private(set) var hasLoaded = false
    private(set) var lastError: Error?
    /// Set when the engine ignores the file (symbolic link, not a regular file, over 4 MiB, not a
    /// dictionary property list). The values
    /// then read as empty, like the engine, and ordinary saves are refused until the file is replaced.
    private(set) var problem: LHPreferencesProblem?
    /// The next synchronize() may replace a file the engine ignores (restore, repair, reset).
    private var replacesIgnoredFile = false
    /// The next synchronize() first backs up the file it read under the lock (see backUpBeforeSaving).
    private struct BackupRequest {
        let protecting: URL?
        let condition: (([String: Any]) -> Bool)?
    }
    private var backupRequest: BackupRequest?

    /// Lists and bulk actions must not write before the preferences were read successfully: an
    /// unread store looks like an empty denylist.
    var canWrite: Bool { hasLoaded && lastError == nil && problem == nil }

    // Mutable state is owned by the calling/UI thread; only immutable snapshots cross queues.
    init(urlProvider: @escaping () -> URL = LHPaths.preferencesURL, fileManager: FileManager = .default,
         loadImmediately: Bool = true,
         reloadQueue: DispatchQueue = DispatchQueue(label: "libhooker.preferences.read", qos: .userInitiated)) {
        self.urlProvider = urlProvider
        self.fileManager = fileManager
        self.reloadQueue = reloadQueue
        if loadImmediately { reload() }
    }

    convenience init(url: URL) {
        self.init(urlProvider: { url })
    }

    // Registration is only a fallback for reads, never a persistent mutation.
    func register(defaults: [String: Any]) {
        registered.merge(defaults) { _, new in new }
    }

    private func object(forKey key: String) -> Any? {
        if let value = pending[key] { return value }
        if removed.contains(key) { return registered[key] }
        return persisted[key] ?? registered[key]
    }

    /// Strict like the engine: a non-boolean stored value reads as the registered default.
    func bool(forKey key: String) -> Bool {
        LHStrict.bool(object(forKey: key)) ?? LHStrict.bool(registered[key]) ?? false
    }

    var mode: LHConfigMode { LHStrict.int(object(forKey: LHConfigMode.key)) == 1 ? .allow : .deny }

    func dictionary(forKey key: String) -> [String: Any]? {
        object(forKey: key) as? [String: Any]
    }

    func set(_ value: Any?, forKey key: String) {
        if key == "tweakconfigs" {
            changes.removeAll { if case .process = $0 { return true } else { return false } }
        }
        if let value = value {
            pending[key] = value
            removed.remove(key)
        } else {
            pending.removeValue(forKey: key)
            removed.insert(key)
        }
    }

    // Apply a single process edit to the freshly-read tree, preserving other processes.
    func setProcessConfiguration(_ record: [String: Any]?, bundle: String, path: String) {
        changes.append(.process(record: record, bundle: bundle, path: path))
    }

    /// Queue a whole-tree transformation (applied after earlier queued edits, against the latest file).
    func update(_ transform: @escaping ([String: Any]) -> [String: Any]) {
        changes.append(.root(transform))
    }

    /// Replace the whole file (restore a backup, repair or reset), also when the engine ignores the current
    /// one. `nil` keeps the content: for an ignored symbolic link that is a regular copy of its target
    /// (empty when the target is unusable).
    func replaceWholeFile(with tree: [String: Any]?) {
        replacesIgnoredFile = true
        changes.append(.root { tree ?? $0 })
    }

    /// Back up the file as the next synchronize() reads it under the lock, before it writes (nothing is
    /// written when that fails). `condition` decides against that latest content whether a backup is
    /// needed at all. After a successful save old backups are pruned, always keeping `protecting`.
    func backUpBeforeSaving(protecting: URL? = nil, when condition: (([String: Any]) -> Bool)? = nil) {
        backupRequest = BackupRequest(protecting: protecting, condition: condition)
    }

    private struct Snapshot {
        var values: [String: Any]
        var problem: LHPreferencesProblem?
        /// The readable target of an ignored symbolic link.
        var target: [String: Any]?
        /// The bytes read (a symbolic link's target bytes), for a backup of exactly what was read.
        var raw: Data?
    }

    private static func read(at url: URL) throws -> Snapshot {
        let max = LHPaths.maxConfigurationBytes
        switch try lhReadRegularFile(url.path, maxBytes: max) {
        case .missing: return Snapshot(values: [:])
        case .notRegularFile: return Snapshot(values: [:], problem: LHPreferencesProblem(kind: .notRegularFile, targetReadable: false))
        case .tooLarge: return Snapshot(values: [:], problem: LHPreferencesProblem(kind: .tooLarge, targetReadable: false))
        case .symbolicLink:
            var target: [String: Any]?
            var raw: Data?
            if case .data(let data)? = try? lhReadRegularFile(url.path, follow: true, maxBytes: max) {
                raw = data
                target = parse(data)
            }
            return Snapshot(values: [:], problem: LHPreferencesProblem(kind: .symbolicLink, targetReadable: target != nil),
                            target: target, raw: raw)
        case .data(let data):
            // Unparsable or not a dictionary: the engine ignores it (loads everything), so read it as
            // empty with a problem, like the other ignored files; only a whole replacement may write.
            guard let values = parse(data) else {
                return Snapshot(values: [:], problem: LHPreferencesProblem(kind: .invalidPlist, targetReadable: false), raw: data)
            }
            return Snapshot(values: values, raw: data)
        }
    }

    /// nil when the engine would not accept the data as its configuration dictionary.
    private static func parse(_ data: Data) -> [String: Any]? {
        // A 0-byte file is no configuration for the engine (it loads everything); read it as
        // empty so the UI matches the engine and the next save replaces it.
        if data.isEmpty { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    // Coalesce overlapping reads. A read started before a save must not overwrite that save.
    func reloadAsync(completion: @escaping (Bool) -> Void) {
        precondition(Thread.isMainThread)
        reloadCallbacks.append(completion)
        guard !isReloading else { return }
        isReloading = true
        let requestedGeneration = generation
        let url = urlProvider()
        reloadQueue.async {
            let result = Result { try Self.read(at: url) }
            DispatchQueue.main.async {
                if requestedGeneration == self.generation {
                    switch result {
                    case .success(let snapshot):
                        self.persisted = snapshot.values
                        self.problem = snapshot.problem
                        self.lastError = nil
                    case .failure(let error):
                        self.lastError = error
                    }
                    self.hasLoaded = true
                }
                self.isReloading = false
                let callbacks = self.reloadCallbacks
                self.reloadCallbacks.removeAll()
                callbacks.forEach { $0(self.lastError == nil && self.hasLoaded) }
            }
        }
    }

    @discardableResult func reload() -> Bool {
        generation &+= 1
        hasLoaded = true
        do {
            let snapshot = try Self.read(at: urlProvider())
            persisted = snapshot.values
            problem = snapshot.problem
            lastError = nil
            return true
        } catch {
            lastError = error
            return false
        }
    }

    /// A no-op until an explicit edit. Failed saves discard the edit so the UI can revert.
    @discardableResult func synchronize() -> Bool {
        guard !pending.isEmpty || !removed.isEmpty || !changes.isEmpty else { return lastError == nil }
        generation &+= 1
        hasLoaded = true
        let replacing = replacesIgnoredFile
        let backupRequest = self.backupRequest
        defer {
            pending.removeAll()
            removed.removeAll()
            changes.removeAll()
            replacesIgnoredFile = false
            self.backupRequest = nil
        }
        do {
            let url = urlProvider() // Resolve the current bootstrap through the API on each save.
            // Hold the shared lock (also taken by CocoaReborn) from reading the latest file to the rename,
            // so two writers cannot each apply their edit to the same old copy.
            let lock = try LHPreferencesLock(for: url, fileManager: fileManager)
            defer { lock.unlock() }
            let snapshot = try Self.read(at: url)
            persisted = snapshot.values
            problem = snapshot.problem
            var latest = snapshot.values
            if snapshot.problem != nil {
                // Editing what the engine ignores would silently do nothing; only a whole replacement may.
                guard replacing else {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [NSLocalizedDescriptionKey:
                        NSLocalizedString("libhooker ignores the preference file (a symbolic link, not a regular file, over 4 MB, or not a valid property list) and loads every tweak. Fix it from the Home page first.", comment: "")])
                }
                latest = snapshot.target ?? [:]
            }
            for key in removed { latest.removeValue(forKey: key) }
            latest.merge(pending) { _, new in new }
            for change in changes {
                switch change {
                case .process(let record, let bundle, let path):
                    let configs = latest["tweakconfigs"] as? [String: Any] ?? [:]
                    latest["tweakconfigs"] = LHProcessConfiguration.setting(record, in: configs, bundle: bundle, path: path)
                case .root(let transform):
                    latest = transform(latest)
                }
            }
            // Nothing changed (e.g. an edit skipped because another writer switched the mode): no rewrite.
            if snapshot.problem == nil && LHStrict.plistEqual(latest, snapshot.values) {
                persisted = latest
                lastError = nil
                return true
            }
            let data = try PropertyListSerialization.data(fromPropertyList: latest, format: .binary, options: 0)
            guard data.count <= LHPaths.maxConfigurationBytes else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EFBIG), userInfo: [NSLocalizedDescriptionKey:
                    String(format: NSLocalizedString("The libhooker preferences would exceed %ld MB; the engine would ignore them.", comment: ""),
                           LHPaths.maxConfigurationBytes / 1024 / 1024)])
            }
            if let request = backupRequest, request.condition?(snapshot.values) ?? true {
                try backUp(snapshot, of: url)
            }
            try atomicWrite(data, to: url)
            persisted = latest
            problem = nil
            lastError = nil
            if let request = backupRequest {
                LHConfigMigration.pruneBackups(of: url, protecting: request.protecting, fileManager: fileManager)
            }
            return true
        } catch {
            lastError = error
            return false
        }
    }

    /// Under the lock: back up the just-read content. A readable tree gets the current plugin notes
    /// merged in under a key the engine ignores, so a later restore brings the notes back; unparsable
    /// bytes (a corrupt plist, an unreadable link target) are kept byte-for-byte, like the engine sees
    /// them. A failure aborts the save.
    private func backUp(_ snapshot: Snapshot, of url: URL) throws {
        do {
            if let raw = snapshot.raw {
                if let parsed = Self.parse(raw) {
                    var tree = parsed
                    tree["configuratorNotes"] = LHConfigMigration.pluginNotes
                    let data = try PropertyListSerialization.data(fromPropertyList: tree, format: .binary, options: 0)
                    try LHConfigMigration.backup(data, of: url)
                } else {
                    try LHConfigMigration.backup(raw, of: url)
                }
            } else {
                try LHConfigMigration.backup(url, fileManager: fileManager, prune: false)
            }
        } catch {
            let underlying = error as NSError
            throw NSError(domain: underlying.domain, code: underlying.code, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("The backup could not be created, so nothing was changed.", comment: "")
                    + " " + underlying.localizedDescription,
                NSUnderlyingErrorKey: underlying])
        }
    }

    private func atomicWrite(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o755])
        let temporary = directory.appendingPathComponent(".libhooker-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporary) }
        // The temporary file is on the same filesystem. Set mode before the atomic rename.
        try data.write(to: temporary, options: .withoutOverwriting)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temporary.path)
        let handle = try FileHandle(forWritingTo: temporary)
        defer { handle.closeFile() }
        guard fsync(handle.fileDescriptor) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
        }
        guard rename(temporary.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
        }
        // Make the rename durable. Best effort: the new file is already in place,
        // so a failure here is not a failed save.
        let directoryFD = open(directory.path, O_RDONLY)
        if directoryFD >= 0 {
            while fsync(directoryFD) != 0 && errno == EINTR {}
            close(directoryFD)
        }
    }
}

/// Advisory lock shared by every writer of the libhooker preferences (Configurator, CocoaReborn).
/// Writes replace the plist by rename, so the lock lives on a separate, stable file:
/// `<plist path>.lock` next to it. Holders keep it for a few milliseconds, so this waits at most about
/// 0.5 s (on the main thread), then fails the save rather than race; the caller reverts the edit.
final class LHPreferencesLock {
    private var fd: Int32

    init(for url: URL, fileManager: FileManager) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o755])
        let lockPath = url.path + ".lock"
        // Never through a symbolic link (a planted link must not create or lock a file elsewhere). Mode
        // 0644 lets the mobile-user writer open a root-created lock read-only, which is enough for flock.
        fd = open(lockPath, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_nlink == 1 else {
            close(fd)
            fd = -1
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: [NSLocalizedDescriptionKey:
                NSLocalizedString("The libhooker preferences lock file is not a regular file.", comment: "")])
        }
        var attempts = 0
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR, attempts < 50 else {
                close(fd)
                fd = -1
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code == EWOULDBLOCK ? EBUSY : code), userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("Another app is saving the libhooker preferences. Your change was not saved; try again.", comment: "")])
            }
            attempts += 1
            usleep(10_000)
        }
    }

    func unlock() {
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { unlock() }
}
