//
//  AppExtensionCatalog.swift
//  libhooker configurator
//
//  App extensions (.appex) run as their own processes. The engine identifies them by
//  their own CFBundleIdentifier (injector.c process_context uses the main bundle), so a
//  bundles[<appex id>] record configures one extension independently of its host app.
//

import Foundation

struct AppExtensionInfo: Hashable {
    let bundle: String      // appex CFBundleIdentifier: the key under tweakconfigs.bundles
    let name: String
    let path: String        // LHPaths.logical(executable), display only (contains the container UUID)
    let point: String       // NSExtensionPointIdentifier / EXExtensionPointIdentifier
    let hostBundle: String
    let hostName: String

    var service: LaunchService {
        LaunchService(name: name, path: path, bundle: bundle, hostBundle: hostBundle,
                      hostName: hostName, extensionPoint: point)
    }
}

enum AppExtensionCatalog {
    /// LaunchServices first, then a scan of PlugIns/ and Extensions/ (iOS 16 ExtensionKit), de-duplicated by
    /// bundle id. Paths are the real ones LaunchServices returns (outside the jbroot for App Store apps), so
    /// LHPaths.jailbreak() is never applied; LHPaths.logical() is used for display only.
    static func extensions(ofApplication host: String, name hostName: String, bundleURL: URL?) -> [AppExtensionInfo] {
        guard !host.isEmpty else { return [] }
        var byID: [String: AppExtensionInfo] = [:]
        for url in LHApplicationExtensionURLs(host) {
            if let info = info(at: url, host: host, hostName: hostName) { byID[info.bundle] = info }
        }
        if let appURL = bundleURL ?? LHApplicationBundleURL(host) {
            for info in scan(appURL, host: host, hostName: hostName) where byID[info.bundle] == nil {
                byID[info.bundle] = info
            }
        }
        return byID.values.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.bundle < $1.bundle : order == .orderedAscending
        }
    }

    /// Resolves an extension bundle id found in the configuration to its host and display name.
    /// LaunchServices answers for registered PlugInKit extensions; otherwise only apps whose bundle id is a
    /// dotted prefix of the extension id are scanned (the App Store requires that prefix).
    static func resolve(_ identifier: String, installedApps: [LaunchService]) -> AppExtensionInfo? {
        if let host = LHExtensionContainingApplication(identifier),
           let app = installedApps.first(where: { $0.bundle == host }) {
            let found = extensions(ofApplication: host, name: app.name, bundleURL: LHApplicationBundleURL(host))
            if let info = found.first(where: { $0.bundle == identifier }) { return info }
        }
        let candidates = installedApps.filter { !$0.bundle.isEmpty && identifier.hasPrefix($0.bundle + ".") }
            .sorted { $0.bundle.count > $1.bundle.count }
        for app in candidates {
            guard let url = LHApplicationBundleURL(app.bundle) else { continue }
            if let info = scan(url, host: app.bundle, hostName: app.name).first(where: { $0.bundle == identifier }) {
                return info
            }
        }
        return nil
    }

    private static func scan(_ appURL: URL, host: String, hostName: String) -> [AppExtensionInfo] {
        var result: [AppExtensionInfo] = []
        for directory in ["PlugIns", "Extensions"] {
            let base = appURL.appendingPathComponent(directory, isDirectory: true)
            let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles])) ?? []
            for url in urls where url.pathExtension == "appex" {
                if let info = info(at: url, host: host, hostName: hostName) { result.append(info) }
            }
        }
        return result
    }

    /// Info.plist is read from the bundle directly, like LaunchServiceListView.appService.
    static func info(at url: URL, host: String, hostName: String) -> AppExtensionInfo? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let identifier = plist["CFBundleIdentifier"] as? String, !identifier.isEmpty, identifier != host,
              let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty else { return nil }
        let executableURL = url.appendingPathComponent(executable)
        guard FileManager.default.fileExists(atPath: executableURL.path) else { return nil }   // no code, no process
        let point = (plist["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
            ?? (plist["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String ?? ""
        guard point != "com.apple.watchkit" else { return nil }   // runs on the watch, not the phone
        let name = (plist["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (plist["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? executable
        return AppExtensionInfo(bundle: identifier, name: name, path: LHPaths.logical(executableURL.path),
                                point: point, hostBundle: host, hostName: hostName)
    }

    /// Localization key for an extension point, shown as the row subtitle.
    static func pointKey(_ point: String) -> String {
        switch point {
        case "com.apple.widgetkit-extension", "com.apple.widget-extension": return "Widget"
        case "com.apple.share-services": return "Share"
        case "com.apple.usernotifications.service": return "Notification Service"
        case "com.apple.usernotifications.content-extension": return "Notification Content"
        case "com.apple.keyboard-service": return "Keyboard"
        case "com.apple.intents-service", "com.apple.intents-ui-service", "com.apple.appintents-extension": return "Siri / Shortcuts"
        case "com.apple.fileprovider-nonui", "com.apple.fileprovider-ui": return "File Provider"
        case "com.apple.ui-services", "com.apple.services": return "Action"
        case "com.apple.photo-editing": return "Photo Editing"
        case "com.apple.broadcast-services-upload", "com.apple.broadcast-services-setupui": return "Broadcast"
        case "com.apple.callkit.call-directory": return "Call Directory"
        case "com.apple.Safari.content-blocker", "com.apple.Safari.web-extension": return "Safari"
        default:
            return point.hasPrefix("com.apple.networkextension") ? "VPN / Network" : "App Extension"
        }
    }

    static func pointSymbols(_ point: String) -> [String] {
        switch pointKey(point) {
        case "Widget": return ["square.grid.2x2.fill", "square.grid.2x2"]
        case "Share": return ["square.and.arrow.up.fill", "square.and.arrow.up"]
        case "Notification Service", "Notification Content": return ["bell.badge.fill", "bell.fill"]
        case "Keyboard": return ["keyboard.fill", "keyboard"]
        case "Siri / Shortcuts": return ["mic.fill", "waveform"]
        case "File Provider": return ["folder.fill", "folder"]
        case "VPN / Network": return ["network", "globe"]
        case "Safari": return ["safari.fill", "safari"]
        default: return ["puzzlepiece.extension.fill", "puzzlepiece.fill", "app.fill"]
        }
    }
}
