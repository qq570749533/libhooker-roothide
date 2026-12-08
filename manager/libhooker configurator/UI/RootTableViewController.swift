//
//  RootTableViewController.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//

import UIKit

class RootTableViewController: BaseTableViewController {
    // 分组：0 状态卡；1 快捷开关；2 进程配置（含默认配置）；3 重置（单独一张危险操作卡）。
    private enum GlobalRow { case tweaks, oldABI, web, compatibility }
    private var globalRows: [GlobalRow] {
        #if LHC_ROOTHIDE
        return [.tweaks, .web]
        #else
        return Self.showOldABI ? [.tweaks, .oldABI, .web, .compatibility] : [.tweaks, .web, .compatibility]
        #endif
    }
    private let statusHeader = LHStatusHeaderView()
    private var settingsObserver: NSObjectProtocol?
    private var preferencesReady = false
    private var refreshing = false
    private var refreshPending = false
    private var lastCompletedRefresh: TimeInterval = 0
    private var foregroundObserver: NSObjectProtocol?

    deinit {
        if let observer = foregroundObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = settingsObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localizationKey: "libhooker")
        navigationItem.largeTitleDisplayMode = .automatic
        #if LHC_ROOTHIDE
        // 改完即存，不再需要"应用"按钮；待生效提示由底部横幅给出。
        tableView.tableHeaderView = statusHeader
        settingsObserver = NotificationCenter.default.addObserver(forName: Notification.Name("tweaksEnabled"),
                                                                  object: nil, queue: .main) { [weak self] _ in
            self?.updateStatusHeader()
        }
        #else
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localizationKey: "Apply"), style: .done,
                                                            target: self, action: #selector(showAlert(_:)))
        #endif
        #if !LHC_ROOTHIDE
        DeviceInfo.shared.loadRemoteJailbreakData {
            DispatchQueue.main.async { self.tableView.reloadData() }
        }
        #endif
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refreshFromPull), for: .valueChanged)
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded, self.view.window != nil,
                  self.navigationController?.topViewController === self else { return }
            self.refreshContent(force: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshContent(force: false)
    }

    @objc private func refreshFromPull() {
        refreshContent(force: true)
    }

    // 反复进出页面时不再重排导航栏：去掉 prompt 横幅，也不再先清空表格。
    private func refreshContent(force: Bool) {
        guard !refreshing else { refreshPending = true; return }
        let now = Date().timeIntervalSince1970
        if !force, preferencesReady, now - lastCompletedRefresh < 2 { return }
        refreshing = true
        var remaining = 2
        let finished: () -> Void = { [weak self] in
            remaining -= 1
            guard remaining == 0, let self = self else { return }
            self.refreshing = false
            self.lastCompletedRefresh = Date().timeIntervalSince1970
            if self.refreshPending {
                // A request that arrived mid-refresh must actually run; with force: false the
                // two-second throttle would return at once and leave the spinner and table stale.
                self.refreshPending = false
                self.refreshContent(force: true)
                return
            }
            self.refreshControl?.endRefreshing()
            self.updateStatusHeader()
            self.tableView.reloadData()
        }
        DeviceInfo.shared.refreshPackagesList(completion: finished)
        LHUserDefaults.standard.reloadAsync { [weak self] success in
            if success { self?.preferencesReady = true }
            finished()
        }
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        indexPath.section == 0 ? UITableView.automaticDimension : LHStyle.rowHeight
    }

    private func needsPreferences(_ indexPath: IndexPath) -> Bool {
        indexPath.section == 1 || indexPath.section == 3 || (indexPath.section == 2 && indexPath.row == 3)
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        super.tableView(tableView, willDisplay: cell, forRowAt: indexPath)
        let enabled = !needsPreferences(indexPath) || preferencesReady
        cell.isUserInteractionEnabled = enabled
        cell.contentView.alpha = enabled ? 1 : 0.5
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        #if LHC_ROOTHIDE
        sizeStatusHeader()
        #endif
    }

    private func sizeStatusHeader() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let height = statusHeader.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                          withHorizontalFittingPriority: .required,
                                                          verticalFittingPriority: .fittingSizeLevel).height
        if statusHeader.frame.width != width || statusHeader.frame.height != height {
            statusHeader.frame = CGRect(x: 0, y: 0, width: width, height: height)
            tableView.tableHeaderView = statusHeader
        }
    }

    private func updateStatusHeader() {
        #if LHC_ROOTHIDE
        let state: LHStatusHeaderView.State
        if !preferencesReady { state = .loading }
        else if PendingRestart.shared.scope != .none { state = .pending }
        else { state = LHUserDefaults.standard.bool(forKey: "tweaksEnabled") ? .active : .paused }
        statusHeader.update(state: state)
        sizeStatusHeader()
        #endif
    }

    override func pendingRestartDidChange() {
        super.pendingRestartDidChange()
        updateStatusHeader()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        tableView.reloadData()
    }

    @objc private func showAlert(_ sender: Any) {
        #if LHC_ROOTHIDE
        let alert = UIAlertController(title: String(localizationKey: "Apply Changes"),
                                      message: String(localizationKey: "Settings are saved when edited. Restart the target app to apply them. For SpringBoard, respring. For a userspace reboot, use Dopamine. Running processes do not reload these settings live."),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Ok"), style: .default))
        #else
        let alert = UIAlertController(title: String(localizationKey: "Apply Changes"), message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Respring"), style: .default) { _ in respring() })
        alert.addAction(UIAlertAction(title: userspaceRebootSupported() ? String(localizationKey: "Reboot Userspace") : String(localizationKey: "ldRestart"),
                                      style: .destructive) { _ in userspaceReboot() })
        alert.addAction(UIAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        alert.popoverPresentationController?.barButtonItem = sender as? UIBarButtonItem
        #endif
        present(alert, animated: true)
    }

    #if !LHC_ROOTHIDE
    private static var showOldABI: Bool = {
        if #available(iOS 14.5, *) {
            var subtype: cpu_subtype_t = 0
            var length = MemoryLayout<cpu_subtype_t>.size
            sysctlbyname("hw.cpusubtype", &subtype, &length, nil, 0)
            return subtype == CPU_SUBTYPE_ARM64E
        }
        return false
    }()
    #endif

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return globalRows.count
        case 2: return 4
        case 3: return 1
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "StatusCard") as? StatusCardCell
                ?? StatusCardCell(style: .default, reuseIdentifier: "StatusCard")
            cell.backgroundColor = ThemeManager.backgroundColour
            cell.update(version: DeviceInfo.shared.libhookerVersion(), jailbreak: DeviceInfo.shared.getJailbreakName(),
                        iOS: DeviceInfo.shared.iOSVersion())
            return cell
        }
        if indexPath.section == 1 {
            switch globalRows[indexPath.row] {
            case .tweaks:
                #if LHC_ROOTHIDE
                let cell = SettingsSwitchTableViewCell()
                cell.defaultKey = "tweaksEnabled"
                #else
                let cell = TweaksEnabledSwitch()
                #endif
                cell.textLabel?.text = String(localizationKey: "Tweaks")
                cell.textLabel?.font = LHStyle.titleFont()
                cell.imageView?.image = LHStyle.icon("puzzlepiece.extension.fill", color: .systemGreen)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .web:
                let cell = SettingsSwitchTableViewCell()
                cell.textLabel?.text = String(localizationKey: "Allow tweaks in webpages")
                cell.textLabel?.font = LHStyle.titleFont()
                cell.imageView?.image = LHStyle.icon("safari.fill", color: .systemBlue)
                cell.defaultKey = "webProcessTweaks"
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .oldABI:
                #if !LHC_ROOTHIDE
                let cell = OldABIEnabledSwitch()
                cell.textLabel?.text = String(localizationKey: "Old ABI Patch")
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
                #else
                return UITableViewCell()
                #endif
            case .compatibility:
                let cell = reusableCell(withStyle: .default, reuseIdentifier: "DefaultCell")
                cell.textLabel?.text = String(localizationKey: "Tweak Compatibility")
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.textLabel?.font = LHStyle.titleFont()
                cell.imageView?.image = LHStyle.icon("checkmark.seal.fill", color: LHStyle.teal)
                cell.accessoryType = .disclosureIndicator
                return cell
            }
        }
        if indexPath.section == 3 {
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "ResetCell")
            cell.textLabel?.text = String(localizationKey: "Reset Configuration")
            cell.textLabel?.textColor = .systemRed
            cell.textLabel?.font = LHStyle.titleFont()
            cell.textLabel?.textAlignment = .center
            cell.accessoryType = .none
            return cell
        }
        let rows: [(String, String, UIColor)] = [
            ("SpringBoard", "house.fill", LHStyle.indigo),
            ("Applications", "square.grid.2x2.fill", .systemBlue),
            ("Daemons", "gearshape.2.fill", .systemGray),
            ("Default Configuration", "slider.horizontal.3", .systemOrange),
        ]
        let row = rows[indexPath.row]
        let cell = reusableCell(withStyle: .subtitle, reuseIdentifier: "ProcessCell")
        cell.textLabel?.text = String(localizationKey: row.0)
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.textLabel?.font = LHStyle.titleFont()
        cell.detailTextLabel?.text = indexPath.row == 3 ? String(localizationKey: "Processes without their own settings") : nil
        cell.detailTextLabel?.textColor = ThemeManager.secondaryLabelColour
        cell.detailTextLabel?.font = .systemFont(ofSize: 13)
        cell.imageView?.image = LHStyle.icon(row.1, color: row.2)
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: return String(localizationKey: "Global Configuration")
        case 2: return String(localizationKey: "Process Configuration")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0, let error = DeviceInfo.shared.packagesListError {
            return String(localizationKey: "Could not refresh package versions:") + " " + error.localizedDescription
        }
        if section == 1, let error = LHUserDefaults.standard.lastError {
            return String(localizationKey: "Pull to refresh and retry reading settings.") + "\n" + error.localizedDescription
        }
        #if LHC_ROOTHIDE
        if section == 1 {
            return String(localizationKey: "The global Tweaks switch disables all tweak injection. Webpage tweaks also require this switch. Changes take effect when each process restarts.")
        }
        #endif
        return nil
    }

    private func showConfiguration(for service: LaunchService) {
        let controller: ConfigViewController
        if #available(iOS 13.0, *) { controller = ConfigViewController(style: .insetGrouped) }
        else { controller = ConfigViewController(style: .grouped) }
        controller.launchService = service
        navigationController?.pushViewController(controller, animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 { return }
        if needsPreferences(indexPath) && !preferencesReady { return }
        if indexPath.section == 3 { confirmReset(); return }
        if indexPath.section == 1 {
            switch globalRows[indexPath.row] {
            case .compatibility:
                #if !LHC_ROOTHIDE
                let controller: TweakCompatibilityList
                if #available(iOS 13.0, *) { controller = TweakCompatibilityList(style: .insetGrouped) }
                else { controller = TweakCompatibilityList(style: .grouped) }
                navigationController?.pushViewController(controller, animated: true)
                #endif
            default: break
            }
            return
        }
        if indexPath.row == 3 { showConfiguration(for: .empty); return }
        if indexPath.row == 0 { showConfiguration(for: .SpringBoard); return }
        let controller: LaunchServiceListView
        if #available(iOS 13.0, *) { controller = LaunchServiceListView(style: .insetGrouped) }
        else { controller = LaunchServiceListView(style: .grouped) }
        controller.serviceFilter = indexPath.row == 1 ? .apps : .daemons
        navigationController?.pushViewController(controller, animated: true)
    }

    private func confirmReset() {
                let alert = UIAlertController(title: String(localizationKey: "Reset Configuration"),
                                              message: String(localizationKey: "Tweak configurations for all processes will be reset"),
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localizationKey: "Yes"), style: .destructive) { _ in
                    LHUserDefaults.standard.set(nil, forKey: "tweakconfigs")
                    #if !LHC_ROOTHIDE
                    LHUserDefaults.standard.set(nil, forKey: "memPrefs")
                    #endif
                    if LHUserDefaults.standard.synchronize() {
                        // synchronize already publishes the saved snapshot; no second disk read.
                        PendingRestart.shared.note(.all)
                        self.tableView.reloadData()
                    } else {
                        self.showPreferenceError()
                    }
                })
                alert.addAction(UIAlertAction(title: String(localizationKey: "No"), style: .cancel))
                present(alert, animated: true)
    }
}

extension UIViewController {
    func showPreferenceError() {
        let detail = LHUserDefaults.standard.lastError?.localizedDescription ?? String(localizationKey: "Unknown error")
        let alert = UIAlertController(title: String(localizationKey: "Could Not Save or Read Settings"),
                                      message: String(localizationKey: "Settings could not be read or saved. Check the preference file's permissions or contents, then try again. Failed edits are reverted.") + "\n\n" + detail,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Ok"), style: .default))
        present(alert, animated: true)
    }
}

class BaseTableViewController: UITableViewController {
    private var pendingObserver: NSObjectProtocol?

    deinit {
        if let observer = pendingObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        LHStyle.style(tableView)
        tableView.estimatedRowHeight = LHStyle.rowHeight
        pendingObserver = NotificationCenter.default.addObserver(forName: PendingRestart.didChange, object: nil,
                                                                 queue: .main) { [weak self] _ in
            self?.pendingRestartDidChange()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        LHRestartBanner.attach(to: navigationController)
        pendingRestartDidChange()
    }

    /// 横幅出现时给列表底部留出位置，避免挡住最后一行。
    func pendingRestartDidChange() {
        let bottom: CGFloat = PendingRestart.shared.scope == .none ? 0 : LHRestartBanner.reservedHeight
        if tableView.contentInset.bottom != bottom {
            tableView.contentInset.bottom = bottom
            tableView.scrollIndicatorInsets.bottom = bottom
        }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        LHStyle.round(cell, in: tableView, at: indexPath)
    }

    func reusableCell(withStyle style: UITableViewCell.CellStyle, reuseIdentifier: String) -> UITableViewCell {
        reusableCell(withStyle: style, reuseIdentifier: reuseIdentifier, cellClass: UITableViewCell.self)
    }

    func reusableCell(withStyle style: UITableViewCell.CellStyle, reuseIdentifier: String, cellClass: AnyClass) -> UITableViewCell {
        var cell = tableView.dequeueReusableCell(withIdentifier: reuseIdentifier)
        if cell == nil {
            let type = cellClass as? UITableViewCell.Type ?? UITableViewCell.self
            cell = type.init(style: style, reuseIdentifier: reuseIdentifier)
            cell?.selectionStyle = .gray
            if let cell = cell { LHStyle.prepare(cell) }
        }
        cell?.backgroundColor = ThemeManager.backgroundColour
        return cell ?? UITableViewCell()
    }
}
