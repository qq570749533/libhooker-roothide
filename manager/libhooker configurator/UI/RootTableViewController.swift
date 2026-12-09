//
//  RootTableViewController.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//

import UIKit

class RootTableViewController: BaseTableViewController {
    private enum GlobalRow { case tweaks, oldABI, web, compatibility, defaults, reset }
    private var globalRows: [GlobalRow] {
        #if LHC_ROOTHIDE
        return [.tweaks]   // 1.5.6：插件与网页插件合成一行两个开关卡片
        #else
        return Self.showOldABI ? [.tweaks, .oldABI, .web, .compatibility, .defaults, .reset]
                               : [.tweaks, .web, .compatibility, .defaults, .reset]
        #endif
    }
    #if LHC_ROOTHIDE
    private let moreRows: [GlobalRow] = [.defaults, .reset]
    private let moreSection = 3
    #else
    private let moreRows: [GlobalRow] = []
    private let moreSection = -1
    #endif
    private let titleLabel = UILabel()
    /// 顶栏背景与小标题共用的淡入进度（0 = 透明，1 = 不透明），量化后才重设外观。
    private var barProgress: CGFloat = -1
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
        navigationItem.titleView = titleLabel
        // 1.5.7：iOS 13/14 的 scrollEdgeAppearance 只对大标题生效，所以 standard/compact/scrollEdge
        // 全部由 updateScrollChrome() 按同一进度插值；iOS 12 保持系统默认顶栏（降级）。
        updateScrollChrome()
        #endif
        tweaksObserver = NotificationCenter.default.addObserver(forName: Notification.Name("tweaksEnabled"),
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded else { return }
            UIView.performWithoutAnimation {
                self.tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
            }
        }
        #if !LHC_ROOTHIDE
        navigationItem.largeTitleDisplayMode = .automatic
        #endif
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localizationKey: "Apply"), style: .done,
                                                            target: self, action: #selector(showAlert(_:)))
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
            self.tableView.reloadData()
        }
        DeviceInfo.shared.refreshPackagesList(completion: finished)
        LHUserDefaults.standard.reloadAsync { [weak self] success in
            if success { self?.preferencesReady = true }
            finished()
        }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let enabled = (indexPath.section != 1 && indexPath.section != moreSection) || preferencesReady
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
    private func updateScrollChrome() {
        guard isViewLoaded else { return }
        var progress: CGFloat = 0
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            let hero = tableView.rectForRow(at: IndexPath(row: 0, section: 0))
            let heroBottom = hero.maxY - tableView.contentOffset.y - tableView.adjustedContentInset.top
            progress = max(0, min(1, (40 - heroBottom) / 40))
        }
        titleLabel.alpha = progress
        let quantized = (progress * 20).rounded() / 20
        guard quantized != barProgress else { return }
        barProgress = quantized
        if #available(iOS 13.0, *) {
            let appearance = UINavigationBarAppearance()
            appearance.configureWithTransparentBackground()
            if quantized > 0 {
                appearance.backgroundColor = UIColor.lhFaded(.systemGroupedBackground, by: 0.94 * quantized)
                appearance.shadowColor = UIColor.lhFaded(.separator, by: quantized)
            }
            navigationItem.standardAppearance = appearance
            navigationItem.compactAppearance = appearance
            navigationItem.scrollEdgeAppearance = appearance
            if #available(iOS 15.0, *) { navigationItem.compactScrollEdgeAppearance = appearance }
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
        titleLabel.sizeToFit()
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
            let row = moreRows[indexPath.row]
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "DefaultCell")
            cell.textLabel?.text = String(localizationKey: row == .reset ? "Reset Configuration" : "Default Configuration")
            cell.textLabel?.textColor = row == .reset ? .systemRed : ThemeManager.labelColour
            cell.textLabel?.font = LHFont.body()
            cell.textLabel?.lhAdjustsFontForContentSize()
            cell.accessoryView = nil
            cell.accessoryType = row == .reset ? .none : .disclosureIndicator
            cell.imageView?.image = row == .reset ? SettingsIcon.make(["arrow.counterclockwise"], color: .systemRed)
                                                  : SettingsIcon.make(["slider.horizontal.3"], color: .systemGray)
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
                cell.imageView?.image = SettingsIcon.make(["bolt.fill"], color: .systemGreen)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .web:
                let cell = SettingsSwitchTableViewCell()
                cell.textLabel?.text = String(localizationKey: "Allow tweaks in webpages")
                cell.defaultKey = "webProcessTweaks"
                cell.imageView?.image = SettingsIcon.make(["globe"], color: .systemBlue)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
            case .oldABI:
                #if !LHC_ROOTHIDE
                let cell = OldABIEnabledSwitch()
                cell.textLabel?.text = String(localizationKey: "Old ABI Patch")
                cell.imageView?.image = SettingsIcon.make(["wrench.and.screwdriver.fill", "wrench.fill"], color: .systemPink)
                cell.presentVC = self
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                return cell
                #else
                return UITableViewCell()
                #endif
            case .compatibility, .defaults, .reset:
                let cell = reusableCell(withStyle: .default, reuseIdentifier: "DefaultCell")
                let row = globalRows[indexPath.row]
                let key: String
                switch row {
                case .compatibility: key = "Tweak Compatibility"
                case .defaults: key = "Default Configuration"
                default: key = "Reset Configuration"
                }
                cell.textLabel?.text = String(localizationKey: key)
                cell.textLabel?.textColor = row == .reset ? .systemRed : ThemeManager.labelColour
                cell.accessoryView = nil
                cell.accessoryType = row == .reset ? .none : .disclosureIndicator
                switch row {
                case .compatibility: cell.imageView?.image = SettingsIcon.make(["checkmark.shield.fill", "checkmark.circle.fill"], color: .systemTeal)
                case .defaults: cell.imageView?.image = SettingsIcon.make(["slider.horizontal.3"], color: .systemGray)
                default: cell.imageView?.image = SettingsIcon.make(["arrow.counterclockwise"], color: .systemRed)
                }
                return cell
            }
        }
        let cell = reusableCell(withStyle: .value1, reuseIdentifier: "ProcessCell")
        cell.textLabel?.text = String(localizationKey: ["SpringBoard", "Applications", "Daemons"][indexPath.row])
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        cell.textLabel?.font = LHFont.body()
        cell.detailTextLabel?.font = LHFont.body()
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.lhAdjustsFontForContentSize()
        cell.accessoryView = nil
        switch indexPath.row {
        case 0:
            cell.detailTextLabel?.text = ConfigSummary.isCustomized(.SpringBoard) ? String(localizationKey: "Customized") : nil
        case 1:
            let count = ConfigSummary.customizedBundles.subtracting([LaunchService.SpringBoard.bundle]).count
            cell.detailTextLabel?.text = count > 0 ? String(format: String(localizationKey: "%d customized"), count) : nil
        default:
            let springPath = LHPaths.logical(LaunchService.SpringBoard.path)
            let count = ConfigSummary.customizedPaths.subtracting([springPath]).count
            cell.detailTextLabel?.text = count > 0 ? String(format: String(localizationKey: "%d customized"), count) : nil
        }
        switch indexPath.row {
        case 0: cell.imageView?.image = SettingsIcon.make(["house.fill"], color: .darkGray)
        case 1: cell.imageView?.image = SettingsIcon.make(["square.grid.2x2.fill", "square.grid.2x2", "app.fill"], color: .systemIndigo)
        default: cell.imageView?.image = SettingsIcon.make(["cpu", "gearshape.2.fill"], color: .systemOrange)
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
        case 2: return String(localizationKey: "Process Configuration")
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
            case .reset:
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
                        self.tableView.reloadData()
                    } else {
                        self.showPreferenceError()
                    }
                })
                alert.addAction(UIAlertAction(title: String(localizationKey: "No"), style: .cancel))
                present(alert, animated: true)
            default: break
            }
            return
        }
        if indexPath.row == 0 { showConfiguration(for: .SpringBoard); return }
        let controller: LaunchServiceListView
        if #available(iOS 13.0, *) { controller = LaunchServiceListView(style: .insetGrouped) }
        else { controller = LaunchServiceListView(style: .grouped) }
        controller.serviceFilter = indexPath.row == 1 ? .apps : .daemons
        navigationController?.pushViewController(controller, animated: true)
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

    static func make(_ symbols: [String], color: UIColor, side: CGFloat = 29, corner: CGFloat = 9,
                     pointSize: CGFloat = 14, glyph: CGFloat = 16) -> UIImage? {
        guard #available(iOS 13.0, *) else { return nil }
        let danger = color == .systemRed
        let key = symbols.joined(separator: "|") + (danger ? "#red" : "#brand") + "#\(side)"
        if let cached = cache[key] { return cached }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let symbol = symbols.lazy.compactMap({ UIImage(systemName: $0, withConfiguration: config) }).first?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let top = danger ? dangerTop : brandTop, bottom = danger ? dangerBottom : brandBottom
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
    static let radius: CGFloat = 18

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
        let side: CGFloat = 29
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            UIBezierPath(roundedRect: rect, cornerRadius: 7).addClip()
            icon.draw(in: rect)
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// 读取当前配置里哪些进程有独立记录（只读，不回退到默认记录）。
enum ConfigSummary {
    private static var configs: [String: Any] { LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:] }

    static var customizedBundles: Set<String> {
        Set((configs["bundles"] as? [String: Any] ?? [:]).keys)
    }

    static var customizedPaths: Set<String> {
        Set((configs["paths"] as? [String: Any] ?? [:]).keys)
    }

    static func record(for service: LaunchService) -> [String: Any]? {
        if !service.bundle.isEmpty, let r = (configs["bundles"] as? [String: Any])?[service.bundle] as? [String: Any] { return r }
        let path = LHPaths.logical(service.path)
        guard !path.isEmpty else { return nil }
        return (configs["paths"] as? [String: Any])?[path] as? [String: Any]
    }

    static func isCustomized(_ service: LaunchService) -> Bool {
        if !service.bundle.isEmpty, customizedBundles.contains(service.bundle) { return true }
        let path = LHPaths.logical(service.path)
        return !path.isEmpty && customizedPaths.contains(path)
    }
}

enum Haptics {
    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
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
        card.layer.cornerRadius = 22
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
        logoView.layer.cornerRadius = 14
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
        titleLabel.font = LHFont.scaled(26, .bold)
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
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            glow.widthAnchor.constraint(equalToConstant: 220),
            glow.heightAnchor.constraint(equalToConstant: 220),
            glow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: 60),
            glow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: 80),
            logoShadow.widthAnchor.constraint(equalToConstant: 62),
            logoShadow.heightAnchor.constraint(equalToConstant: 62),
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
        row.spacing = 12
        row.distribution = .fillEqually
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
        layer.cornerRadius = 20
        if #available(iOS 13.0, *) { layer.cornerCurve = .continuous }
        // 小图标统一渲染为品牌紫渐变（只有 .systemRed 走红色），参数写明实际颜色。
        let icon = UIImageView(image: SettingsIcon.make([symbol], color: SettingsIcon.brandTop, side: 34, corner: 10))
        let titleLabel = UILabel()
        titleLabel.text = String(localizationKey: title)
        titleLabel.font = LHFont.scaled(15, .semibold)
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8
        titleLabel.lhAdjustsFontForContentSize()
        let subLabel = UILabel()
        subLabel.text = String(localizationKey: subtitle)
        subLabel.font = LHFont.scaled(12, .regular)
        subLabel.textColor = .lhSecondaryLabel
        subLabel.lhAdjustsFontForContentSize()
        toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
        for v in [icon, titleLabel, subLabel, toggle] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 34),
            icon.heightAnchor.constraint(equalToConstant: 34),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            toggle.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            titleLabel.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 10),
            subLabel.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
        // 1.5.7：整张卡片可点；无障碍合并为一个元素，读作「插件, 所有进程, 开」。
        let tap = UITapGestureRecognizer(target: self, action: #selector(tileTapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityLabel = spokenTitle
    }

    func reload() { toggle.isOn = LHUserDefaults.standard.bool(forKey: key) }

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
            toggle.isOn = LHUserDefaults.standard.bool(forKey: key)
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
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let idLabel = UILabel()
    private let badge = PaddedLabel()

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = 19
        if #available(iOS 13.0, *) { iconView.layer.cornerCurve = .continuous }
        iconView.clipsToBounds = true
        nameLabel.font = LHFont.scaled(22, .bold, style: .title2)
        nameLabel.textAlignment = .center
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.7
        nameLabel.lhAdjustsFontForContentSize()
        idLabel.font = LHFont.footnote()
        idLabel.textColor = .lhSecondaryLabel
        idLabel.textAlignment = .center
        idLabel.lineBreakMode = .byTruncatingMiddle
        idLabel.lhAdjustsFontForContentSize()
        badge.font = LHFont.scaled(12, .semibold, style: .caption1)
        badge.insets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        badge.lhAdjustsFontForContentSize()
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
            iconView.widthAnchor.constraint(equalToConstant: 84),
            iconView.heightAnchor.constraint(equalToConstant: 84),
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
        badge.textColor = badgeColor
        badge.backgroundColor = badgeColor.withAlphaComponent(0.15)
        let fallback: UIImage?
        if service.bundle.isEmpty && service.path.isEmpty {
            fallback = SettingsIcon.make(["slider.horizontal.3"], color: .systemGray, side: 84, corner: 19, pointSize: 36, glyph: 16)
        } else if service.bundle.isEmpty {
            fallback = SettingsIcon.make(["gearshape.2.fill", "gear"], color: .systemOrange, side: 84, corner: 19, pointSize: 36, glyph: 16)
        } else {
            fallback = SettingsIcon.make(["app.fill", "square.fill"], color: .systemIndigo, side: 84, corner: 19, pointSize: 36, glyph: 16)
        }
        iconView.image = AppIconLoader.cached(service.bundle) ?? fallback
        if !service.bundle.isEmpty, AppIconLoader.cached(service.bundle) == nil {
            let bundle = service.bundle
            AppIconLoader.load(bundle) { [weak self] image in
                guard let self = self, let image = image, self.idLabel.text == bundle else { return }
                self.iconView.image = image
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
