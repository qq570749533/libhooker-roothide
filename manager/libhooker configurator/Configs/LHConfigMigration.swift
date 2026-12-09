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

enum LHConfigMigration {
    static let blockedDefault: [String: Any] = LHConfigMigrationDefaults.blocked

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
                if follows || (LHStrict.bool(record["enableTweaks"]) ?? true) { destination[identifier] = record }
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

    /// Restores {enableTweaks: false} as the allowlist default (the "Repair" action).
    static func repairingAllowDefault() -> ([String: Any]) -> [String: Any] {
        return { root in
            guard LHConfigMode.current(in: root) == .allow else { return root }
            var root = root
            root["tweakconfigs"] = enforcingAllowDefault(root["tweakconfigs"] as? [String: Any] ?? [:])
            return root
        }
    }

    // MARK: Backups (org.coolstar.libhooker.plist.bak-yyyyMMdd-HHmmss, newest three kept)

    static let backupLimit = 3
    private static let backupInfix = ".bak-"

    static func backups(of url: URL, fileManager: FileManager = .default) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + backupInfix
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.count == prefix.count + 15 }
            .sorted(by: >)
            .map { directory.appendingPathComponent($0) }
    }

    /// Copies the current file (if any) next to itself and prunes older backups. Returns the new backup.
    @discardableResult
    static func backup(_ url: URL, now: Date = Date(), fileManager: FileManager = .default) throws -> URL? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")   // sortable and pruned by name across time-zone changes
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let target = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + backupInfix + formatter.string(from: now))
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        try fileManager.copyItem(at: url, to: target)
        for old in backups(of: url, fileManager: fileManager).dropFirst(backupLimit) { try? fileManager.removeItem(at: old) }
        return target
    }

    /// The whole backed-up tree, validated as a dictionary; apply it with LHUserDefaults.update { _ in tree }.
    static func readBackup(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let tree = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSPropertyListReadCorruptError,
                          userInfo: [NSLocalizedDescriptionKey: "The libhooker preferences must contain a dictionary."])
        }
        return tree
    }
}
