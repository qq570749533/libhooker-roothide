//
//  RootTableViewController.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//

import UIKit

class RootTableViewController: BaseTableViewController {
    private enum GlobalRow { case tweaks, oldABI, web, compatibility, defaults, restore, backup, reset, repairFile }
    private var globalRows: [GlobalRow] {
        #if LHC_ROOTHIDE
        return [.tweaks]   // 1.5.6：插件与网页插件合成一行两个开关卡片
        #else
        return Self.showOldABI ? [.tweaks, .oldABI, .web, .compatibility, .defaults, .reset]
                               : [.tweaks, .web, .compatibility, .defaults, .reset]
        #endif
    }
    #if LHC_ROOTHIDE
    /// 1.6.0：注入端忽略配置文件（符号链接、非普通文件、超过 4 MiB、不是字典 plist）时，多一行「修复配置文件」。
    /// 存成属性，只在 reloadData 之前（reloadTableRows）按当前状态刷新，行数在两次 reload 之间不会变。
    private var moreRows: [GlobalRow] = [.defaults, .backup, .restore, .reset]
    private let moreSection = 3
    #else
    private let moreRows: [GlobalRow] = []
    private let moreSection = -1
    #endif
    /// Refreshes the cached row lists, then reloads (the only way the table is reloaded here).
    private func reloadTableRows() {
        #if LHC_ROOTHIDE
        let rows: [GlobalRow] = [.defaults, .backup, .restore, .reset]
        moreRows = LHUserDefaults.standard.problem != nil ? [.repairFile] + rows : rows
        #endif
        tableView.reloadData()
    }
    /// 1.6.0：黑/白名单切换在左上角（与右上角「作者」对称），切换写入期间不可操作。
    private var modeSwitchInFlight = false
    private var modeItem: UIBarButtonItem?
    private var creditsItem: UIBarButtonItem?
    /// 头图滑到左右上角按钮下面时按钮淡出，顶栏背景出现后再按同一进度淡回（见 updateScrollChrome）。
    private var barButtonAlpha: CGFloat = 1
    private let titleLabel = UILabel()
    /// 1.5.9：titleView 换成透明容器，标题 alpha 设在容器里的 label 上。导航栏在 push/pop（含侧滑返回、
    /// 取消侧滑）时会自己把 titleView 的 alpha 动画到 1，直接淡 titleView 会被系统改回来，标题就忽闪。
    private let titleContainer = UIView()
    /// 顶栏背景与小标题共用的淡入进度（0 = 透明，1 = 不透明）。
    private var barProgress: CGFloat = 0
    private var transparentAppearanceSet = false
    private let barBackdrop = UIView()
    private let barHairline = UIView()
    private var barBackdropVisible = false
    private var preferencesReady = false
    private var refreshing = false
    private var refreshPending = false
    private var lastCompletedRefresh: TimeInterval = 0
    private var foregroundObserver: NSObjectProtocol?

    private var tweaksObserver: NSObjectProtocol?

    deinit {
        if let observer = foregroundObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = tweaksObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localizationKey: "libhooker")
        #if LHC_ROOTHIDE
        // 1.5.6：首页不显示大标题（头图已有名字）；顶栏透明，头图滑出后淡入小标题。
        navigationItem.largeTitleDisplayMode = .never
        titleLabel.text = "libhooker"
        titleLabel.font = LHFont.scaled(17, .semibold, style: .headline)
        titleLabel.lhAdjustsFontForContentSize()
        titleLabel.textColor = ThemeManager.labelColour
        titleLabel.sizeToFit()
        titleLabel.alpha = 0
        titleLabel.frame.origin = .zero
        titleContainer.frame = titleLabel.frame
        titleContainer.addSubview(titleLabel)
        navigationItem.titleView = titleContainer
        // 1.5.7：iOS 13/14 的 scrollEdgeAppearance 只对大标题生效，所以 standard/compact/scrollEdge
        // 全部由 updateScrollChrome() 按同一进度插值；iOS 12 保持系统默认顶栏（降级）。
        updateScrollChrome()
        #endif
        tweaksObserver = NotificationCenter.default.addObserver(forName: Notification.Name("tweaksEnabled"),
                                                                object: nil, queue: .main) { [weak self] _ in
            // 1.5.8：开关保存后只更新头图状态胶囊，不再 reloadRows（它在 performWithoutAnimation 里同步触发整表
            // 布局，正在滑动的 UISwitch 被无动画地重新布局，看起来"生硬"）。
            guard let self = self, self.isViewLoaded else { return }
            self.updateHeroStatus()
        }
        #if !LHC_ROOTHIDE
        navigationItem.largeTitleDisplayMode = .automatic
        #endif
        // 1.5.8：右上角「应用」改为「作者」（roothide 的「设置已自动保存」提示无实际作用，已删除）；
        // 非 roothide 构建仍需要注销/重启用户空间动作表，「应用」保留在右侧，「作者」放左侧。
        let creditsItem: UIBarButtonItem
        if #available(iOS 13.0, *), let icon = ["person.2.circle", "person.2"].lazy.compactMap({
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        }).first {
            creditsItem = UIBarButtonItem(image: icon, style: .plain, target: self, action: #selector(showCredits))
            creditsItem.tintColor = .lhAccent
        } else {
            creditsItem = UIBarButtonItem(title: String(localizationKey: "Credits"), style: .plain,
                                          target: self, action: #selector(showCredits))
        }
        creditsItem.accessibilityLabel = String(localizationKey: "Credits")
        self.creditsItem = creditsItem
        #if LHC_ROOTHIDE
        navigationItem.rightBarButtonItem = creditsItem
        installModeItem()
        #else
        navigationItem.leftBarButtonItem = creditsItem
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localizationKey: "Apply"), style: .done,
                                                            target: self, action: #selector(showAlert(_:)))
        DeviceInfo.shared.loadRemoteJailbreakData {
            DispatchQueue.main.async { self.reloadTableRows() }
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
        deselectSelectedRowAlongsideTransition()
        #if LHC_ROOTHIDE
        installBarBackdrop()
        setBarBackdropVisible(true)
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        #if LHC_ROOTHIDE
        setBarBackdropVisible(false)
        #endif
    }

    // 1.5.8：刷新推迟到 viewDidAppear，侧滑返回进行到一半时不再整表刷新（取消侧滑也不闪）。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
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
            // 1.6.1：兜底清理历史超量备份（累积超过上限的旧备份一并删到最新 3 份）。
            LHConfigMigration.pruneBackups(of: LHPaths.preferencesURL(), protecting: nil)
            self.reloadTableRows()
        }
        DeviceInfo.shared.refreshPackagesList(completion: finished)
        LHUserDefaults.standard.reloadAsync { [weak self] success in
            if success { self?.preferencesReady = true }
            #if LHC_ROOTHIDE
            self?.updateModeItem()
            #endif
            finished()
        }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let enabled = ((indexPath.section != 1 && indexPath.section != moreSection) || preferencesReady) &&
            true
        cell.isUserInteractionEnabled = enabled
        cell.contentView.alpha = enabled ? 1 : 0.5
        if cell is StatusHeroCell || cell is ToggleTilesCell {
            cell.backgroundColor = .clear
            cell.backgroundView = nil
            return
        }
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
    }

    // iOS 17+ SDK 把 UITableViewController.scrollViewDidScroll 公开为 open，必须 override；
    // 旧系统上父类未必实现，先检查再调 super，避免 unrecognized selector。
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if UITableViewController.instancesRespond(to: #selector(UIScrollViewDelegate.scrollViewDidScroll(_:))) {
            super.scrollViewDidScroll(scrollView)
        }
        #if LHC_ROOTHIDE
        updateScrollChrome()
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        #if LHC_ROOTHIDE
        updateScrollChrome()
        #endif
    }

    /// 头图底边滑到顶栏下 40pt 内时，小标题与顶栏背景按同一 alpha 从 0 渐变到 1。
    /// 1.5.8：导航栏外观只设置一次（透明），不再每 5% 进度替换 standard/compact/scrollEdge 外观——那会让
    /// push/pop 时标题闪烁。渐变由自己的背景视图（插在导航栏背景之上、内容之下）调 alpha 完成，
    /// 离开首页时随转场淡出，回到首页时随转场淡回。iOS 12 保持系统默认顶栏（降级）。
    private func updateScrollChrome() {
        guard isViewLoaded else { return }
        var progress: CGFloat = 0
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            let hero = tableView.rectForRow(at: IndexPath(row: 0, section: 0))
            let heroBottom = hero.maxY - tableView.contentOffset.y - tableView.adjustedContentInset.top
            progress = max(0, min(1, (40 - heroBottom) / 40))
        }
        titleLabel.alpha = progress
        barProgress = progress
        // 头图（紫色卡片）顶边滑进顶栏 16pt 内时左右按钮淡出；头图底边过了顶栏、顶栏背景出现时随 progress 淡回。
        if #available(iOS 13.0, *), tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            let hero = tableView.rectForRow(at: IndexPath(row: 0, section: 0))
            let heroTop = hero.minY + StatusHeroCell.topGap(for: traitCollection)
                - tableView.contentOffset.y - tableView.adjustedContentInset.top
            let fadeOut = max(0, min(1, (heroTop + 16) / 16))
            let alpha = (max(fadeOut, progress) * 20).rounded() / 20   // 5% 一档，避免每帧改 tintColor
            if alpha != barButtonAlpha {
                barButtonAlpha = alpha
                applyBarButtonTint()
            }
        }
        if #available(iOS 13.0, *) {
            if !transparentAppearanceSet {
                transparentAppearanceSet = true
                let appearance = UINavigationBarAppearance()
                appearance.configureWithTransparentBackground()
                navigationItem.standardAppearance = appearance
                navigationItem.compactAppearance = appearance
                navigationItem.scrollEdgeAppearance = appearance
                if #available(iOS 15.0, *) { navigationItem.compactScrollEdgeAppearance = appearance }
            }
            if barBackdropVisible, navigationController?.topViewController === self, transitionCoordinator == nil {
                barBackdrop.alpha = progress
            }
            layoutBarBackdrop()
        }
    }

    private func installBarBackdrop() {
        guard #available(iOS 13.0, *), let bar = navigationController?.navigationBar else { return }
        if barBackdrop.superview !== bar {
            barBackdrop.backgroundColor = UIColor.lhFaded(.systemGroupedBackground, by: 0.94)
            barBackdrop.isUserInteractionEnabled = false
            barBackdrop.alpha = 0
            barHairline.backgroundColor = .separator
            barHairline.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
            barBackdrop.addSubview(barHairline)
            // 下标 1：系统背景（下标 0）之上、按钮与标题之下；系统背景本身是透明外观。
            bar.insertSubview(barBackdrop, at: min(1, bar.subviews.count))
        }
        layoutBarBackdrop()
    }

    private func layoutBarBackdrop() {
        guard let bar = barBackdrop.superview else { return }
        // 向上延伸到屏幕顶端，盖住状态栏区域。
        let top = bar.convert(CGPoint.zero, to: nil).y
        let frame = CGRect(x: 0, y: -top, width: bar.bounds.width, height: bar.bounds.height + top)
        if barBackdrop.frame != frame { barBackdrop.frame = frame }
        let hairline = 1 / UIScreen.main.scale
        barHairline.frame = CGRect(x: 0, y: frame.height - hairline, width: frame.width, height: hairline)
    }

    /// 随转场淡入/淡出（可交互的侧滑返回取消时，系统会把动画倒回去）。
    private func setBarBackdropVisible(_ visible: Bool) {
        guard barBackdrop.superview != nil else { return }
        barBackdropVisible = visible
        let target = visible ? barProgress : 0
        if let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: { _ in self.barBackdrop.alpha = target }, completion: { context in
                if context.isCancelled {
                    self.barBackdropVisible = !visible
                    self.barBackdrop.alpha = visible ? 0 : self.barProgress
                } else {
                    self.updateScrollChrome()
                }
            })
        } else {
            barBackdrop.alpha = target
        }
    }

    private var tweaksEnabled: Bool {
        #if LHC_ROOTHIDE
        return LHUserDefaults.standard.bool(forKey: "tweaksEnabled")
        #else
        return !FileManager.default.fileExists(atPath: "/.disable_tweakinject")
        #endif
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 1.5.8：只在字号变化时重排；颜色都是动态色，深浅色切换不需要整表刷新。
        guard traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory else { return }
        titleLabel.sizeToFit()
        titleContainer.frame.size = titleLabel.frame.size
        reloadTableRows()
    }

    /// 1.5.8：只更新可见头图的状态胶囊（不重建单元格，不触发整表布局）。
    private func updateHeroStatus() {
        guard tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0,
              let hero = tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? StatusHeroCell else { return }
        // 「注入中 / 已关闭」0.2s 交叉淡入，不再瞬间跳变。
        UIView.transition(with: hero.contentView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
            hero.configure(version: DeviceInfo.shared.libhookerVersion(),
                           enabled: self.tweaksEnabled,
                           jailbreak: DeviceInfo.shared.getJailbreakName(),
                           system: "iOS " + DeviceInfo.shared.iOSVersion())
        })
    }

    /// 1.5.8：作者弹窗（自定义卡片，见 CreditsViewController）。
    @objc private func showCredits() {
        guard presentedViewController == nil else { return }
        (navigationController ?? self).present(CreditsViewController(), animated: false)
    }

    #if !LHC_ROOTHIDE
    @objc private func showAlert(_ sender: Any) {
        let alert = LHAlertController(title: String(localizationKey: "Apply Changes"), message: nil, preferredStyle: .actionSheet)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Respring"), style: .default) { _ in respring() })
        alert.addAction(LHAlertAction(title: userspaceRebootSupported() ? String(localizationKey: "Reboot Userspace") : String(localizationKey: "ldRestart"),
                                      style: .destructive) { _ in userspaceReboot() })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
    #endif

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

    override func numberOfSections(in tableView: UITableView) -> Int { moreRows.isEmpty ? 3 : 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return globalRows.count
        case 2: return 3
        case moreSection: return moreRows.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "HeroCell", cellClass: StatusHeroCell.self)
            cell.selectionStyle = .none
            (cell as? StatusHeroCell)?.alignToGroups(in: tableView)
            (cell as? StatusHeroCell)?.configure(version: DeviceInfo.shared.libhookerVersion(),
                                                 enabled: tweaksEnabled,
                                                 jailbreak: DeviceInfo.shared.getJailbreakName(),
                                                 system: "iOS " + DeviceInfo.shared.iOSVersion())
            return cell
        }
        #if LHC_ROOTHIDE
        if indexPath.section == 1 {
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "TilesCell", cellClass: ToggleTilesCell.self)
            cell.selectionStyle = .none
            (cell as? ToggleTilesCell)?.alignToGroups(in: tableView)
            (cell as? ToggleTilesCell)?.presentVC = self
            (cell as? ToggleTilesCell)?.reload()
            return cell
        }
        if indexPath.section == moreSection {
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "DefaultCell")
            guard moreRows.indices.contains(indexPath.row) else { return cell }
            let row = moreRows[indexPath.row]
            if row == .repairFile {
                cell.textLabel?.text = String(localizationKey: "Fix Preference File")
                cell.textLabel?.textColor = .systemOrange
                cell.textLabel?.font = LHFont.body()
                cell.textLabel?.lhAdjustsFontForContentSize()
                cell.accessoryView = nil
                cell.accessoryType = .none
                cell.imageView?.image = SettingsIcon.make(["exclamationmark.triangle.fill", "exclamationmark.circle.fill"], tint: .danger)
                return cell
            }
            let titleKey: String
            switch row {
            case .reset: titleKey = "Reset Configuration"
            case .restore: titleKey = "Restore Backup"
            case .backup: titleKey = "Backup Configuration"
            default: titleKey = "Default Configuration"
            }
            cell.textLabel?.text = String(localizationKey: titleKey)
            cell.textLabel?.textColor = row == .reset ? .systemRed : ThemeManager.labelColour
            cell.textLabel?.font = LHFont.body()
            cell.textLabel?.lhAdjustsFontForContentSize()
            cell.accessoryView = nil
            cell.accessoryType = row == .defaults ? .disclosureIndicator : .none
            let icon: UIImage?
            switch row {
            case .reset: icon = SettingsIcon.make(["arrow.counterclockwise"], tint: .danger)
            case .restore: icon = SettingsIcon.make(["clock.arrow.circlepath", "arrow.uturn.backward"], tint: .brand)
            case .backup: icon = SettingsIcon.make(["doc.badge.plus", "tray.and.arrow.down", "archivebox"], tint: .brand)
            default: icon = SettingsIcon.make(["slider.horizontal.3"], tint: .brand)
            }
            cell.imageView?.image = icon
            return cell
        }
        #endif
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
                cell.imageView?.image = SettingsIcon.make(["bolt.fill"], tint: .brand)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .web:
                let cell = SettingsSwitchTableViewCell()
                cell.textLabel?.text = String(localizationKey: "Allow tweaks in webpages")
                cell.defaultKey = "webProcessTweaks"
                cell.imageView?.image = SettingsIcon.make(["globe"], tint: .brand)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .oldABI:
                #if !LHC_ROOTHIDE
                let cell = OldABIEnabledSwitch()
                cell.textLabel?.text = String(localizationKey: "Old ABI Patch")
                cell.imageView?.image = SettingsIcon.make(["wrench.and.screwdriver.fill", "wrench.fill"], tint: .brand)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
                #else
                return UITableViewCell()
                #endif
            case .compatibility, .defaults, .restore, .backup, .reset, .repairFile:
                let cell = reusableCell(withStyle: .default, reuseIdentifier: "DefaultCell")
                let row = globalRows[indexPath.row]
                let key: String
                switch row {
                case .compatibility: key = "Tweak Compatibility"
                case .defaults: key = "Default Configuration"
                case .restore: key = "Restore Backup"
                case .repairFile: key = "Fix Preference File"
                default: key = "Reset Configuration"
                }
                cell.textLabel?.text = String(localizationKey: key)
                cell.textLabel?.textColor = row == .reset ? .systemRed : (row == .repairFile ? .systemOrange : ThemeManager.labelColour)
                cell.textLabel?.font = LHFont.body()   // 1.5.8：与「更多」分区共用 DefaultCell，显式设置字体避免复用串字
                cell.textLabel?.lhAdjustsFontForContentSize()
                cell.accessoryView = nil
                cell.accessoryType = row == .compatibility || row == .defaults ? .disclosureIndicator : .none
                switch row {
                case .compatibility: cell.imageView?.image = SettingsIcon.make(["checkmark.shield.fill", "checkmark.circle.fill"], tint: .brand)
                case .defaults: cell.imageView?.image = SettingsIcon.make(["slider.horizontal.3"], tint: .brand)
                case .restore: cell.imageView?.image = SettingsIcon.make(["clock.arrow.circlepath", "arrow.uturn.backward"], tint: .brand)
                case .repairFile: cell.imageView?.image = SettingsIcon.make(["exclamationmark.triangle.fill", "exclamationmark.circle.fill"], tint: .danger)
                default: cell.imageView?.image = SettingsIcon.make(["arrow.counterclockwise"], tint: .danger)
                }
                return cell
            }
        }
        let processRow = indexPath.row
        let summary = ConfigSummary.Snapshot()
        let allowlist = summary.mode == .allow
        let cell = reusableCell(withStyle: .value1, reuseIdentifier: "ProcessCell")
        cell.textLabel?.text = String(localizationKey: ["SpringBoard", "Applications", "Daemons"][processRow])
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        cell.textLabel?.font = LHFont.body()
        cell.detailTextLabel?.font = LHFont.body()
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.lhAdjustsFontForContentSize()
        cell.accessoryView = nil
        // 1.6.0：只统计当前生效的 tweakconfigs；白名单模式下数「已允许」。
        let format = String(localizationKey: allowlist ? "%d allowed" : "%d customized")
        switch processRow {
        case 0:
            if allowlist {
                cell.detailTextLabel?.text = String(localizationKey: summary.isAllowed(.SpringBoard) ? "Allowed" : "Not Allowed")
            } else {
                cell.detailTextLabel?.text = summary.isCustomized(.SpringBoard) ? String(localizationKey: "Customized") : nil
            }
        case 1:
            let bundles = allowlist ? summary.allowedBundles : summary.customizedBundles
            let count = bundles.subtracting([LaunchService.SpringBoard.bundle]).count
            cell.detailTextLabel?.text = count > 0 ? String(format: format, count) : nil
        default:
            let springPath = LHPaths.logical(LaunchService.SpringBoard.path)
            let paths = allowlist ? summary.allowedPaths : summary.customizedPaths
            let count = paths.subtracting([springPath]).count
            cell.detailTextLabel?.text = count > 0 ? String(format: format, count) : nil
        }
        switch processRow {
        case 0: cell.imageView?.image = SettingsIcon.make(["house.fill"], tint: .brand)
        case 1: cell.imageView?.image = SettingsIcon.make(["square.grid.2x2.fill", "square.grid.2x2", "app.fill"], tint: .brand)
        default: cell.imageView?.image = SettingsIcon.make(["cpu", "gearshape.2.fill"], tint: .brand)
        }
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1:
            #if LHC_ROOTHIDE
            return nil
            #else
            return String(localizationKey: "Global Configuration")
            #endif
        case 2:
            #if LHC_ROOTHIDE
            if preferencesReady && LHUserDefaults.standard.mode == .allow {
                return String(localizationKey: "Process Configuration") + " · " + String(localizationKey: "Allowlist Mode")
            }
            #endif
            return String(localizationKey: "Process Configuration")
        case moreSection: return String(localizationKey: "More")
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
        if section == 1, LHUserDefaults.standard.problem != nil {
            return String(localizationKey: "libhooker ignores the preference file (a symbolic link, not a regular file, larger than 4 MB, or not a valid property list) and loads every tweak into every process. The settings below show what it does now. Tap “Fix Preference File” under More.")
        }
        if section == 1 {
            return String(localizationKey: "The global Tweaks switch disables all tweak injection. Webpage tweaks also require this switch. Changes take effect when each process restarts.")
        }
        if section == 2 {
            if needsRepair {
                return String(localizationKey: "The default rule was changed outside allowlist mode. Tap the mode button at the top left to repair.")
            }
            return String(localizationKey: "Allowlist mode only decides which processes libhooker loads tweaks into. It does not hide the jailbreak from detection; use the RootHide blacklist for that.")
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
        // 1.5.8：会 push 的行保持选中，返回时随转场渐隐（viewWillAppear）；其余行立即取消选中。
        // moreRows can change (repair row) between a reload and the tap; never index past it.
        guard indexPath.section != moreSection || moreRows.indices.contains(indexPath.row) else {
            tableView.deselectRow(at: indexPath, animated: true)
            reloadTableRows()
            return
        }
        let row: GlobalRow? = indexPath.section == moreSection ? moreRows[indexPath.row]
            : (indexPath.section == 1 ? globalRows[indexPath.row] : nil)
        let pushes = indexPath.section == 2 || row == .defaults || row == .compatibility
        if !pushes { tableView.deselectRow(at: indexPath, animated: true) }
        if indexPath.section == 0 { return }
        if (indexPath.section == 1 || indexPath.section == moreSection) && !preferencesReady { return }
        if indexPath.section == 1 || indexPath.section == moreSection {
            let row = indexPath.section == moreSection ? moreRows[indexPath.row] : globalRows[indexPath.row]
            switch row {
            case .compatibility:
                #if !LHC_ROOTHIDE
                let controller: TweakCompatibilityList
                if #available(iOS 13.0, *) { controller = TweakCompatibilityList(style: .insetGrouped) }
                else { controller = TweakCompatibilityList(style: .grouped) }
                navigationController?.pushViewController(controller, animated: true)
                #endif
            case .defaults: showConfiguration(for: .empty)
            case .restore:
                #if LHC_ROOTHIDE
                showBackups(from: tableView.cellForRow(at: indexPath))
                #endif
                break
            case .backup:
                #if LHC_ROOTHIDE
                do {
                    // 直接把当前配置文件复制成一份备份，并把历史超量备份清到上限（最新 3 份）。
                    _ = try LHConfigMigration.backup(LHPaths.preferencesURL(), prune: true)
                    Haptics.selection()
                    let alert = LHAlertController(title: String(localizationKey: "Backup Configuration"),
                                                  message: String(localizationKey: "A backup of the current configuration was saved."),
                                                  preferredStyle: .alert)
                    alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
                    present(alert, animated: true)
                } catch {
                    self.showPreferenceError()
                }
                #endif
                break
            case .repairFile:
                #if LHC_ROOTHIDE
                offerFileRepair()
                #endif
                break
            case .reset:
                #if LHC_ROOTHIDE
                guard LHUserDefaults.standard.problem == nil else { offerFileRepair(); return }
                #endif
                let alert = LHAlertController(title: String(localizationKey: "Reset Configuration"),
                                              message: String(localizationKey: LHUserDefaults.standard.mode == .allow
                                                ? "The allowlist will be reset to SpringBoard, Settings and Web Content. A backup is made first; the saved denylist configuration is not changed."
                                                : "Tweak configurations for all processes will be reset"),
                                              preferredStyle: .alert)
                alert.addAction(LHAlertAction(title: String(localizationKey: "Yes"), style: .destructive) { _ in
                    #if LHC_ROOTHIDE
                    // 直接按当前模式重置，另一种模式的配置不动；重置不再自动生成备份。
                    LHUserDefaults.standard.update(LHConfigMigration.resettingActive())
                    #else
                    LHUserDefaults.standard.set(nil, forKey: "tweakconfigs")
                    #endif
                    Haptics.warning()
                    #if !LHC_ROOTHIDE
                    LHUserDefaults.standard.set(nil, forKey: "memPrefs")
                    #endif
                    if LHUserDefaults.standard.synchronize() {
                        // synchronize already publishes the saved snapshot; no second disk read.
                        // 重置成功后一并清空全部插件备注（内存缓存与独立 plist）。
                        ConfigViewController.clearPersistedNotes()
                        self.reloadTableRows()
                    } else {
                        self.showPreferenceError()
                    }
                })
                alert.addAction(LHAlertAction(title: String(localizationKey: "No"), style: .cancel))
                present(alert, animated: true)
            default: break
            }
            return
        }
        let processRow = indexPath.row
        if processRow == 0 { showConfiguration(for: .SpringBoard); return }
        let controller: LaunchServiceListView
        if #available(iOS 13.0, *) { controller = LaunchServiceListView(style: .insetGrouped) }
        else { controller = LaunchServiceListView(style: .grouped) }
        controller.serviceFilter = processRow == 1 ? .apps : .daemons
        navigationController?.pushViewController(controller, animated: true)
    }
}

// MARK: - 1.6.0 白名单模式（首页开关、切换与迁移、备份恢复、修复）
extension RootTableViewController {
    fileprivate var needsRepair: Bool {
        preferencesReady && LHUserDefaults.standard.mode == .allow &&
            !LHConfigMigration.allowDefaultIntact(LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:])
    }

    /// 左上角模式按钮：SF「circle.lefthalf.filled」（深浅切换同款），iOS 12 用文字。
    fileprivate func installModeItem() {
        let item: UIBarButtonItem
        if #available(iOS 13.0, *), let icon = ["circle.lefthalf.filled", "circle.lefthalf.fill"].lazy.compactMap({
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        }).first {
            item = UIBarButtonItem(image: icon, style: .plain, target: self, action: #selector(showModeMenu(_:)))
        } else {
            item = UIBarButtonItem(title: String(localizationKey: "Mode"), style: .plain,
                                   target: self, action: #selector(showModeMenu(_:)))
        }
        modeItem = item
        navigationItem.leftBarButtonItem = item
        updateModeItem()
    }

    /// 左右上角按钮的颜色带上 barButtonAlpha（UIBarButtonItem 没有 alpha，用 tintColor 的透明度）。
    fileprivate func applyBarButtonTint() {
        let alpha = barButtonAlpha
        // 动态色显式按 trait 解析后再加透明度，深浅色切换时不会停在旧颜色。
        func faded(_ base: UIColor) -> UIColor {
            guard alpha < 1 else { return base }
            if #available(iOS 13.0, *) {
                return UIColor { base.resolvedColor(with: $0).withAlphaComponent(alpha) }
            }
            return base.withAlphaComponent(alpha)
        }
        modeItem?.tintColor = faded(needsRepair ? UIColor.systemOrange : UIColor.lhAccent)
        if #available(iOS 13.0, *), creditsItem?.image != nil {
            creditsItem?.tintColor = faded(UIColor.lhAccent)
        }
    }

    fileprivate func updateModeItem() {
        guard let item = modeItem else { return }
        let allowlist = LHUserDefaults.standard.mode == .allow
        item.isEnabled = preferencesReady && !modeSwitchInFlight
        applyBarButtonTint()
        item.accessibilityLabel = String(localizationKey: allowlist ? "Allowlist Mode" : "Denylist Mode")
        item.accessibilityHint = String(localizationKey: allowlist ? "Switch to Denylist Mode" : "Switch to Allowlist Mode")
    }

    @objc fileprivate func showModeMenu(_ sender: UIBarButtonItem) {
        let defaults = LHUserDefaults.standard
        guard preferencesReady, !modeSwitchInFlight, presentedViewController == nil else { return }
        let current = defaults.mode
        let configs = defaults.dictionary(forKey: "tweakconfigs") ?? [:]
        let stash = defaults.dictionary(forKey: LHConfigMode.stashKey)
        let state = current == .allow
            ? String(format: String(localizationKey: "Only the %d processes you allowed load tweaks"), LHConfigMigration.allowedCount(configs))
            : String(localizationKey: "Processes without their own rule follow the default rule")
        let sheet: LHAlertController
        if current == .deny {
            sheet = LHAlertController(title: String(localizationKey: "Denylist Mode"),
                                      message: state + "\n\n" + String(localizationKey: "Switch to Allowlist Mode") + "：" +
                                        String(localizationKey: "Only allowed processes will load tweaks. The current configuration is kept and restored when you switch back."),
                                      preferredStyle: .actionSheet)
            if let stash = stash {
                let count = LHConfigMigration.allowedCount(LHConfigMigration.enforcingAllowDefault(stash))
                sheet.addAction(LHAlertAction(title: String(format: String(localizationKey: "Restore the Last %d Allowed"), count), style: .default) { [weak self] _ in
                    self?.performModeSwitch(to: .allow, seed: .keep)
                })
                sheet.addAction(LHAlertAction(title: String(localizationKey: "Regenerate…"), style: .default) { [weak self] _ in
                    self?.presentAllowlistSetup()
                })
            } else {
                sheet.addAction(LHAlertAction(title: String(localizationKey: "Generate from Current Configuration"), style: .default) { [weak self] _ in
                    self?.presentAllowlistSetup(convert: true)
                })
                sheet.addAction(LHAlertAction(title: String(localizationKey: "Empty Allowlist (Recommended Only)"), style: .default) { [weak self] _ in
                    self?.presentAllowlistSetup(convert: false)
                })
            }
        } else {
            let emptyDeny = (stash ?? [:]).isEmpty
            sheet = LHAlertController(title: String(localizationKey: "Allowlist Mode"),
                                      message: state + "\n\n" + String(localizationKey: emptyDeny
                                        ? "There is no saved denylist configuration. Every process without a rule will load tweaks again."
                                        : "Your previous denylist configuration will be restored. The allowlist is kept for next time."),
                                      preferredStyle: .actionSheet)
            if needsRepair {
                sheet.addAction(LHAlertAction(title: String(localizationKey: "Repair Allowlist"), style: .default) { [weak self] _ in
                    self?.offerRepair()
                })
            }
            sheet.addAction(LHAlertAction(title: String(localizationKey: "Switch to Denylist Mode"), style: .destructive) { [weak self] _ in
                self?.performModeSwitch(to: .deny, seed: .keep)
            })
        }
        sheet.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    private func presentAllowlistSetup(convert: Bool? = nil) {
        let setup = AllowlistSetupViewController(style: .insetGroupedCompat)
        setup.convert = convert ?? true
        setup.askSource = convert == nil
        // 1.6.0：与其它提示同款的卡片弹窗（以前是整页 sheet）。
        let alert = LHAlertController(title: String(localizationKey: "Allowlist Mode"), message: nil, preferredStyle: .alert)
        alert.contentController = setup
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        let confirm = LHAlertAction(title: String(localizationKey: "Switch"), style: .default) { [weak self, weak setup] _ in
            guard let seed = setup?.seed else { return }
            self?.performModeSwitch(to: .allow, seed: seed)
        }
        alert.addAction(confirm)
        alert.preferredAction = confirm
        present(alert, animated: true)
    }

    /// 一次 update + synchronize 完成切换（原子写）。覆盖已存的另一套配置前先备份整个文件。
    fileprivate func performModeSwitch(to target: LHConfigMode, seed: LHSwitchSeed) {
        let defaults = LHUserDefaults.standard
        if case .keep = seed {} else {
            // 新生成的白名单会覆盖已存的另一套：在锁内按最新文件判断，确实要覆盖非空的另一套时先备份。
            defaults.backUpBeforeSaving(when: { root in
                LHConfigMode.current(in: root) != target && !(root[LHConfigMode.stashKey] as? [String: Any] ?? [:]).isEmpty
            })
        }
        modeSwitchInFlight = true
        updateModeItem()
        // 在锁内对最新文件判断：文件已经是目标模式（另一处刚切过）时什么也不改，也不提示「已切换」。
        var changed = false
        let switching = LHConfigMigration.switching(to: target, seed: seed)
        defaults.update { root in
            changed = LHConfigMode.current(in: root) != target
            return changed ? switching(root) : root
        }
        let saved = defaults.synchronize()
        modeSwitchInFlight = false
        updateModeItem()
        reloadTableRows()
        guard saved else { showPreferenceError(); return }
        guard changed else { return }
        Haptics.warning()
        // 切换后提示重启用户空间；确认即重启（运行中的进程要重启后才按新模式注入）。
        let alert = LHAlertController(title: String(localizationKey: target == .allow ? "Allowlist Mode On" : "Denylist Mode On"),
                                      message: String(localizationKey: "Reboot userspace to apply the new mode to every process. Running processes keep their current tweaks until then."),
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Later"), style: .cancel))
        alert.addAction(LHAlertAction(title: String(localizationKey: "Reboot Userspace"), style: .destructive) { [weak self] _ in
            self?.rebootUserspace()
        })
        alert.preferredAction = alert.actions.last
        present(alert, animated: true)
    }

    fileprivate func rebootUserspace() {
        DispatchQueue.global(qos: .userInitiated).async {
            let code = LHRebootUserspace()
            guard code != 0 else { return }   // 成功时 launchctl 不会返回到这里之前就已开始重启
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let alert = LHAlertController(title: String(localizationKey: "Could Not Reboot Userspace"),
                                              message: String(localizationKey: "Reboot userspace from your jailbreak app instead.") + "\n\n" +
                                                (String(validatingUTF8: strerror(code)) ?? "\(code)"),
                                              preferredStyle: .alert)
                alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    fileprivate func offerRepair() {
        let alert = LHAlertController(title: String(localizationKey: "Repair Allowlist"),
                                      message: String(localizationKey: "The default rule must block tweaks in allowlist mode. Restore it now?"),
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Repair"), style: .default) { [weak self] _ in
            let defaults = LHUserDefaults.standard
            defaults.update(LHConfigMigration.repairingAllowDefault())
            if !defaults.synchronize() { self?.showPreferenceError() }
            self?.updateModeItem()
            self?.reloadTableRows()
        })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    fileprivate func showSettingsError(_ message: String, _ error: Error) {
        let alert = LHAlertController(title: String(localizationKey: "Could Not Save or Read Settings"),
                                      message: message + "\n\n" + error.localizedDescription,
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
        present(alert, animated: true)
    }

    /// 1.6.0：配置文件被注入端忽略（符号链接、非普通文件、超过 4 MiB，注入端因此全部加载）时的修复：
    /// 先备份，再换成一个普通文件——符号链接的目标可读时复制它的内容，否则重置为空配置。
    fileprivate func offerFileRepair() {
        guard let problem = LHUserDefaults.standard.problem else { return }
        let reason: String
        switch problem.kind {
        case .symbolicLink: reason = "The preference file is a symbolic link. libhooker does not follow it and loads every tweak into every process."
        case .notRegularFile: reason = "The preference file is not a regular file. libhooker ignores it and loads every tweak into every process."
        case .tooLarge: reason = "The preference file is larger than 4 MB. libhooker ignores it and loads every tweak into every process."
        case .invalidPlist: reason = "The preference file is not a valid property list dictionary. libhooker ignores it and loads every tweak into every process."
        }
        let alert = LHAlertController(title: String(localizationKey: "Fix Preference File"),
                                      message: String(localizationKey: reason) + "\n\n" + String(localizationKey: "A backup is made first."),
                                      preferredStyle: .alert)
        let replace: (([String: Any]?) -> Void) = { [weak self] tree in
            guard let self = self else { return }
            let defaults = LHUserDefaults.standard
            defaults.backUpBeforeSaving()   // 在锁内备份刚读到的文件；备份失败就什么也不改
            defaults.replaceWholeFile(with: tree)
            if !defaults.synchronize() { self.showPreferenceError() }
            Haptics.warning()
            self.updateModeItem()
            self.reloadTableRows()
        }
        if problem.kind == .symbolicLink && problem.targetReadable {
            alert.addAction(LHAlertAction(title: String(localizationKey: "Replace with a Regular Copy"), style: .default) { _ in replace(nil) })
        }
        alert.addAction(LHAlertAction(title: String(localizationKey: "Reset Configuration"), style: .destructive) { _ in replace([:]) })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    fileprivate func showBackups(from cell: UITableViewCell?) {
        let url = LHPaths.preferencesURL()
        let backups = LHConfigMigration.backups(of: url)
        guard !backups.isEmpty else {
            let alert = LHAlertController(title: String(localizationKey: "Restore Backup"),
                                          message: String(localizationKey: "No backups yet. A backup is made automatically before a mode switch replaces a saved configuration."),
                                          preferredStyle: .alert)
            alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
            present(alert, animated: true)
            return
        }
        let sheet = LHAlertController(title: String(localizationKey: "Restore Backup"),
                                      message: String(localizationKey: "Replaces the whole libhooker configuration, both modes included.")
                                        + "\n\n" + String(localizationKey: "Long-press a backup to rename or delete it."),
                                      preferredStyle: .actionSheet)
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyyMMdd-HHmmss"
        parser.timeZone = TimeZone(identifier: "UTC")
        let display = DateFormatter()
        display.dateStyle = .medium
        display.timeStyle = .medium
        for backup in backups {
            let stamp = LHConfigMigration.backupStamp(backup)
            var subtitle = parser.date(from: stamp.time).map { display.string(from: $0) } ?? stamp.time
            if stamp.sequence > 0 { subtitle += " (\(stamp.sequence + 1))" }
            if let tree = try? LHConfigMigration.readBackup(backup) {
                subtitle += " · " + String(localizationKey: LHConfigMode.current(in: tree) == .allow ? "Allowlist Mode" : "Denylist Mode")
            }
            // 备注优先展示；无备注回退到时间·模式。备注与副信息分两行。
            let note = LHConfigMigration.backupNote(for: backup)
            let title = note.isEmpty ? subtitle : note + "\n" + subtitle
            let action = LHAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self = self else { return }
                let defaults = LHUserDefaults.standard
                let tree: [String: Any]
                do { tree = try LHConfigMigration.readBackup(backup) } catch {
                    self.showSettingsError(String(localizationKey: "The backup could not be read, so nothing was changed."), error)
                    return
                }
                // 在锁内先备份当前状态（恢复选错了还能再恢复回来；备份失败就不恢复）；
                // 只有恢复成功后才清理旧备份，且永远保留刚选中的这一份。
                defaults.backUpBeforeSaving(protecting: backup)
                defaults.replaceWholeFile(with: tree)
                if !defaults.synchronize() { self.showPreferenceError() }
                Haptics.warning()
                self.updateModeItem()
                self.reloadTableRows()
            }
            action.longPressHandler = { [weak self, weak sheet] _ in
                guard let self = self else { return }
                self.showBackupActions(for: backup, subtitle: subtitle, from: sheet)
            }
            sheet.addAction(action)
        }
        sheet.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    /// 长按备份条目：弹出「备注/改名」「删除」操作菜单。
    private func showBackupActions(for backup: URL, subtitle: String, from sheet: LHAlertController?) {
        let menu = LHAlertController(title: String(localizationKey: "Restore Backup"),
                                     message: subtitle,
                                     preferredStyle: .actionSheet)
        menu.addAction(LHAlertAction(title: String(localizationKey: "Rename or Note"), style: .default) { [weak self, weak sheet] _ in
            self?.editBackupNote(backup, from: sheet)
        })
        menu.addAction(LHAlertAction(title: String(localizationKey: "Delete Backup"), style: .destructive) { [weak self, weak sheet] _ in
            self?.confirmDeleteBackup(backup, title: subtitle, from: sheet)
        })
        menu.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        sheet?.present(menu, animated: true)
    }

    /// 编辑/清除备份备注；保存后刷新备份列表。弹窗与删除框同走 sheet 呈现，输入框内嵌在自研卡片里。
    private func editBackupNote(_ backup: URL, from sheet: LHAlertController?) {
        let existing = LHConfigMigration.backupNote(for: backup)
        let alert = LHAlertController(title: String(localizationKey: "Rename or Note"),
                                      message: String(localizationKey: "Set a note for this backup (leave blank to clear)."),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = existing
            field.placeholder = String(localizationKey: "Note")
        }
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        alert.addAction(LHAlertAction(title: String(localizationKey: "Save"), style: .default) { [weak self, weak sheet] _ in
            guard let self = self else { return }
            LHConfigMigration.setBackupNote(alert.text, for: backup)
            sheet?.dismiss(animated: false)
            self.showBackups(from: nil)
        })
        sheet?.present(alert, animated: true)
    }

    /// 长按备份条目：确认后删除这一份备份，再刷新备份列表；删除失败保留列表并给出提示。
    private func confirmDeleteBackup(_ backup: URL, title: String, from sheet: LHAlertController?) {
        let confirm = LHAlertController(title: String(localizationKey: "Delete Backup"),
                                        message: title,
                                        preferredStyle: .alert)
        confirm.addAction(LHAlertAction(title: String(localizationKey: "Delete"), style: .destructive) { [weak self, weak sheet, weak confirm] _ in
            guard let self = self else { return }
            guard LHConfigMigration.deleteBackup(backup) else {
                confirm?.dismiss(animated: false)
                self.showPreferenceError()
                return
            }
            // 先撤确认框，再撤整条备份列表弹窗，然后重新拉取备份列表。
            confirm?.dismiss(animated: false)
            sheet?.dismiss(animated: false)
            self.showBackups(from: nil)
        })
        confirm.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        sheet?.present(confirm, animated: true)
    }
}

extension UITableView.Style {
    /// insetGrouped on iOS 13+, grouped before.
    static var insetGroupedCompat: UITableView.Style {
        if #available(iOS 13.0, *) { return .insetGrouped }
        return .grouped
    }
}

extension UIViewController {
    func showPreferenceError() {
        let detail = LHUserDefaults.standard.lastError?.localizedDescription ?? String(localizationKey: "Unknown error")
        let alert = LHAlertController(title: String(localizationKey: "Could Not Save or Read Settings"),
                                      message: String(localizationKey: "Settings could not be read or saved. Check the preference file's permissions or contents, then try again. Failed edits are reverted.") + "\n\n" + detail,
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
        present(alert, animated: true)
    }

    /// An edit for one mode was skipped because the file was switched to the other mode meanwhile.
    func showModeChangedAlert() {
        let alert = LHAlertController(title: String(localizationKey: "Not Saved"),
                                      message: String(localizationKey: "The configuration mode was switched elsewhere, so this change was not saved. The list now shows the current mode."),
                                      preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .default))
        present(alert, animated: true)
    }
}

class BaseTableViewController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        clearsSelectionOnViewWillAppear = false   // 1.5.8：改由 deselectSelectedRowAlongsideTransition 处理
    }

    /// 1.5.8：返回时选中行随转场渐隐；侧滑返回取消则恢复选中（系统设置的行为）。
    func deselectSelectedRowAlongsideTransition() {
        guard let indexPath = tableView.indexPathForSelectedRow else { return }
        if let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: { _ in
                self.tableView.deselectRow(at: indexPath, animated: true)
            }, completion: { context in
                if context.isCancelled {
                    self.tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                }
            })
        } else {
            tableView.deselectRow(at: indexPath, animated: true)
        }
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
        }
        cell?.backgroundColor = ThemeManager.backgroundColour
        return cell ?? UITableViewCell()
    }
}


/// 设置风格的彩色圆角方块图标（白色 SF Symbol 居中），按符号名+颜色+尺寸缓存。
/// iOS 13 以下没有 SF Symbols，返回 nil（不显示图标）。
enum SettingsIcon {
    private static var cache: [String: UIImage] = [:]

    /// 方案二（Dome 2026-12-09）：小图标统一品牌紫渐变，只有红色（重置等危险操作）保留红渐变。
    static let brandTop = UIColor(red: 0x9A/255, green: 0x6C/255, blue: 0xF5/255, alpha: 1)
    static let brandBottom = UIColor(red: 0x6A/255, green: 0x4E/255, blue: 0xE8/255, alpha: 1)
    static let dangerTop = UIColor(red: 0xFF/255, green: 0x6B/255, blue: 0x61/255, alpha: 1)
    static let dangerBottom = UIColor(red: 0xE5/255, green: 0x3A/255, blue: 0x30/255, alpha: 1)

    static let mutedTop = UIColor(red: 0xB8/255, green: 0xB8/255, blue: 0xBE/255, alpha: 1)
    static let mutedBottom = UIColor(red: 0x8E/255, green: 0x8E/255, blue: 0x93/255, alpha: 1)

    /// 1.5.8：以前的 color 参数除了红色都被忽略（插件行想用的选中/未选中区分因此失效）。改为显式的三种底色；
    /// 无用的 corner 参数删除（轮廓始终是超椭圆）。
    enum Tint: String { case brand, danger, muted }

    static func make(_ symbols: [String], tint: Tint, side: CGFloat = LH.Icon.row,
                     pointSize: CGFloat = 14, glyph: CGFloat = 16) -> UIImage? {
        guard #available(iOS 13.0, *) else { return nil }
        let key = symbols.joined(separator: "|") + "#" + tint.rawValue + "#\(side)"
        if let cached = cache[key] { return cached }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let symbol = symbols.lazy.compactMap({ UIImage(systemName: $0, withConfiguration: config) }).first?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let top: UIColor, bottom: UIColor
        switch tint {
        case .brand: top = brandTop; bottom = brandBottom
        case .danger: top = dangerTop; bottom = dangerBottom
        case .muted: top = mutedTop; bottom = mutedBottom
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            // 超椭圆（squircle）轮廓：曲率从直边平滑过渡到圆角，比普通圆角更柔和，接近系统 App 图标。
            Squircle.path(in: rect, exponent: 4.6).addClip()
            let cg = ctx.cgContext
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side), options: [])
            }
            let size = symbol.size
            let scale = min(1, (glyph * side / 29) / max(size.width, size.height))
            let w = size.width * scale, h = size.height * scale
            symbol.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}

/// 超椭圆 |x|^n + |y|^n = 1，n 越小越圆。
enum Squircle {
    static func path(in rect: CGRect, exponent n: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        let a = rect.width / 2, b = rect.height / 2, cx = rect.midX, cy = rect.midY
        let steps = 120
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
            let c = cos(t), s = sin(t)
            let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
            let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        path.close()
        return path
    }
}

/// 分组圆角 18：系统 insetGrouped 的圆角不可设置，改由背景视图按首/中/末行画出更大的圆角。
enum RoundedGroup {
    static let radius: CGFloat = LH.Radius.card

    static func apply(to cell: UITableViewCell, at indexPath: IndexPath, in tableView: UITableView) {
        guard #available(iOS 13.0, *), tableView.style == .insetGrouped else { return }
        let rows = tableView.numberOfRows(inSection: indexPath.section)
        var corners: CACornerMask = []
        if indexPath.row == 0 { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if indexPath.row == rows - 1 { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        cell.backgroundColor = .clear
        cell.backgroundView = background(cell.backgroundView, color: .secondarySystemGroupedBackground, corners: corners)
        if cell.selectionStyle != .none {
            cell.selectedBackgroundView = background(cell.selectedBackgroundView, color: .systemGray4, corners: corners)
        }
    }

    @available(iOS 13.0, *)
    private static func background(_ existing: UIView?, color: UIColor, corners: CACornerMask) -> UIView {
        let view = existing as? GroupBackgroundView ?? GroupBackgroundView()
        view.backgroundColor = color
        view.layer.cornerRadius = corners.isEmpty ? 0 : radius
        view.layer.maskedCorners = corners
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        return view
    }
}

final class GroupBackgroundView: UIView {}

/// App 真实图标：私有 +[UIImage _applicationIconImageForBundleIdentifier:format:scale:]，
/// 不存在时返回 nil，由调用方退回彩色方块图标。后台加载、内存缓存。
enum AppIconLoader {
    private static var cache: [String: UIImage] = [:]
    private static var missing = Set<String>()
    private static let queue = DispatchQueue(label: "libhooker.app-icons", qos: .userInitiated)
    /// 只在 queue 上读写。
    private static var placeholderData: Data?
    private typealias IconFunction = @convention(c) (AnyObject, Selector, NSString, Int32, CGFloat) -> Unmanaged<UIImage>?

    static func cached(_ bundle: String) -> UIImage? { cache[bundle] }
    static func isMissing(_ bundle: String) -> Bool { missing.contains(bundle) }

    static func load(_ bundle: String, completion: @escaping (UIImage?) -> Void) {
        if let image = cache[bundle] { completion(image); return }
        if bundle.isEmpty || missing.contains(bundle) { completion(nil); return }
        let scale = UIScreen.main.scale
        queue.async {
            let image = AppIconLoader.fetch(bundle, scale: scale)
            DispatchQueue.main.async {
                if let image = image { AppIconLoader.cache[bundle] = image } else { AppIconLoader.missing.insert(bundle) }
                completion(image)
            }
        }
    }

    private static func fetch(_ bundle: String, scale: CGFloat) -> UIImage? {
        let selector = NSSelectorFromString("_applicationIconImageForBundleIdentifier:format:scale:")
        guard let method = class_getClassMethod(UIImage.self, selector) else { return nil }
        let function = unsafeBitCast(method_getImplementation(method), to: IconFunction.self)
        guard let icon = function(UIImage.self, selector, bundle as NSString, 2, scale)?.takeUnretainedValue(),
              icon.size.width > 0 else { return nil }
        // 1.6.0：没有图标的 bundle（SpringBoard、守护进程等）系统会返回通用的网格占位图，当作没有图标，
        // 让调用方用自己的兜底图标（扩展用扩展图标）。占位图用一个不存在的 bundle 取一次来比对。
        if placeholderData == nil {
            placeholderData = function(UIImage.self, selector, "org.coolstar.libhooker.no-such-app" as NSString, 2, scale)?
                .takeUnretainedValue().pngData() ?? Data()
        }
        if let placeholder = placeholderData, !placeholder.isEmpty, icon.pngData() == placeholder { return nil }
        let side: CGFloat = LH.Icon.row
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            Squircle.path(in: rect, exponent: 4.6).addClip()   // 1.5.8：与品牌小图标同一种超椭圆轮廓
            icon.draw(in: rect)
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// 读取当前配置里哪些进程有独立记录（只读，不回退到默认记录）。
enum ConfigSummary {
    static var customizedBundles: Set<String> { Snapshot().customizedBundles }
    static var customizedPaths: Set<String> { Snapshot().customizedPaths }
    static func record(for service: LaunchService) -> [String: Any]? { Snapshot().record(for: service) }
    static func isCustomized(_ service: LaunchService) -> Bool { Snapshot().isCustomized(service) }

    /// 1.5.8：一次性取出的配置快照。列表搜索/滚动时复用同一份，不再每个判断都重新取字典。
    struct Snapshot {
        private let configs: [String: Any]
        private let bundles: [String: Any]
        private let paths: [String: Any]
        let customizedBundles: Set<String>
        let customizedPaths: Set<String>

        /// 1.6.0：只统计当前生效的 tweakconfigs（stashedTweakconfigs 不算），计数与标签跟着模式走。
        let mode: LHConfigMode

        init() {
            let configs = LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:]
            self.configs = configs
            mode = LHUserDefaults.standard.mode
            bundles = configs["bundles"] as? [String: Any] ?? [:]
            paths = configs["paths"] as? [String: Any] ?? [:]
            customizedBundles = Set(bundles.keys)
            customizedPaths = Set(paths.keys)
        }

        func record(for service: LaunchService) -> [String: Any]? {
            if !service.bundle.isEmpty, let r = bundles[service.bundle] as? [String: Any] { return r }
            let path = LHPaths.logical(service.path)
            guard !path.isEmpty else { return nil }
            return paths[path] as? [String: Any]
        }

        func isCustomized(_ service: LaunchService) -> Bool {
            if !service.bundle.isEmpty, customizedBundles.contains(service.bundle) { return true }
            let path = LHPaths.logical(service.path)
            return !path.isEmpty && customizedPaths.contains(path)
        }

        /// 1.6.0：扩展的记录是 {inheritBundle: 宿主}（跟随宿主 App）。
        func follows(_ service: LaunchService) -> Bool {
            LHProcessConfiguration.inheritedHost(of: bundles[service.bundle] as? [String: Any], bundle: service.bundle) != nil
        }

        /// The record the engine will select for this process (follows one redirect, falls back to default).
        func effectiveRecord(for service: LaunchService) -> [String: Any]? {
            LHProcessConfiguration.effectiveRecord(in: configs, bundle: service.bundle, path: service.path,
                                                   allowlist: mode == .allow)
        }

        /// Whether the engine loads tweaks into this process (process gate; globals excluded).
        func isEnabled(_ service: LaunchService) -> Bool {
            LHProcessConfiguration.processEnabled(in: configs, bundle: service.bundle, path: service.path,
                                                  allowlist: mode == .allow)
        }

        /// 白名单模式下「已允许」：有自己的记录（或跟随记录）且会注入。
        func isAllowed(_ service: LaunchService) -> Bool { isCustomized(service) && isEnabled(service) }

        /// Allowlist entries among bundle records / path records (for the Home counts).
        var allowedBundles: Set<String> {
            Set(customizedBundles.filter { isEnabled(LaunchService(name: "", path: "", bundle: $0)) })
        }
        var allowedPaths: Set<String> {
            Set(customizedPaths.filter { isEnabled(LaunchService(name: "", path: $0, bundle: "")) })
        }
    }
}

/// 1.5.8：触感统一。共用一个 generator 并在每次触发后 prepare()，下一次没有延迟；重置/恢复继承用 warning。
enum Haptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func selection() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }
}

/// 1.5.8：统一设计常量（圆角 / 间距 / 尺寸 / 字体 / 胶囊 / 颜色），替换各处魔法数。
enum LH {
    enum Radius {
        static let hero: CGFloat = 22        // 首页头图（唯一的大卡）
        static let card: CGFloat = 18        // 分组、ToggleTile、作者弹窗卡片
        static let inset: CGFloat = 12       // 卡片里的内嵌分组
        static let iconRatio: CGFloat = 0.225 // 图标圆角 = 边长 × 0.225（continuous / 超椭圆）
        static func icon(_ side: CGFloat) -> CGFloat { (side * iconRatio).rounded() }
        // 分段控件、搜索框、状态胶囊、按钮：胶囊 = 高度 / 2（各控件在布局时按实际高度设置）
    }
    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
    }
    enum Icon {
        static let row: CGFloat = 29, tile: CGFloat = 36, logo: CGFloat = 64, header: CGFloat = 84
    }
    enum Size {
        static let segment: CGFloat = 36       // 列表页分段控件
        static let segmentInRow: CGFloat = 36  // 详情页「允许/禁止」行内分段控件（最小高度；1.5.9：32 → 36，与列表页一致）
        static let button: CGFloat = 44
    }
    enum Font {
        static var heroTitle: UIFont { LHFont.scaled(26, .bold, style: .title1) }
        static var pageTitle: UIFont { LHFont.scaled(22, .bold, style: .title2) }
        static var rowTitle: UIFont { LHFont.body() }
        static var tileTitle: UIFont { LHFont.scaled(15, .semibold, style: .subheadline) }
        static var subtitle: UIFont { LHFont.scaled(13, .regular, style: .footnote) }
        static var chip: UIFont { LHFont.scaled(12, .semibold, style: .caption1) }
        static var emptyTitle: UIFont { LHFont.scaled(17, .semibold, style: .headline) }
    }
    enum Chip {
        static let insets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        static let backgroundAlpha: CGFloat = 0.14

        /// 列表状态、详情徽章、版本号共用的胶囊样式（头图上的白色胶囊属于头图视觉，保持原样）。
        static func style(_ label: PaddedLabel, color: UIColor, font: UIFont = LH.Font.chip) {
            label.insets = insets
            label.font = font
            label.lhAdjustsFontForContentSize()
            label.textColor = color
            label.backgroundColor = color.withAlphaComponent(backgroundAlpha)
        }
    }
    enum Color {
        static var accent: UIColor { .lhAccent }
        /// 开关保持系统绿（与系统设置一致），不改 onTintColor。
        /// 胶囊上的红字：浅色模式用更深的红，提高 12pt 小字在浅红底上的对比度。
        static var dangerText: UIColor {
            if #available(iOS 13.0, *) {
                return UIColor { $0.userInterfaceStyle == .dark ? .systemRed : UIColor(lhHex: 0xC4281C) }
            }
            return UIColor(lhHex: 0xC4281C)
        }
    }
}

extension UIColor {
    static var lhSecondaryLabel: UIColor {
        if #available(iOS 13.0, *) { return .secondaryLabel }
        return .gray
    }
}

/// 1.5.6 首页头图：图标同色渐变卡片 + libhooker 图标 + 版本 + 注入状态 + 越狱/系统信息。
final class StatusHeroCell: UITableViewCell {
    private let card = GradientView()
    private var cardTop = NSLayoutConstraint()

    /// 1.5.9.1：大字体下右上角「作者」按钮与头图卡片贴得太紧，卡片顶部间距随动态字体连续放大
    /// （正文字号每大 1pt 多留 2pt，上限 24pt）；默认字号及更小时为 0，与原来一致。
    static func topGap(for traits: UITraitCollection) -> CGFloat {
        let body = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traits)
        return min(LH.Space.xl, max(0, ((body - 17) * 2).rounded()))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory else { return }
        cardTop.constant = StatusHeroCell.topGap(for: traitCollection)
    }
    private let glow = UIView()
    private let logoView = UIImageView()
    private let titleLabel = UILabel()
    private let versionChip = PaddedLabel()
    private let statusChip = PaddedLabel()
    private let jailbreakChip = PaddedLabel()
    private let systemChip = PaddedLabel()

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.cornerRadius = LH.Radius.hero
        if #available(iOS 13.0, *) { card.layer.cornerCurve = .continuous }
        card.clipsToBounds = true
        card.gradientLayer.colors = [UIColor(lhHex: 0x9B4FE9).cgColor, UIColor(lhHex: 0x6A55EE).cgColor, UIColor(lhHex: 0x2D5BEC).cgColor]
        card.gradientLayer.startPoint = CGPoint(x: 0, y: 0)
        card.gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        glow.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        glow.layer.cornerRadius = 110
        glow.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(glow)

        logoView.translatesAutoresizingMaskIntoConstraints = false
        logoView.image = UIImage(named: "LibhookerLogo")
        logoView.contentMode = .scaleAspectFill
        logoView.layer.cornerRadius = LH.Radius.icon(LH.Icon.logo)
        if #available(iOS 13.0, *) { logoView.layer.cornerCurve = .continuous }
        logoView.clipsToBounds = true
        logoView.layer.borderWidth = 1
        logoView.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        let logoShadow = UIView()
        logoShadow.translatesAutoresizingMaskIntoConstraints = false
        logoShadow.layer.shadowColor = UIColor(lhHex: 0x140A50).cgColor
        logoShadow.layer.shadowOpacity = 0.45
        logoShadow.layer.shadowRadius = 12
        logoShadow.layer.shadowOffset = CGSize(width: 0, height: 8)
        logoShadow.addSubview(logoView)

        titleLabel.text = "libhooker"
        titleLabel.font = LH.Font.heroTitle
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.lhAdjustsFontForContentSize()

        versionChip.font = LHFont.monoDigits(13, .semibold)
        versionChip.textColor = .white
        versionChip.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        statusChip.font = LHFont.scaled(15, .semibold)
        statusChip.textColor = .white
        statusChip.backgroundColor = UIColor.black.withAlphaComponent(0.22)
        statusChip.insets = UIEdgeInsets(top: 5, left: 11, bottom: 5, right: 12)
        for chip in [jailbreakChip, systemChip] {
            chip.font = LHFont.scaled(12, .regular)
            chip.textColor = UIColor.white.withAlphaComponent(0.88)
            chip.backgroundColor = UIColor.white.withAlphaComponent(0.12)
            chip.insets = UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9)
        }
        for chip in [versionChip, statusChip, jailbreakChip, systemChip] {
            chip.setContentCompressionResistancePriority(.required, for: .vertical)
            chip.lhAdjustsFontForContentSize()
        }
        let chipsRow = UIStackView(arrangedSubviews: [versionChip, statusChip])
        chipsRow.spacing = 8
        chipsRow.alignment = .center
        let metaRow = UIStackView(arrangedSubviews: [jailbreakChip, systemChip])
        metaRow.spacing = 8
        metaRow.alignment = .center
        let stack = UIStackView(arrangedSubviews: [logoShadow, titleLabel, chipsRow, metaRow])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(10, after: logoShadow)
        stack.setCustomSpacing(12, after: chipsRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        contentView.addSubview(card)
        cardTop = card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: StatusHeroCell.topGap(for: traitCollection))
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            cardTop,
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            glow.widthAnchor.constraint(equalToConstant: 220),
            glow.heightAnchor.constraint(equalToConstant: 220),
            glow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: 60),
            glow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: 80),
            logoShadow.widthAnchor.constraint(equalToConstant: LH.Icon.logo),
            logoShadow.heightAnchor.constraint(equalToConstant: LH.Icon.logo),
            logoView.leadingAnchor.constraint(equalTo: logoShadow.leadingAnchor),
            logoView.trailingAnchor.constraint(equalTo: logoShadow.trailingAnchor),
            logoView.topAnchor.constraint(equalTo: logoShadow.topAnchor),
            logoView.bottomAnchor.constraint(equalTo: logoShadow.bottomAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -14),
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor)
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        GroupDecoration.hideSeparators(in: self)
    }

    func configure(version: String, enabled: Bool, jailbreak: String, system: String) {
        versionChip.text = version
        let status = NSMutableAttributedString(string: "● ", attributes: [
            .foregroundColor: enabled ? UIColor(lhHex: 0x34C759) : UIColor.white.withAlphaComponent(0.5)])
        status.append(NSAttributedString(string: String(localizationKey: enabled ? "Injecting" : "Injection Off"),
                                         attributes: [.foregroundColor: UIColor.white]))
        statusChip.attributedText = status
        jailbreakChip.text = jailbreak
        systemChip.text = system
        jailbreakChip.isHidden = jailbreak.isEmpty
        card.alpha = 1
        logoView.alpha = enabled ? 1 : 0.75
        // 1.5.8：VoiceOver 把整张头图读成一句，而不是四个胶囊四个焦点。
        isAccessibilityElement = true
        accessibilityLabel = ["libhooker", version, String(localizationKey: enabled ? "Injecting" : "Injection Off"), jailbreak, system]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// 1.5.6 首页两个总开关卡片：插件（所有进程）/ 网页插件（WebContent）。
final class ToggleTilesCell: UITableViewCell {
    weak var presentVC: UIViewController?
    private let tweaks = ToggleTile(symbol: "bolt.fill", title: "Tweaks", subtitle: "All Processes", key: "tweaksEnabled")
    private let web = ToggleTile(symbol: "globe", title: "Webpage Tweaks", subtitle: "WebContent", key: "webProcessTweaks")

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        let row = UIStackView(arrangedSubviews: [tweaks, web])
        row.spacing = LH.Space.m
        row.distribution = .fillEqually
        tilesRow = row
        updateAxis()
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
        ])
        tweaks.onError = { [weak self] in self?.presentVC?.showPreferenceError() }
        web.onError = tweaks.onError
    }

    func reload() { tweaks.reload(); web.reload() }

    private weak var tilesRow: UIStackView?

    /// 1.5.8：辅助功能字号下两张卡片上下排列，不再挤成一团。
    private func updateAxis() {
        tilesRow?.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory { updateAxis() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        GroupDecoration.hideSeparators(in: self)
    }
}

/// 1.5.7：头图和开关卡片这两种「无背景」单元格的边距与分隔线处理。
enum GroupDecoration {
    /// 卡片约束在 contentView.layoutMarginsGuide 上。insetGrouped 下单元格本身已缩进到分组边缘，
    /// 左右边距置 0 才与下面的圆角分组对齐；普通 grouped（iOS 12）沿用表格边距，不再贴屏幕边。
    static func align(_ cell: UITableViewCell, in tableView: UITableView) {
        var insetGrouped = false
        if #available(iOS 13.0, *) { insetGrouped = tableView.style == .insetGrouped }
        cell.contentView.preservesSuperviewLayoutMargins = !insetGrouped
        if insetGrouped {
            cell.contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        }
    }

    /// 单行分区在 grouped 样式下仍会画出上下整宽分隔线；这两类卡片单元格不需要任何分隔线。
    static func hideSeparators(in cell: UITableViewCell) {
        for view in cell.subviews where String(describing: type(of: view)).contains("SeparatorView") {
            view.isHidden = true
        }
    }
}

extension StatusHeroCell {
    func alignToGroups(in tableView: UITableView) { GroupDecoration.align(self, in: tableView) }
}

extension ToggleTilesCell {
    func alignToGroups(in tableView: UITableView) { GroupDecoration.align(self, in: tableView) }
}

extension UIColor {
    /// 深浅色动态颜色按比例降低其自身透明度（保留语义色原有的 alpha）。
    @available(iOS 13.0, *)
    static func lhFaded(_ color: UIColor, by factor: CGFloat) -> UIColor {
        UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            return resolved.withAlphaComponent(resolved.cgColor.alpha * factor)
        }
    }
}

extension UILabel {
    /// 字体经 UIFontMetrics 缩放的标签：系统字号改变时自动更新（iOS 11+）。
    func lhAdjustsFontForContentSize() {
        if #available(iOS 11.0, *) { adjustsFontForContentSizeCategory = true }
    }
}

/// 渐变直接作为视图的 layer，随视图尺寸自动更新，不再依赖父视图 layoutSubviews 读到的过期 bounds。
class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradientLayer: CAGradientLayer { layer as! CAGradientLayer }
}

final class ToggleTile: UIView, UIGestureRecognizerDelegate {
    private let key: String
    private let toggle = UISwitch()
    private let spokenTitle: String
    var onError: (() -> Void)?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    init(symbol: String, title: String, subtitle: String, key: String) {
        self.key = key
        spokenTitle = String(localizationKey: title) + ", " + String(localizationKey: subtitle)
        super.init(frame: .zero)
        if #available(iOS 13.0, *) { backgroundColor = .secondarySystemGroupedBackground } else { backgroundColor = .white }
        layer.cornerRadius = LH.Radius.card
        if #available(iOS 13.0, *) { layer.cornerCurve = .continuous }
        // 小图标统一渲染为品牌紫渐变。
        let icon = UIImageView(image: SettingsIcon.make([symbol], tint: .brand, side: LH.Icon.tile))
        let titleLabel = UILabel()
        titleLabel.text = String(localizationKey: title)
        titleLabel.font = LH.Font.tileTitle
        titleLabel.numberOfLines = 0   // 1.5.8：不再与动态字体一起自动缩字
        titleLabel.lhAdjustsFontForContentSize()
        let subLabel = UILabel()
        subLabel.text = String(localizationKey: subtitle)
        subLabel.numberOfLines = 0
        subLabel.font = LHFont.scaled(12, .regular)
        subLabel.textColor = .lhSecondaryLabel
        subLabel.lhAdjustsFontForContentSize()
        toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
        for v in [icon, titleLabel, subLabel, toggle] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LH.Space.l),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: LH.Space.l),
            icon.widthAnchor.constraint(equalToConstant: LH.Icon.tile),
            icon.heightAnchor.constraint(equalToConstant: LH.Icon.tile),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LH.Space.m),
            toggle.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -LH.Space.m),
            titleLabel.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: LH.Space.m),
            subLabel.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -LH.Space.m),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -LH.Space.l)
        ])
        // 1.5.7：整张卡片可点；无障碍合并为一个元素，读作「插件, 所有进程, 开」。
        let tap = UITapGestureRecognizer(target: self, action: #selector(tileTapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityLabel = spokenTitle
    }

    /// 1.5.8：值相同不动开关；正在被拖动的开关不覆盖；值变化时（窗口内）用系统滑动动画。
    func reload() {
        let value = LHUserDefaults.standard.bool(forKey: key)
        guard toggle.isOn != value, !toggle.isTracking else { return }
        toggle.setOn(value, animated: window != nil)
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { toggle.accessibilityTraits }   // 继承 UISwitch 的开关语义
        set { }
    }

    override var accessibilityValue: String? {
        get { toggle.accessibilityValue }
        set { }
    }

    override func accessibilityActivate() -> Bool { flip() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 点在开关本身上时交给 UISwitch，避免切换两次。
        !(touch.view?.isDescendant(of: toggle) ?? false)
    }

    @objc private func tileTapped() { flip() }

    // 1.5.8：按下卡片（开关以外的区域）时轻微缩小变暗，松手恢复。
    private var pressed = false
    private func setPressed(_ value: Bool) {
        guard pressed != value else { return }
        pressed = value
        UIView.animate(withDuration: value ? 0.1 : 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.transform = value ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            self.alpha = value ? 0.85 : 1
        })
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, !(touch.view?.isDescendant(of: toggle) ?? false), toggle.isEnabled else { return }
        var view: UIView? = self
        while let current = view {
            if !current.isUserInteractionEnabled { return }
            view = current.superview
        }
        setPressed(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        setPressed(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        setPressed(false)
    }

    /// 与直接拨动开关走同一个保存路径 changed()；所在单元格被禁用（设置未就绪）时不响应。
    @discardableResult private func flip() -> Bool {
        var view: UIView? = self
        while let current = view {
            if !current.isUserInteractionEnabled { return false }
            view = current.superview
        }
        guard toggle.isEnabled else { return false }
        toggle.setOn(!toggle.isOn, animated: true)
        changed()
        return true
    }

    @objc private func changed() {
        Haptics.selection()
        LHUserDefaults.standard.set(toggle.isOn, forKey: key)
        if LHUserDefaults.standard.synchronize() {
            NotificationCenter.default.post(name: Notification.Name(key), object: nil)
        } else {
            toggle.setOn(LHUserDefaults.standard.bool(forKey: key), animated: true)   // 失败回滚也带动画
            onError?()
        }
    }
}

/// 字号：全部经 UIFontMetrics 跟随系统动态字体。
enum LHFont {
    static func scaled(_ size: CGFloat, _ weight: UIFont.Weight, style: UIFont.TextStyle = .body) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        if #available(iOS 11.0, *) { return UIFontMetrics(forTextStyle: style).scaledFont(for: font) }
        return font
    }
    static func monoDigits(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        if #available(iOS 11.0, *) { return UIFontMetrics(forTextStyle: .footnote).scaledFont(for: font) }
        return font
    }
    static func body() -> UIFont { scaled(17, .regular) }
    static func footnote() -> UIFont { scaled(13, .regular, style: .footnote) }
}

extension UIColor {
    convenience init(lhHex hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    /// 品牌主色（取自 libhooker 图标）：深色 #7955EC，浅色 #6A4EE0。
    static var lhAccent: UIColor {
        if #available(iOS 13.0, *) {
            return UIColor { $0.userInterfaceStyle == .dark ? UIColor(lhHex: 0x8B7BFF) : UIColor(lhHex: 0x6A4EE0) }
        }
        return UIColor(lhHex: 0x6A4EE0)
    }
}

/// App 配置页头部：图标、名称、标识、模式徽章。
final class ProcessHeaderView: UIView {
    private var currentIconBundle = ""
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let idLabel = UILabel()
    private let badge = PaddedLabel()

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = LH.Radius.icon(LH.Icon.header)
        if #available(iOS 13.0, *) { iconView.layer.cornerCurve = .continuous }
        iconView.clipsToBounds = true
        nameLabel.font = LH.Font.pageTitle
        nameLabel.textAlignment = .center
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.7
        nameLabel.lhAdjustsFontForContentSize()
        idLabel.font = LHFont.footnote()
        idLabel.textColor = .lhSecondaryLabel
        idLabel.textAlignment = .center
        idLabel.lineBreakMode = .byTruncatingMiddle
        idLabel.lhAdjustsFontForContentSize()
        LH.Chip.style(badge, color: .lhAccent)
        let stack = UIStackView(arrangedSubviews: [iconView, nameLabel, idLabel, badge])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 3
        stack.setCustomSpacing(12, after: iconView)
        stack.setCustomSpacing(10, after: idLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let stackBottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        stackBottom.priority = UILayoutPriority(999)   // 自适应前的临时 frame 偏矮时不报约束冲突
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: LH.Icon.header),
            iconView.heightAnchor.constraint(equalToConstant: LH.Icon.header),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            // 1.5.7：上下边距撑起高度，由 ConfigViewController 用 systemLayoutSizeFitting 自适应。
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stackBottom
        ])
    }

    func configure(service: LaunchService, badgeText: String, badgeColor: UIColor) {
        nameLabel.text = service.name
        idLabel.text = !service.bundle.isEmpty ? service.bundle : (service.path.isEmpty ? nil : service.path)
        idLabel.isHidden = idLabel.text == nil
        badge.text = badgeText
        LH.Chip.style(badge, color: badgeColor)
        // SpringBoard 固定用主屏幕入口的房子图标，不取应用图标。
        if service.path == LaunchService.SpringBoard.path && service.bundle == LaunchService.SpringBoard.bundle {
            iconView.image = SettingsIcon.make(["house.fill"], tint: .brand, side: LH.Icon.header, pointSize: 36, glyph: 16)
            return
        }
        let fallback: UIImage?
        if service.isAppExtension {
            fallback = SettingsIcon.make(AppExtensionCatalog.pointSymbols(service.extensionPoint), tint: .brand,
                                         side: LH.Icon.header, pointSize: 36, glyph: 16)
        } else if service.bundle.isEmpty && service.path.isEmpty {
            fallback = SettingsIcon.make(["slider.horizontal.3"], tint: .brand, side: LH.Icon.header, pointSize: 36, glyph: 16)
        } else if service.bundle.isEmpty {
            fallback = SettingsIcon.make(["gearshape.2.fill", "gear"], tint: .brand, side: LH.Icon.header, pointSize: 36, glyph: 16)
        } else {
            fallback = SettingsIcon.make(["app.fill", "square.fill"], tint: .brand, side: LH.Icon.header, pointSize: 36, glyph: 16)
        }
        // 1.6.0：扩展页面用宿主 App 的图标（扩展没有自己的主屏幕图标）。
        let iconBundle = service.iconBundle
        currentIconBundle = iconBundle
        iconView.image = AppIconLoader.cached(iconBundle) ?? fallback
        if !iconBundle.isEmpty, AppIconLoader.cached(iconBundle) == nil {
            AppIconLoader.load(iconBundle) { [weak self] image in
                guard let self = self, let image = image, self.currentIconBundle == iconBundle else { return }
                UIView.transition(with: self.iconView, duration: 0.15, options: .transitionCrossDissolve,
                                  animations: { self.iconView.image = image })
            }
        }
    }
}

final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9) {
        didSet { invalidateIntrinsicContentSize() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        layer.masksToBounds = true
    }

    /// 胶囊圆角在自身布局时按当前高度设置，首帧和动态字体变化后都正确。
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

/// 1.5.8：作者弹窗。自定义居中卡片（半透明遮罩 + 圆角卡片），淡入 + 轻微缩放的弹簧动画；点遮罩、「好」或
/// VoiceOver 双指 Z 手势关闭。两行作者信息可点，打开对应 GitHub 主页。
final class CreditsViewController: UIViewController {
    private let dimView = UIView()
    private let card = UIView()
    private var dismissing = false

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static var cardColor: UIColor {
        if #available(iOS 13.0, *) { return .secondarySystemGroupedBackground }
        return .white
    }
    private static var groupColor: UIColor {
        if #available(iOS 13.0, *) { return .tertiarySystemGroupedBackground }
        return UIColor(white: 0.95, alpha: 1)
    }
    private static var separatorColor: UIColor {
        if #available(iOS 13.0, *) { return .separator }
        return UIColor(white: 0.78, alpha: 1)
    }
    private static var tertiaryColor: UIColor {
        if #available(iOS 13.0, *) { return .tertiaryLabel }
        return UIColor(white: 0.7, alpha: 1)
    }
    static var highlightColor: UIColor {
        if #available(iOS 13.0, *) { return .systemFill }
        return UIColor(white: 0.85, alpha: 1)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        dimView.alpha = 0
        dimView.isAccessibilityElement = false
        dimView.translatesAutoresizingMaskIntoConstraints = false
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(close)))
        view.addSubview(dimView)

        card.backgroundColor = Self.cardColor
        card.layer.cornerRadius = LH.Radius.card
        if #available(iOS 13.0, *) { card.layer.cornerCurve = .continuous }
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.18
        card.layer.shadowRadius = 24
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.accessibilityViewIsModal = true
        view.addSubview(card)

        // 顶部：64pt libhooker 图标（与首页头图同一张图、同样 squircle 裁切），带轻微阴影。
        let logo = UIImageView(image: UIImage(named: "LibhookerLogo"))
        logo.contentMode = .scaleAspectFill
        logo.layer.cornerRadius = LH.Radius.icon(LH.Icon.logo)
        if #available(iOS 13.0, *) { logo.layer.cornerCurve = .continuous }
        logo.clipsToBounds = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.isAccessibilityElement = false
        let logoShadow = UIView()
        logoShadow.translatesAutoresizingMaskIntoConstraints = false
        logoShadow.layer.shadowColor = UIColor(lhHex: 0x140A50).cgColor
        logoShadow.layer.shadowOpacity = 0.25
        logoShadow.layer.shadowRadius = 8
        logoShadow.layer.shadowOffset = CGSize(width: 0, height: 4)
        logoShadow.addSubview(logo)

        let titleLabel = UILabel()
        titleLabel.text = "libhooker Configurator"
        titleLabel.font = LHFont.scaled(17, .semibold, style: .headline)
        titleLabel.textColor = ThemeManager.labelColour
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.lhAdjustsFontForContentSize()
        titleLabel.accessibilityTraits = .header

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let versionChip = PaddedLabel()
        LH.Chip.style(versionChip, color: .lhAccent, font: LHFont.monoDigits(13, .semibold))
        versionChip.text = String(localizationKey: "Version") + " " + version
        versionChip.isHidden = version.isEmpty

        // 内嵌分组：两行纯文字（角色在上、名字在下），右侧小箭头，整行可点。
        let group = UIView()
        group.backgroundColor = Self.groupColor
        group.layer.cornerRadius = LH.Radius.inset
        if #available(iOS 13.0, *) { group.layer.cornerCurve = .continuous }
        group.clipsToBounds = true
        let rows = [
            CreditRow(role: String(localizationKey: "Credits Original Author Role"), name: "CoolStar",
                      url: URL(string: "https://github.com/coolstar")!, chevronColor: Self.tertiaryColor),
            CreditRow(role: String(localizationKey: "Credits Configurator Role"), name: "Doimty",
                      url: URL(string: "https://github.com/doimty")!, chevronColor: Self.tertiaryColor)
        ]
        let separator = UIView()
        separator.backgroundColor = Self.separatorColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        let rowStack = UIStackView(arrangedSubviews: rows)
        rowStack.axis = .vertical
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(rowStack)
        group.addSubview(separator)

        let okButton = UIButton(type: .custom)
        okButton.setTitle(String(localizationKey: "Ok"), for: .normal)
        okButton.setTitleColor(.white, for: .normal)
        okButton.setTitleColor(UIColor.white.withAlphaComponent(0.7), for: .highlighted)
        okButton.titleLabel?.font = LHFont.scaled(17, .semibold)
        okButton.titleLabel?.lhAdjustsFontForContentSize()
        okButton.backgroundColor = .lhAccent
        okButton.layer.cornerRadius = LH.Size.button / 2
        okButton.translatesAutoresizingMaskIntoConstraints = false
        okButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        // 内容放进滚动视图：超大动态字体下卡片不超出屏幕，可滚动；平时按内容高度。
        let content = UIStackView(arrangedSubviews: [logoShadow, titleLabel, versionChip, group])
        content.axis = .vertical
        content.alignment = .center
        content.spacing = 8
        content.setCustomSpacing(16, after: logoShadow)
        content.setCustomSpacing(24, after: versionChip)
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.addSubview(content)
        card.addSubview(scroll)
        card.addSubview(okButton)

        let fitHeight = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        fitHeight.priority = .defaultHigh
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 320)
        preferredWidth.priority = .defaultHigh
        let guide: UILayoutGuide
        if #available(iOS 11.0, *) { guide = view.safeAreaLayoutGuide } else { guide = view.layoutMarginsGuide }
        NSLayoutConstraint.activate([
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
            preferredWidth,
            card.heightAnchor.constraint(lessThanOrEqualTo: guide.heightAnchor, constant: -48),

            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
            fitHeight,
            content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor),

            okButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 24),
            okButton.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            okButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
            okButton.heightAnchor.constraint(greaterThanOrEqualToConstant: LH.Size.button),
            okButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),

            logoShadow.widthAnchor.constraint(equalToConstant: LH.Icon.logo),
            logoShadow.heightAnchor.constraint(equalToConstant: LH.Icon.logo),
            logo.leadingAnchor.constraint(equalTo: logoShadow.leadingAnchor),
            logo.trailingAnchor.constraint(equalTo: logoShadow.trailingAnchor),
            logo.topAnchor.constraint(equalTo: logoShadow.topAnchor),
            logo.bottomAnchor.constraint(equalTo: logoShadow.bottomAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor),
            group.widthAnchor.constraint(equalTo: content.widthAnchor),

            rowStack.topAnchor.constraint(equalTo: group.topAnchor),
            rowStack.bottomAnchor.constraint(equalTo: group.bottomAnchor),
            rowStack.leadingAnchor.constraint(equalTo: group.leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: group.trailingAnchor),
            separator.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: group.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            separator.centerYAnchor.constraint(equalTo: rows[0].bottomAnchor)
        ])
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIView.animate(withDuration: 0.2) { self.dimView.alpha = 1 }
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.card.alpha = 1
            self.card.transform = .identity
        }, completion: nil)
        UIAccessibility.post(notification: .screenChanged, argument: card)
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    @objc func close() {
        guard !dismissing else { return }
        dismissing = true
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState], animations: {
            self.dimView.alpha = 0
            self.card.alpha = 0
            self.card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        }, completion: { _ in
            self.dismiss(animated: false)
        })
    }
}

/// 作者弹窗里的一行：角色（13 secondaryLabel）在上、名字（17 semibold）在下，右侧小箭头；按下高亮，点开链接。
final class CreditRow: UIControl {
    private let url: URL

    init(role: String, name: String, url: URL, chevronColor: UIColor) {
        self.url = url
        super.init(frame: .zero)
        let roleLabel = UILabel()
        roleLabel.text = role
        roleLabel.font = LHFont.scaled(13, .regular, style: .footnote)
        roleLabel.textColor = .lhSecondaryLabel
        roleLabel.numberOfLines = 0
        roleLabel.lhAdjustsFontForContentSize()
        let nameLabel = UILabel()
        nameLabel.text = name
        nameLabel.font = LHFont.scaled(17, .semibold)
        nameLabel.textColor = ThemeManager.labelColour
        nameLabel.numberOfLines = 0
        nameLabel.lhAdjustsFontForContentSize()
        let texts = UIStackView(arrangedSubviews: [roleLabel, nameLabel])
        texts.axis = .vertical
        texts.spacing = 0
        texts.isUserInteractionEnabled = false
        texts.translatesAutoresizingMaskIntoConstraints = false
        addSubview(texts)
        let arrow = UIImageView()
        if #available(iOS 13.0, *) {
            arrow.image = UIImage(systemName: "arrow.up.right",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        }
        arrow.tintColor = chevronColor
        arrow.isUserInteractionEnabled = false
        arrow.translatesAutoresizingMaskIntoConstraints = false
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(arrow)
        NSLayoutConstraint.activate([
            texts.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            texts.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            texts.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: arrow.leadingAnchor, constant: -8),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            arrow.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
        ])
        addTarget(self, action: #selector(openLink), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = role + ", " + name
        accessibilityTraits = [.link, .button]
        accessibilityHint = url.absoluteString
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? CreditsViewController.highlightColor : .clear }
    }

    @objc private func openLink() {
        if #available(iOS 10.0, *) { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
    }
}

// MARK: - 1.6.0 自定义弹窗

/// 1.6.0：替代 UIAlertController，与作者弹窗同一套外观（半透明遮罩、18pt 圆角卡片、胶囊按钮、弹簧动画）。
/// 接口与 UIAlertController 相同（title/message/preferredStyle、addAction、actions、preferredAction），
/// 两种样式都显示为居中卡片；按钮在动作执行前先收起弹窗，所以 handler 里可以接着弹下一个。
final class LHAlertAction {
    enum Style { case `default`, cancel, destructive }
    let title: String
    let style: Style
    fileprivate let handler: ((LHAlertAction) -> Void)?
    /// 长按该按钮时触发（用于备份列表的长按删除）；与单击 handler 互斥。
    var longPressHandler: ((LHAlertAction) -> Void)?

    init(title: String?, style: Style, handler: ((LHAlertAction) -> Void)? = nil) {
        self.title = title ?? ""
        self.style = style
        self.handler = handler
    }
}

final class LHAlertController: UIViewController {
    enum Style { case alert, actionSheet }

    private let titleText: String?
    private let messageText: String?
    private let style: Style
    private(set) var actions: [LHAlertAction] = []
    var preferredAction: LHAlertAction?

    private let dimView = UIView()
    private let card = UIView()
    private var dismissing = false
    /// 长按触发后拦截紧随的 touchUpInside，避免长按松手误点单击。
    private var suppressedTap = false
    /// 1.6.0：卡片里嵌一个表格页（标题与按钮之间），例如白名单设置；高度跟随表格内容，超出时表格内部滚动。
    var contentController: UITableViewController?
    private var contentHeight: NSLayoutConstraint?
    private var contentSizeObservation: NSKeyValueObservation?

    /// 可选内嵌输入框（备份备注/改名）；未调用 addTextField 时为 nil。
    private var alertTextField: UITextField?

    init(title: String?, message: String?, preferredStyle: Style) {
        titleText = title
        messageText = message
        style = preferredStyle
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        modalPresentationCapturesStatusBarAppearance = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func addAction(_ action: LHAlertAction) { actions.append(action) }

    /// 挂一个内嵌输入框，配置闭包内可设置占位符/初始值等；未调用则无输入框。
    func addTextField(_ configure: (UITextField) -> Void) {
        let field = UITextField()
        configure(field)
        alertTextField = field
    }

    /// 读取当前输入框文本；无输入框时返回空串。
    var text: String { alertTextField?.text ?? "" }

    private static var cardColor: UIColor {
        if #available(iOS 13.0, *) { return .secondarySystemGroupedBackground }
        return .white
    }
    private static var neutralColor: UIColor {
        if #available(iOS 13.0, *) { return .tertiarySystemFill }
        return UIColor(white: 0.93, alpha: 1)
    }
    private static var dangerColor: UIColor {
        if #available(iOS 13.0, *) { return .systemRed }
        return .red
    }

    private func makeButton(_ action: LHAlertAction) -> UIButton {
        let button = UIButton(type: .custom)
        button.setTitle(action.title, for: .normal)
        button.titleLabel?.font = LHFont.scaled(17, action.style == .cancel ? .regular : .semibold)
        button.titleLabel?.lhAdjustsFontForContentSize()
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.contentEdgeInsets = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        button.layer.cornerRadius = LH.Size.button / 2
        if #available(iOS 13.0, *) { button.layer.cornerCurve = .continuous }
        let filled = action === preferredAction
        let tint: UIColor = action.style == .destructive ? Self.dangerColor : .lhAccent
        let text: UIColor
        switch action.style {
        case .cancel:
            button.backgroundColor = Self.neutralColor
            text = ThemeManager.labelColour
        case .default, .destructive:
            button.backgroundColor = filled ? tint : tint.withAlphaComponent(LH.Chip.backgroundAlpha)
            text = filled ? .white : (action.style == .destructive ? LH.Color.dangerText : tint)
        }
        button.setTitleColor(text, for: .normal)
        button.setTitleColor(text.withAlphaComponent(0.6), for: .highlighted)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: LH.Size.button).isActive = true
        button.addTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
        button.tag = actions.firstIndex { $0 === action } ?? 0
        if action.longPressHandler != nil {
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(buttonLongPressed(_:)))
            longPress.minimumPressDuration = 0.5
            button.addGestureRecognizer(longPress)
        }
        return button
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        dimView.alpha = 0
        dimView.isAccessibilityElement = false
        dimView.translatesAutoresizingMaskIntoConstraints = false
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dimTapped)))
        view.addSubview(dimView)

        card.backgroundColor = contentController == nil ? Self.cardColor : ThemeManager.backgroundColour
        card.layer.cornerRadius = LH.Radius.card
        if #available(iOS 13.0, *) { card.layer.cornerCurve = .continuous }
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.18
        card.layer.shadowRadius = 24
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.accessibilityViewIsModal = true
        view.addSubview(card)

        var texts: [UIView] = []
        if let titleText, !titleText.isEmpty {
            let label = UILabel()
            label.text = titleText
            label.font = LHFont.scaled(17, .semibold, style: .headline)
            label.textColor = ThemeManager.labelColour
            label.textAlignment = .center
            label.numberOfLines = 0
            label.lhAdjustsFontForContentSize()
            label.accessibilityTraits = .header
            texts.append(label)
        }
        if let messageText, !messageText.isEmpty {
            let label = UILabel()
            label.text = messageText
            label.font = LHFont.scaled(14, .regular, style: .subheadline)
            label.textColor = .lhSecondaryLabel
            label.textAlignment = .center
            label.numberOfLines = 0
            label.lhAdjustsFontForContentSize()
            texts.append(label)
        }
        let content = UIStackView(arrangedSubviews: texts)
        content.axis = .vertical
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.addSubview(content)
        card.addSubview(scroll)

        // 取消放在最后；提示框只有两个按钮时左右并排（取消在左），其余竖排。
        if actions.isEmpty { addAction(LHAlertAction(title: String(localizationKey: "Ok"), style: .cancel)) }
        let cancels = actions.filter { $0.style == .cancel }, others = actions.filter { $0.style != .cancel }
        let horizontal = style == .alert && actions.count == 2
        let buttons = (horizontal ? cancels + others : others + cancels).map(makeButton)
        let buttonStack = UIStackView(arrangedSubviews: buttons)
        buttonStack.axis = horizontal ? .horizontal : .vertical
        buttonStack.distribution = horizontal ? .fillEqually : .fill
        buttonStack.spacing = horizontal ? 12 : 10
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(buttonStack)

        // 嵌入的表格页：放在文字与按钮之间，左右贴边（表格自带内边距）。
        var below: NSLayoutYAxisAnchor = scroll.bottomAnchor
        var gap: CGFloat = texts.isEmpty ? 0 : 20
        if let child = contentController {
            addChild(child)
            let table = child.tableView!
            table.translatesAutoresizingMaskIntoConstraints = false
            table.backgroundColor = .clear
            table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))
            if #available(iOS 15.0, *) { table.sectionHeaderTopPadding = 0 }
            card.addSubview(table)
            child.didMove(toParent: self)
            let height = table.heightAnchor.constraint(equalToConstant: 200)
            height.priority = .defaultHigh
            contentHeight = height
            NSLayoutConstraint.activate([
                table.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: texts.isEmpty ? 8 : 4),
                table.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                table.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                height
            ])
            contentSizeObservation = table.observe(\.contentSize, options: [.initial, .new]) { [weak self] table, _ in
                DispatchQueue.main.async { self?.contentHeight?.constant = ceil(table.contentSize.height) }
            }
            below = table.bottomAnchor
            gap = 4
        }

        // 内嵌输入框：放在文字/表格与按钮之间，填色圆角长条。
        if let field = alertTextField {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.borderStyle = .roundedRect
            field.font = LHFont.scaled(16, .regular)
            field.autocorrectionType = .no
            field.returnKeyType = .done
            card.addSubview(field)
            NSLayoutConstraint.activate([
                field.topAnchor.constraint(equalTo: below, constant: gap),
                field.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
                field.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
                field.heightAnchor.constraint(equalToConstant: 44)
            ])
            below = field.bottomAnchor
            gap = 12
        }

        let fitHeight = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        fitHeight.priority = .defaultHigh
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: contentController == nil ? 320 : 360)
        preferredWidth.priority = .defaultHigh
        let guide: UILayoutGuide
        if #available(iOS 11.0, *) { guide = view.safeAreaLayoutGuide } else { guide = view.layoutMarginsGuide }
        NSLayoutConstraint.activate([
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
            preferredWidth,
            card.heightAnchor.constraint(lessThanOrEqualTo: guide.heightAnchor, constant: -48),

            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: texts.isEmpty ? 0 : 24),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
            fitHeight,
            content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor),

            buttonStack.topAnchor.constraint(equalTo: below, constant: gap),
            buttonStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            buttonStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            buttonStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20)
        ])
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        UIView.animate(withDuration: 0.2) { self.dimView.alpha = 1 }
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.card.alpha = 1
            self.card.transform = .identity
        }, completion: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIAccessibility.post(notification: .screenChanged, argument: card)
    }

    private var cancelAction: LHAlertAction? { actions.first { $0.style == .cancel } }

    override func accessibilityPerformEscape() -> Bool {
        guard let cancel = cancelAction else { return false }
        finish(with: cancel)
        return true
    }

    @objc private func dimTapped() {
        if let cancel = cancelAction { finish(with: cancel) }
    }

    @objc private func buttonTapped(_ sender: UIButton) {
        if suppressedTap { suppressedTap = false; return }
        guard actions.indices.contains(sender.tag) else { return }
        finish(with: actions[sender.tag])
    }

    @objc private func buttonLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard let button = gesture.view as? UIButton,
              actions.indices.contains(button.tag) else { return }
        switch gesture.state {
        case .began:
            suppressedTap = true
            actions[button.tag].longPressHandler?(actions[button.tag])
        case .ended, .cancelled, .failed:
            // 手势被取消时没有 touchUpInside 收尾，这里复位避免吞掉下一次单击。
            suppressedTap = false
        default: break
        }
    }

    private func finish(with action: LHAlertAction) {
        guard !dismissing else { return }
        dismissing = true
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState], animations: {
            self.dimView.alpha = 0
            self.card.alpha = 0
            self.card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        }, completion: { _ in
            self.dismiss(animated: false) { action.handler?(action) }
        })
    }
}
