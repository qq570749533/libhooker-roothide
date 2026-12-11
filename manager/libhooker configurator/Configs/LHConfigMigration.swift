//
//  LHConfigMigration.swift
//  libhooker configurator
//
//  1.6.0 allowlist mode. Both configuration sets live in the one preference file, so a switch is a
//  single atomic write (LHUserDefaults.update + synchronize):
//
//    tweaksEnabled / webProcessTweaks   global switches, shared by both modes, never touched by a switch
//    configurationMode                  1 = allowlist, anything else = denylist (LHConfigMode)
//    tweakconfigs                       the active set; the only one the engine reads
//    stashedTweakconfigs                the other mode's set; never read by the engine
//
//  In allowlist mode tweakconfigs.default is always {enableTweaks: false}. Old engines and old
//  Configurators that only know tweakconfigs therefore still read an allowlist correctly.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A process to seed into an allowlist (an app by bundle id, or a daemon by executable path).
struct LHProcessKey: Hashable {
    let bundle: String
    let path: String
}

enum LHSwitchSeed {
    /// Restore the stashed set of the target mode (an empty allowlist if there is none).
    case keep
    /// A new allowlist containing only these processes.
    case fresh([LHProcessKey])
    /// A new allowlist converted from the active denylist, plus these processes.
    case convert([LHProcessKey])
}

/// Bulk list actions (the "Batch" menu), decided per process against the latest file.
enum LHBulkEdit { case allow, remove, enable, disable }

enum LHConfigMigration {
    static let blockedDefault: [String: Any] = LHConfigMigrationDefaults.blocked

    /// SpringBoard, Settings (PreferenceLoader pages) and WebContent: recommended when an allowlist is
    /// created or reset, and never removed or disabled by bulk actions.
    static let recommended: [LHProcessKey] = [
        LHProcessKey(bundle: "com.apple.springboard", path: "/System/Library/CoreServices/SpringBoard.app/SpringBoard"),
        LHProcessKey(bundle: "com.apple.Preferences", path: ""),
        LHProcessKey(bundle: "com.apple.WebKit.WebContent", path: "")
    ]
    static let protectedBundles = Set(recommended.map { $0.bundle })

    static func freshAllow(seeds: [LHProcessKey]) -> [String: Any] {
        var configs: [String: Any] = ["default": blockedDefault]
        for seed in seeds where !seed.bundle.isEmpty || !seed.path.isEmpty {
            configs = LHProcessConfiguration.setting(["enableTweaks": true], in: configs, bundle: seed.bundle, path: seed.path)
        }
        return configs
    }

    /// Denylist → allowlist. Every process that has its own record keeps selecting the same record
    /// (custom tweak lists included); the only change is that processes without a record go from
    /// "default" to blocked. Records that disable tweaks equal the blocked default and are dropped.
    static func allow(fromDeny deny: [String: Any], seeds: [LHProcessKey]) -> [String: Any] {
        var configs = freshAllow(seeds: seeds)
        for key in ["bundles", "paths"] {
            var destination = configs[key] as? [String: Any] ?? [:]
            for (identifier, value) in deny[key] as? [String: Any] ?? [:] {
                guard let record = value as? [String: Any] else { continue }
                let follows = key == "bundles" &&
                    LHProcessConfiguration.inheritedHost(of: record, bundle: identifier) != nil
                if follows { destination[identifier] = record; continue }
                guard LHProcessConfiguration.recordEnabled(record, allowlist: false) else { continue }
                // A wrongly typed enableTweaks loads in the denylist but blocks in the allowlist: keep it loading.
                var copy = record
                if LHStrict.bool(record["enableTweaks"]) == nil && record["enableTweaks"] != nil { copy["enableTweaks"] = true }
                destination[identifier] = copy
            }
            if !destination.isEmpty { configs[key] = destination }
        }
        return configs
    }

    static func enforcingAllowDefault(_ configs: [String: Any]) -> [String: Any] {
        var configs = configs
        configs["default"] = blockedDefault
        return configs
    }

    /// Allowlist default must be exactly {enableTweaks: false}; an old Configurator or a manual edit may change it.
    static func allowDefaultIntact(_ configs: [String: Any]) -> Bool {
        guard let record = configs["default"] as? [String: Any] else { return false }
        return LHStrict.bool(record["enableTweaks"]) == false
    }

    /// Processes the allowlist lets through (own enabled records and followers), for counts and previews.
    /// Counted with the engine's own selection, so a follower of an unlisted host is not counted.
    static func allowedCount(_ configs: [String: Any]) -> Int {
        let P = LHProcessConfiguration.self
        let bundles = (configs["bundles"] as? [String: Any] ?? [:]).filter { $0.value is [String: Any] }.keys
        let paths = (configs["paths"] as? [String: Any] ?? [:]).filter { $0.value is [String: Any] }.keys
        return bundles.filter { P.processEnabled(in: configs, bundle: $0, path: "", allowlist: true) }.count
            + paths.filter { P.processEnabled(in: configs, bundle: "", path: $0, allowlist: true) }.count
    }

    /// One root transformation that swaps the active and stashed sets and sets the mode.
    static func switching(to target: LHConfigMode, seed: LHSwitchSeed) -> ([String: Any]) -> [String: Any] {
        return { root in
            var root = root
            guard LHConfigMode.current(in: root) != target else { return root }
            let active = root["tweakconfigs"] as? [String: Any] ?? [:]
            var next = root[LHConfigMode.stashKey] as? [String: Any]
            switch seed {
            case .keep: break
            case .fresh(let seeds): next = freshAllow(seeds: seeds)
            case .convert(let seeds): next = allow(fromDeny: active, seeds: seeds)
            }
            if target == .allow { next = enforcingAllowDefault(next ?? freshAllow(seeds: [])) }
            root[LHConfigMode.stashKey] = active
            root["tweakconfigs"] = next ?? [:]   // an empty denylist means: every process uses the defaults
            root[LHConfigMode.key] = target.rawValue
            return root
        }
    }

    /// "Reset Configuration" for the mode found in the latest file: a denylist loses every record; an
    /// allowlist is rebuilt with only the recommended processes allowed (never an allowlist that blocks
    /// SpringBoard and Settings). The other mode's stashed set is untouched.
    static func resettingActive() -> ([String: Any]) -> [String: Any] {
        return { root in
            var root = root
            if LHConfigMode.current(in: root) == .allow {
                root["tweakconfigs"] = freshAllow(seeds: recommended)
            } else {
                root.removeValue(forKey: "tweakconfigs")
            }
            return root
        }
    }

    /// One bulk action over `targets`, applied to the latest active tweakconfigs (queue it with
    /// LHUserDefaults.updateActiveConfigs(in: mode)). Each process is re-checked with the engine's rule,
    /// written like a single edit (normalized: no record when it equals what it would inherit) and,
    /// with `protecting`, the recommended processes are never removed or disabled. Followers are
    /// governed by their host: never allowed, enabled or disabled here (only removed from an allowlist).
    static func bulk(_ edit: LHBulkEdit, _ targets: [LHProcessKey], mode: LHConfigMode,
                     protecting: Bool = true) -> ([String: Any]) -> [String: Any] {
        return { configs in
            let P = LHProcessConfiguration.self
            let allowlist = mode == .allow
            var configs = configs
            for key in targets where !key.bundle.isEmpty || !key.path.isEmpty {
                if protecting && (edit == .remove || edit == .disable) && protectedBundles.contains(key.bundle) { continue }
                let own: [String: Any]?
                if !key.bundle.isEmpty { own = P.ownRecord(in: configs, bundle: key.bundle) }
                else { own = (configs["paths"] as? [String: Any])?[LHPaths.logical(key.path)] as? [String: Any] }
                let follows = !key.bundle.isEmpty && P.inheritedHost(of: own, bundle: key.bundle) != nil
                let enabled = P.processEnabled(in: configs, bundle: key.bundle, path: key.path, allowlist: allowlist)
                var record = follows ? [:] : own ?? [:]
                switch edit {
                case .allow:
                    // A follower is governed by its host: allowing it would silently drop the follow link.
                    guard allowlist, !follows, !enabled else { continue }
                    record["enableTweaks"] = true
                case .remove:
                    guard allowlist, enabled else { continue }
                    configs = P.removingFromAllowlist(configs, bundle: key.bundle, path: key.path)
                    continue
                case .enable:
                    guard !allowlist, !follows, !enabled else { continue }
                    record["enableTweaks"] = true
                case .disable:
                    guard !allowlist, !follows, enabled else { continue }
                    record["enableTweaks"] = false
                }
                record.removeValue(forKey: P.inheritBundleKey)
                let keep = P.differsFromInherited(record, bundle: key.bundle, path: key.path, configs: configs, allowlist: allowlist)
                configs = P.setting(keep ? record : nil, in: configs, bundle: key.bundle, path: key.path)
            }
            return configs
        }
    }

    /// Restores {enableTweaks: false} as the allowlist default (the "Repair" action).
    static func repairingAllowDefault() -> ([String: Any]) -> [String: Any] {
        return { root in
            guard LHConfigMode.current(in: root) == .allow else { return root }
            var root = root
            root["tweakconfigs"] = enforcingAllowDefault(root["tweakconfigs"] as? [String: Any] ?? [:])
            return root
        }
    }

    // MARK: Backups (org.coolstar.libhooker.plist.bak-yyyyMMdd-HHmmss[-NN], newest three kept)

    static let backupLimit = 3
    private static let backupInfix = ".bak-"

    /// The stamp after ".bak-": "yyyyMMdd-HHmmss" (UTC), plus "-01"…"-99" for further backups in the same
    /// second. Fixed widths keep name order equal to creation order.
    private static func isBackupStamp(_ stamp: Substring) -> Bool {
        let characters = Array(stamp)
        guard characters.count == 15 || (characters.count == 18 && characters[15] == "-"),
              characters[8] == "-" else { return false }
        return characters.indices.allSatisfy { $0 == 8 || $0 == 15 || ("0"..."9").contains(characters[$0]) }
    }

    static func backups(of url: URL, fileManager: FileManager = .default) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + backupInfix
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && isBackupStamp($0.dropFirst(prefix.count)) }
            .sorted(by: >)
            .map { directory.appendingPathComponent($0) }
    }

    /// The backup's time ("yyyyMMdd-HHmmss", UTC) and its same-second sequence number (0 for the first).
    static func backupStamp(_ backup: URL) -> (time: String, sequence: Int) {
        let name = backup.lastPathComponent
        guard let range = name.range(of: backupInfix, options: .backwards) else { return (name, 0) }
        let stamp = name[range.upperBound...]
        return (String(stamp.prefix(15)), stamp.count == 18 ? Int(stamp.suffix(2)) ?? 0 : 0)
    }

    /// Copies the current file (if any) next to itself under a name no other backup uses, then (with
    /// `prune`) keeps the newest three. A symbolic link is backed up as a copy of its target when that can
    /// be read (else the link itself). Returns the new backup.
    @discardableResult
    static func backup(_ url: URL, now: Date = Date(), fileManager: FileManager = .default, prune: Bool = true) throws -> URL? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFLNK) else { return nil }
        // The engine's read rules (regular file, size limit, non-blocking): a link to a FIFO, a device or
        // a huge file must not hang or exhaust memory; the link itself is copied then.
        var linkTarget: Data?
        if kind == mode_t(S_IFLNK),
           case .data(let data)? = try? lhReadRegularFile(url.path, follow: true, maxBytes: LHPaths.maxConfigurationBytes) {
            linkTarget = data
        }
        let target = try writeBackup(of: url, now: now) { target in
            if let data = linkTarget { try data.write(to: target, options: .withoutOverwriting) }
            else { try fileManager.copyItem(at: url, to: target) }
        }
        if prune { pruneBackups(of: url, protecting: nil, fileManager: fileManager) }
        return target
    }

    /// Stores `data` (the file's bytes as just read under the preferences lock) as a new backup of `url`.
    /// Never prunes; the caller prunes once its save succeeded.
    @discardableResult
    static func backup(_ data: Data, of url: URL, now: Date = Date()) throws -> URL {
        try writeBackup(of: url, now: now) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// Picks the first unused backup name for `now` and creates it with `write`.
    private static func writeBackup(of url: URL, now: Date, _ write: (URL) throws -> Void) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")   // sortable and pruned by name across time-zone changes
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = url.lastPathComponent + backupInfix + formatter.string(from: now)
        for sequence in 0..<100 {
            let name = sequence == 0 ? base : base + "-" + (sequence < 10 ? "0" : "") + String(sequence)
            let target = url.deletingLastPathComponent().appendingPathComponent(name)
            var existing = stat()
            if lstat(target.path, &existing) == 0 { continue }   // never overwrite an earlier backup
            do {
                try write(target)
            } catch {
                if lstat(target.path, &existing) == 0 { continue }   // lost a race for this name
                throw error
            }
            return target
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST), userInfo: nil)
    }

    /// Keeps the newest `backupLimit` backups; `protecting` (the one being restored) is always kept
    /// and counts towards the limit.
    static func pruneBackups(of url: URL, protecting: URL?, fileManager: FileManager = .default) {
        let all = backups(of: url, fileManager: fileManager)
        var keep: [URL] = []
        if let protected = protecting?.standardizedFileURL, all.contains(where: { $0.standardizedFileURL == protected }) {
            keep.append(protected)
        }
        for backup in all where keep.count < backupLimit && !keep.contains(where: { $0.standardizedFileURL == backup.standardizedFileURL }) {
            keep.append(backup)
        }
        for backup in all where !keep.contains(where: { $0.standardizedFileURL == backup.standardizedFileURL }) {
            try? fileManager.removeItem(at: backup)
        }
    }

    /// Delete a single backup file (manual cleanup from the restore list). Never touches the live preference file.
    /// Returns whether the file was actually removed, so the caller can surface a failure instead of dropping the entry silently.
    static func deleteBackup(_ backup: URL, fileManager: FileManager = .default) -> Bool {
        let removed = (try? fileManager.removeItem(at: backup)) != nil
        if removed { forgetBackupNote(for: backup) }
        return removed
    }

    // MARK: Plugin notes (separate plist; read/written at the file layer so the backup snapshot does not
    // depend on the UI controller's in-memory cache)

    static let pluginNotesURL: URL = URL(fileURLWithPath:
        LHPaths.jailbreak("/var/mobile/Library/Preferences/org.coolstar.libhooker.configurator.notes.plist"))

    /// 当前落盘的全部插件备注（备份快照取用）。
    static var pluginNotes: [String: String] {
        (try? NSDictionary(contentsOf: pluginNotesURL) as? [String: String]) ?? [:]
    }

    /// 覆盖写回插件备注 plist（恢复备份快照时调用）。
    static func writePluginNotes(_ notes: [String: String]) {
        do {
            let dir = pluginNotesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
            let data = try PropertyListSerialization.data(fromPropertyList: notes, format: .binary, options: 0)
            try data.write(to: pluginNotesURL, options: .atomic)
        } catch {
            // 备注落盘失败不阻断主流程，下次编辑再写。
        }
    }

    // MARK: Backup notes (separate plist; never written into a backup that would restore over the config)

    /// 备注独立偏好文件：备份文件名 → 备注字符串。不写入引擎主偏好，也不进备份本体（恢复不会带回备注）。
    private static let backupNotesURL: URL = {
        let path = LHPaths.jailbreak("/var/mobile/Library/Preferences/org.coolstar.libhooker.configurator.backupnotes.plist")
        return URL(fileURLWithPath: path)
    }()

    private static var backupNotesCache: [String: String] = {
        (try? NSDictionary(contentsOf: backupNotesURL) as? [String: String]) ?? [:]
    }()

    /// 备份条目备注；无备注返回空串。
    static func backupNote(for backup: URL) -> String {
        backupNotesCache[backup.lastPathComponent] ?? ""
    }

    /// 写入/更新备注；传空串（或全空白）等于清除该条备注。
    static func setBackupNote(_ note: String, for backup: URL) {
        let key = backup.lastPathComponent
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { backupNotesCache.removeValue(forKey: key) }
        else { backupNotesCache[key] = trimmed }
        persistBackupNotes()
    }

    /// 备份被删除后清掉对应备注条目。
    private static func forgetBackupNote(for backup: URL) {
        backupNotesCache.removeValue(forKey: backup.lastPathComponent)
        persistBackupNotes()
    }

    private static func persistBackupNotes() {
        do {
            let dir = backupNotesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
            let data = try PropertyListSerialization.data(fromPropertyList: backupNotesCache, format: .binary, options: 0)
            try data.write(to: backupNotesURL, options: .atomic)
        } catch {
            // 备注落盘失败不影响备份/恢复主流程，下次编辑再写。
        }
    }

    /// The whole backed-up tree, validated as a dictionary; apply it with LHUserDefaults.update { _ in tree }.
    static func readBackup(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let tree = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSPropertyListReadCorruptError,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The libhooker preferences must contain a dictionary.", comment: "")])
        }
        return tree
    }
}
