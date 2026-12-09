//
//  ConfigViewController.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//

import UIKit

struct TweakConfig {
    let name: String // Exact filename, including .dylib, is the engine key.
    var state: Bool
}

class ConfigViewController: UITableViewController {
    private var enableTweaks = true
    private var customConfig = false
    private var allowDeny = 1
    public var launchService: LaunchService?
    private var tweaksList: [TweakConfig] = []
    private var currentRecord: [String: Any] = [:]
    private var filenames: [String] = []
    private var tweakListError: String?
    private var preferencesReady = false
    private var loading = false
    private var refreshPending = false
    private var lastCompletedRefresh: TimeInterval = 0
    private var foregroundObserver: NSObjectProtocol?
    private let scanQueue = DispatchQueue(label: "libhooker.tweak-list", qos: .userInitiated)
    private let headerView = ProcessHeaderView(frame: CGRect(x: 0, y: 0, width: 320, height: 176))
    /// 顶栏小标题：头部离开后淡入。title 本身保留，给下一级页面的返回按钮用。
    private let titleLabel = UILabel()

    deinit {
        if let observer = foregroundObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        titleLabel.sizeToFit()
        view.setNeedsLayout()
        tableView.reloadData()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = launchService?.name
        navigationItem.largeTitleDisplayMode = .never
        if let service = launchService, !service.bundle.isEmpty || !service.path.isEmpty {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localizationKey: "Inherit"),
                                                               style: .plain, target: self,
                                                               action: #selector(useInheritedConfiguration))
        }
        if launchService != nil {
            // 1.5.6：头部居中显示大图标和名称，顶栏不重复标题。
            // 1.5.7：保留 title（返回按钮），用透明 titleView 隐藏，下滑离开头部后淡入。
            titleLabel.text = launchService?.name
            titleLabel.font = LHFont.scaled(17, .semibold, style: .headline)
            titleLabel.lhAdjustsFontForContentSize()
            titleLabel.textColor = ThemeManager.labelColour
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.sizeToFit()
            titleLabel.alpha = 0
            navigationItem.titleView = titleLabel
            tableView.tableHeaderView = headerView
            updateHeader()
        }
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(fetchFromPull), for: .valueChanged)
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded, self.view.window != nil,
                  self.navigationController?.topViewController === self else { return }
            self.fetch(force: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        fetch(force: false)
    }

    @objc private func fetchFromPull() {
        fetch(force: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        if !enableTweaks { return 1 }
        return customConfig ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return customConfig ? 2 : 1
        case 2: return tweaksList.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.isUserInteractionEnabled = preferencesReady && !loading
        cell.contentView.alpha = preferencesReady && !loading ? 1 : 0.5
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeaderToFit()
        updateTitleAlpha()
    }

    /// 表头高度按内容自适应（动态字体、长名称），宽度跟随表格。
    private func sizeHeaderToFit() {
        guard tableView.tableHeaderView === headerView else { return }
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let fitting = headerView.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                         withHorizontalFittingPriority: .required,
                                                         verticalFittingPriority: .fittingSizeLevel)
        let height = ceil(fitting.height)
        guard height > 0 else { return }
        if headerView.frame.width != width || abs(headerView.frame.height - height) > 0.5 {
            headerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
            tableView.tableHeaderView = headerView
        }
    }

    // iOS 17+ SDK 把 UITableViewController.scrollViewDidScroll 公开为 open，必须 override；
    // 旧系统上父类未必实现，先检查再调 super，避免 unrecognized selector。
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if UITableViewController.instancesRespond(to: #selector(UIScrollViewDelegate.scrollViewDidScroll(_:))) {
            super.scrollViewDidScroll(scrollView)
        }
        updateTitleAlpha()
    }

    /// 与首页相同：头部底边进入顶栏下 40pt 内时小标题从 0 淡入到 1。
    private func updateTitleAlpha() {
        guard navigationItem.titleView === titleLabel else { return }
        let headerBottom = headerView.frame.maxY - tableView.contentOffset.y - tableView.adjustedContentInset.top
        titleLabel.alpha = max(0, min(1, (40 - headerBottom) / 40))
    }

    private func updateHeader() {
        guard let service = launchService else { return }
        let text: String
        let color: UIColor
        if !enableTweaks {
            text = String(localizationKey: "Tweaks Off"); color = .systemRed
        } else if customConfig {
            text = String(localizationKey: allowDeny == 0 ? "Custom · Allow" : "Custom · Deny"); color = .lhAccent
        } else if service.bundle.isEmpty && service.path.isEmpty {
            text = String(localizationKey: "Default Configuration"); color = .systemGray
        } else if ConfigSummary.isCustomized(service) {
            text = String(localizationKey: "Customized"); color = .lhAccent
        } else {
            text = String(localizationKey: "Inherited"); color = .systemGray
        }
        headerView.configure(service: service, badgeText: text, badgeColor: color)
        view.setNeedsLayout()
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 2, !tweaksList.isEmpty else { return nil }
        let selected = tweaksList.filter { $0.state }.count
        return String(format: String(localizationKey: "Tweaks · %d/%d selected"), selected, tweaksList.count)
    }

    @objc private func enablePressed(sender: UISwitch) {
        guard preferencesReady && !loading else { return }
        enableTweaks = sender.isOn
        save()
    }

    @objc private func overrideConfigPressed(sender: UISwitch) {
        guard preferencesReady && !loading else { return }
        customConfig = sender.isOn
        save()
    }

    @objc private func useInheritedConfiguration() {
        guard preferencesReady && !loading, let service = launchService else { return }
        let alert = UIAlertController(title: String(localizationKey: "Use Inherited Configuration"),
                                      message: String(localizationKey: "Remove this process override and use the next matching path or default record."),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Yes"), style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            let defaults = LHUserDefaults.standard
            defaults.setProcessConfiguration(nil, bundle: service.bundle, path: service.path)
            if !defaults.synchronize() { self.showPreferenceError() }
            self.applySnapshot()
            self.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = SettingsSwitchTableViewCell()
            cell.textLabel?.text = String(localizationKey: "Enable Tweaks")
            cell.imageView?.image = SettingsIcon.make(["bolt.fill"], color: .systemGreen)
            cell.textLabel?.textColor = ThemeManager.labelColour
            cell.backgroundColor = ThemeManager.backgroundColour
            cell.control.isOn = enableTweaks
            cell.control.addTarget(self, action: #selector(enablePressed(sender:)), for: .valueChanged)
            return cell
        }
        if indexPath.section == 1 {
            if indexPath.row == 0 {
                let cell = SettingsSwitchTableViewCell()
                cell.textLabel?.text = String(localizationKey: "Custom Tweak Selection")
                cell.imageView?.image = SettingsIcon.make(["checklist", "list.bullet"], color: .systemBlue)
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                cell.control.isOn = customConfig
                cell.control.addTarget(self, action: #selector(overrideConfigPressed(sender:)), for: .valueChanged)
                return cell
            }
            let cell = SegmentedCell()
            cell.keys = [String(localizationKey: "Allow (0)"), String(localizationKey: "Deny (1)")]
            cell.segment.selectedSegmentIndex = min(max(allowDeny, 0), 1)
            cell.backgroundColor = ThemeManager.backgroundColour
            cell.saveFunc = { [weak self] index in
                guard let self = self, self.preferencesReady && !self.loading, (0...1).contains(index) else { return }
                self.allowDeny = index
                self.save()
            }
            return cell
        }
        let cell = ConfigSwitch()
        let tweak = tweaksList[indexPath.row]
        cell.textLabel?.text = tweak.name.hasSuffix(".dylib") ? String(tweak.name.dropLast(6)) : tweak.name
        cell.imageView?.image = SettingsIcon.make(["puzzlepiece.extension.fill", "puzzlepiece.fill", "cube.fill"],
                                                  color: tweak.state ? .systemPurple : .systemGray)
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.textLabel?.adjustsFontSizeToFitWidth = true
        cell.control.isOn = tweak.state
        cell.backgroundColor = ThemeManager.backgroundColour
        cell.saveFunc = { [weak self] state in
            guard let self = self, self.preferencesReady && !self.loading,
                  let index = self.tweaksList.firstIndex(where: { $0.name == tweak.name }) else { return }
            self.tweaksList[index].state = state
            self.save()
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0:
            if loading { return String(localizationKey: "Loading settings…") }
            if let error = LHUserDefaults.standard.lastError {
                return String(localizationKey: "Pull to refresh and retry reading settings.") + "\n" + error.localizedDescription
            }
            return String(localizationKey: "Disabling tweaks skips all tweaks in this process. A process override replaces the whole record: bundle, then executable path, then default, then built-in settings. Restart the target app or respring SpringBoard to apply changes.")
        case 1:
            var help = String(localizationKey: "With custom selection off, only the tweak's existing Filter applies. With it on, Allow (0) permits only selected tweaks; Deny (1) blocks selected tweaks. Filters still apply in both modes.")
            if let error = tweakListError { help += "\n\n" + error }
            return help
        case 2:
            return tweaksList.isEmpty ? String(localizationKey: "No tweak dylibs were found. An empty Allow list permits no tweaks.") : nil
        default: return nil
        }
    }

    // 两路磁盘读取都离开主线程；仅在首次读取期间禁用编辑，之后反复进入不再重排导航栏。
    private func fetch(force: Bool) {
        guard !loading else { refreshPending = true; return }
        let now = Date().timeIntervalSince1970
        if !force, preferencesReady, now - lastCompletedRefresh < 2 { return }
        loading = true
        var remaining = 2
        let finished: () -> Void = { [weak self] in
            remaining -= 1
            guard remaining == 0, let self = self else { return }
            self.loading = false
            self.lastCompletedRefresh = Date().timeIntervalSince1970
            if self.refreshPending {
                self.refreshPending = false
                // 补跑必须真正执行：force: false 会被 2 秒节流吞掉，列表停在旧状态、下拉指示器一直转。
                self.fetch(force: true)
                return
            }
            self.navigationItem.rightBarButtonItem?.isEnabled = self.preferencesReady
            self.refreshControl?.endRefreshing()
            self.applySnapshot()
            self.tableView.reloadData()
        }
        LHUserDefaults.standard.reloadAsync { [weak self] success in
            if success { self?.preferencesReady = true }
            finished()
        }
        let path = LHPaths.jailbreak("/usr/lib/TweakInject")
        scanQueue.async {
            #if targetEnvironment(simulator)
            let result: Result<[String], Error> = .success(["Test1.dylib", "Test2.dylib"])
            #else
            let result = Result { try FileManager.default.contentsOfDirectory(atPath: path) }
            #endif
            DispatchQueue.main.async { [weak self] in
                if let self = self {
                    switch result {
                    case .success(let names):
                        self.filenames = names.filter(LHProcessConfiguration.isTweakFilename)
                        self.tweakListError = nil
                    case .failure(let error):
                        self.tweakListError = String(localizationKey: "Could not read the installed tweak list:") + " " + error.localizedDescription
                    }
                }
                finished()
            }
        }
    }

    private func applySnapshot() {
        let configs = LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:]
        if let service = launchService {
            currentRecord = LHProcessConfiguration.record(in: configs, bundle: service.bundle, path: service.path) ?? [:]
        } else { currentRecord = [:] }
        enableTweaks = currentRecord["enableTweaks"] as? Bool ?? true
        customConfig = currentRecord["customConfig"] as? Bool ?? false
        allowDeny = (currentRecord["allowDeny"] as? Int) == 0 ? 0 : 1
        // Keep saved entries for temporarily uninstalled tweaks, including on scan failures.
        var tweaks = (currentRecord["tweakConfigs"] as? [String: Bool] ?? [:])
            .filter { LHProcessConfiguration.isTweakFilename($0.key) }
        for filename in filenames where tweaks[filename] == nil { tweaks[filename] = false }
        tweaksList = tweaks.map { TweakConfig(name: $0.key, state: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if isViewLoaded { updateHeader() }
    }

    private func save() {
        guard preferencesReady && !loading, let service = launchService else { return }
        var record = currentRecord
        record["enableTweaks"] = enableTweaks
        record["customConfig"] = customConfig
        record["allowDeny"] = allowDeny // 0 = Allow selected only; 1 = Deny selected.
        record["tweakConfigs"] = Dictionary(uniqueKeysWithValues: tweaksList.map { ($0.name, $0.state) })
        let defaults = LHUserDefaults.standard
        defaults.setProcessConfiguration(record, bundle: service.bundle, path: service.path)
        let saved = defaults.synchronize()
        if !saved { showPreferenceError() }
        applySnapshot() // No directory re-scan or second disk read after saving/resetting.
        // 1.5.8：不再整表 reloadData（会重建刚被拨动的开关，系统滑动动画被打断）；只做增删分区/行并就地更新。
        applyStateInPlace()
        if !saved {
            // 失败时开关已带动画拨回；动画结束后再整表刷新一次，让分区脚注显示错误信息。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.tableView.reloadData() }
        }
    }

    private func sectionCount(enable: Bool, custom: Bool) -> Int { !enable ? 1 : (custom ? 3 : 2) }

    /// 1.5.8：保存后就地同步界面。结构变化（总开关、自定义选择）用分区/行的插入删除动画；
    /// 已显示的开关/分段控件仅在值不同时 setOn(_, animated: true)，正被拖动的开关不覆盖；
    /// 同时更新插件图标颜色、「已选 n/m」分区标题和头部徽章（applySnapshot 已调用 updateHeader）。
    private func applyStateInPlace() {
        guard isViewLoaded else { return }
        // 表格当前显示的结构即保存前的状态（enableTweaks 等已在回调里改成新值）。
        let oldCount = tableView.numberOfSections
        let oldEnable = oldCount > 1
        let oldCustom = oldCount > 1 && tableView.numberOfRows(inSection: 1) == 2
        let newCount = sectionCount(enable: enableTweaks, custom: customConfig)
        guard oldCount == sectionCount(enable: oldEnable, custom: oldCustom),
              oldCount < 3 || newCount < 3 || tableView.numberOfRows(inSection: 2) == tweaksList.count else {
            tableView.reloadData()
            return
        }
        if oldCount != newCount {
            tableView.beginUpdates()
            if oldEnable != enableTweaks {
                if enableTweaks { tableView.insertSections(IndexSet(1..<newCount), with: .fade) }
                else { tableView.deleteSections(IndexSet(1..<oldCount), with: .fade) }
            } else if customConfig {
                tableView.insertRows(at: [IndexPath(row: 1, section: 1)], with: .fade)
                tableView.insertSections(IndexSet(integer: 2), with: .fade)
            } else {
                tableView.deleteRows(at: [IndexPath(row: 1, section: 1)], with: .fade)
                tableView.deleteSections(IndexSet(integer: 2), with: .fade)
            }
            tableView.endUpdates()
        }
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard let cell = tableView.cellForRow(at: indexPath) else { continue }
            switch (indexPath.section, indexPath.row) {
            case (0, 0): (cell as? SettingsSwitchTableViewCell)?.control.lhSetOn(enableTweaks)
            case (1, 0): (cell as? SettingsSwitchTableViewCell)?.control.lhSetOn(customConfig)
            case (1, 1):
                if let segment = (cell as? SegmentedCell)?.segment, segment.selectedSegmentIndex != allowDeny {
                    segment.selectedSegmentIndex = allowDeny
                }
            case (2, let row) where row < tweaksList.count:
                guard let switchCell = cell as? ConfigSwitch else { continue }
                let state = tweaksList[row].state
                switchCell.control.lhSetOn(state)
                switchCell.imageView?.image = SettingsIcon.make(["puzzlepiece.extension.fill", "puzzlepiece.fill", "cube.fill"],
                                                          color: state ? .systemPurple : .systemGray)
            default: break
            }
        }
        if numberOfSections(in: tableView) > 2, let header = tableView.headerView(forSection: 2),
           let title = self.tableView(tableView, titleForHeaderInSection: 2) {
            header.lhSetTitle(title)
        }
    }
}

extension UISwitch {
    /// 1.5.8：值相同不动；用户正在拖动时不覆盖；否则用系统滑动动画切换。
    func lhSetOn(_ value: Bool) {
        guard isOn != value, !isTracking else { return }
        setOn(value, animated: window != nil)
    }
}

extension UITableViewHeaderFooterView {
    /// 就地改分区标题文字，沿用系统已有的大小写与样式。
    func lhSetTitle(_ title: String) {
        if #available(iOS 14.0, *), var config = contentConfiguration as? UIListContentConfiguration {
            config.text = title
            contentConfiguration = config
            return
        }
        guard let label = textLabel else { return }
        let current = label.text ?? ""
        label.text = (!current.isEmpty && current == current.uppercased() && title != title.uppercased()) ? title.uppercased() : title
        setNeedsLayout()
    }
}
