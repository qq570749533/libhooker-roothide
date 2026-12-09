//
//  AppExtensionListView.swift
//  libhooker configurator
//
//  1.6.0：某个 App 的扩展（PlugIns/*.appex、Extensions/*.appex）。每个扩展是独立进程，
//  点进去是与 App 相同的配置页；可以单独配置，也可以「跟随宿主 App」。
//

import UIKit

final class AppExtensionListView: BaseTableViewController {
    var host: LaunchService?
    var extensions: [AppExtensionInfo] = []
    private var summary = ConfigSummary.Snapshot()
    private enum Bulk { case followAll, resetAll }
    private let bulkRows: [Bulk] = [.followAll, .resetAll]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localizationKey: "App Plugins")
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(ProcessListCell.self, forCellReuseIdentifier: "ProcessListCell")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从配置页返回时状态是最新的。
        summary = ConfigSummary.Snapshot()
        tableView.reloadData()
        deselectSelectedRowAlongsideTransition()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? bulkRows.count : extensions.count
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ProcessListCell", for: indexPath) as! ProcessListCell
        cell.backgroundColor = ThemeManager.backgroundColour
        cell.textLabel?.font = LH.Font.rowTitle
        cell.detailTextLabel?.font = LH.Font.subtitle
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        if indexPath.section == 0 {
            let row = bulkRows[indexPath.row]
            cell.textLabel?.text = String(localizationKey: row == .followAll ? "All Follow Host"
                : (summary.mode == .allow ? "Remove All from Allowlist" : "Reset All to Default"))
            cell.textLabel?.textColor = row == .followAll ? .lhAccent : .systemRed
            cell.detailTextLabel?.text = nil
            cell.imageView?.image = row == .followAll ? SettingsIcon.make(["link", "arrow.triangle.branch"], tint: .brand)
                                                      : SettingsIcon.make(["arrow.counterclockwise"], tint: .danger)
            cell.accessoryType = .none
            cell.setChip(nil)
            return cell
        }
        let info = extensions[indexPath.row]
        let service = info.service
        cell.textLabel?.text = info.name
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.detailTextLabel?.text = String(localizationKey: AppExtensionCatalog.pointKey(info.point)) + " · " + info.bundle
        cell.imageView?.image = SettingsIcon.make(AppExtensionCatalog.pointSymbols(info.point), tint: .brand)
        cell.accessoryType = .disclosureIndicator
        cell.setChip(StatusChip.content(for: service, in: summary))
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return String(localizationKey: summary.mode == .allow
                ? "App extensions run as separate processes. In allowlist mode an extension without its own record loads no tweaks; it does not use the host app's configuration unless it follows the host."
                : "App extensions run as separate processes. Without its own record an extension uses the default configuration, not the host app's.")
        }
        return String(localizationKey: "Changes apply the next time the extension starts; widgets and keyboards may need a respring.")
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 {
            tableView.deselectRow(at: indexPath, animated: true)
            guard LHUserDefaults.standard.canWrite else { return }   // 设置读完之前不允许批量写
            bulkRows[indexPath.row] == .followAll ? confirmFollowAll() : confirmResetAll()
            return
        }
        let controller: ConfigViewController
        if #available(iOS 13.0, *) { controller = ConfigViewController(style: .insetGrouped) }
        else { controller = ConfigViewController(style: .grouped) }
        controller.launchService = extensions[indexPath.row].service
        navigationController?.pushViewController(controller, animated: true)
    }

    private func confirmFollowAll() {
        guard let host = host else { return }
        let alert = LHAlertController(title: String(localizationKey: "All Follow Host"),
                                      message: String(format: String(localizationKey: "All %d extensions will use the configuration of “%@”. Their own configurations will be replaced."),
                                                      extensions.count, host.name),
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Yes"), style: .default) { [weak self] _ in
            self?.apply(follow: true)
        })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func confirmResetAll() {
        let allowlist = summary.mode == .allow
        let alert = LHAlertController(title: String(localizationKey: allowlist ? "Remove All from Allowlist" : "Reset All to Default"),
                                      message: String(localizationKey: allowlist
                                        ? "Remove the records of all extensions of this app. In allowlist mode they will no longer load any tweaks."
                                        : "Remove the records of all extensions of this app. They will use the default configuration."),
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Yes"), style: .destructive) { [weak self] _ in
            self?.apply(follow: false)
        })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    /// 批量写入：一次排队、一次 synchronize()（一次原子写），与其它路径一样在锁内对最新文件、按这一页的模式改；
    /// 模式已在别处切换时跳过。移出白名单与单个「移出」相同（仍有启用的路径记录时写屏蔽记录盖住）。
    private func apply(follow: Bool) {
        let defaults = LHUserDefaults.standard
        guard defaults.canWrite else { return }
        let mode = summary.mode
        let targets = extensions
        defaults.updateActiveConfigs(in: mode) { configs in
            var configs = configs
            for info in targets where !info.bundle.isEmpty || !info.path.isEmpty {
                if follow {
                    configs = LHProcessConfiguration.setting(LHProcessConfiguration.followRecord(host: info.hostBundle),
                                                             in: configs, bundle: info.bundle, path: info.path)
                } else if mode == .allow {
                    configs = LHProcessConfiguration.removingFromAllowlist(configs, bundle: info.bundle, path: info.path)
                } else {
                    configs = LHProcessConfiguration.setting(nil, in: configs, bundle: info.bundle, path: info.path)
                }
            }
            return configs
        }
        let saved = defaults.synchronize()
        if !saved { showPreferenceError() }
        else if defaults.mode != mode { showModeChangedAlert() }
        else { Haptics.warning() }
        summary = ConfigSummary.Snapshot()
        UIView.transition(with: tableView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.tableView.reloadData() })
    }
}
