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
        return [.tweaks, .web, .defaults, .reset]
        #else
        return Self.showOldABI ? [.tweaks, .oldABI, .web, .compatibility, .defaults, .reset]
                               : [.tweaks, .web, .compatibility, .defaults, .reset]
        #endif
    }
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
        tweaksObserver = NotificationCenter.default.addObserver(forName: Notification.Name("tweaksEnabled"),
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded else { return }
            UIView.performWithoutAnimation {
                self.tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
            }
        }
        navigationItem.largeTitleDisplayMode = .automatic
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
        let enabled = indexPath.section != 1 || preferencesReady
        cell.isUserInteractionEnabled = enabled
        cell.contentView.alpha = enabled ? 1 : 0.5
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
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

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return globalRows.count
        case 2: return 3
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = reusableCell(withStyle: .default, reuseIdentifier: "HeroCell", cellClass: StatusHeroCell.self)
            cell.selectionStyle = .none
            let detail = DeviceInfo.shared.getJailbreakName() + " · iOS " + DeviceInfo.shared.iOSVersion()
            (cell as? StatusHeroCell)?.configure(version: DeviceInfo.shared.libhookerVersion(),
                                                 enabled: tweaksEnabled, detail: detail)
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
        case 0: cell.imageView?.image = SettingsIcon.make(["apps.iphone", "iphone"], color: .darkGray)
        case 1: cell.imageView?.image = SettingsIcon.make(["square.grid.2x2.fill", "square.grid.2x2", "app.fill"], color: .systemIndigo)
        default: cell.imageView?.image = SettingsIcon.make(["gearshape.2.fill", "gear"], color: .systemOrange)
        }
        cell.textLabel?.textColor = ThemeManager.labelColour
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
        if indexPath.section == 1 && !preferencesReady { return }
        if indexPath.section == 1 {
            switch globalRows[indexPath.row] {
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

    static func make(_ symbols: [String], color: UIColor, side: CGFloat = 29, corner: CGFloat = 7,
                     pointSize: CGFloat = 15, glyph: CGFloat = 19) -> UIImage? {
        guard #available(iOS 13.0, *) else { return nil }
        let key = symbols.joined(separator: "|") + "#" + color.description + "#\(side)"
        if let cached = cache[key] { return cached }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        guard let symbol = symbols.lazy.compactMap({ UIImage(systemName: $0, withConfiguration: config) }).first?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: corner).fill()
            let size = symbol.size
            let scale = min(1, glyph / max(size.width, size.height))
            let w = size.width * scale, h = size.height * scale
            symbol.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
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

/// 首页顶部状态卡片：大图标 + 版本 + 注入状态 + 越狱/系统信息。
final class StatusHeroCell: UITableViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let detailLabel = UILabel()

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.7
        statusLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .lhSecondaryLabel
        detailLabel.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [titleLabel, statusLabel, detailLabel])
        stack.axis = .vertical
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconView)
        contentView.addSubview(stack)
        let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 92)
        minHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 58),
            iconView.heightAnchor.constraint(equalToConstant: 58),
            stack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            minHeight
        ])
    }

    func configure(version: String, enabled: Bool, detail: String) {
        iconView.image = SettingsIcon.make(["bolt.fill"], color: enabled ? .systemGreen : .systemGray,
                                           side: 58, corner: 14, pointSize: 28, glyph: 32)
        titleLabel.text = "libhooker " + version
        statusLabel.text = "● " + String(localizationKey: enabled ? "Injecting" : "Injection Off")
        statusLabel.textColor = enabled ? .systemGreen : .lhSecondaryLabel
        detailLabel.text = detail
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
        iconView.layer.cornerRadius = 13
        iconView.clipsToBounds = true
        nameLabel.font = .systemFont(ofSize: 20, weight: .bold)
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.7
        idLabel.font = .systemFont(ofSize: 12)
        idLabel.textColor = .lhSecondaryLabel
        idLabel.lineBreakMode = .byTruncatingMiddle
        badge.font = .systemFont(ofSize: 12, weight: .semibold)
        badge.layer.cornerRadius = 9
        badge.clipsToBounds = true
        let badgeRow = UIStackView(arrangedSubviews: [badge, UIView()])
        let stack = UIStackView(arrangedSubviews: [nameLabel, idLabel, badgeRow])
        stack.axis = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(8, after: idLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        addSubview(stack)
        NSLayoutConstraint.activate([
            // 与 insetGrouped 分组的左边缘对齐（分组左右各缩进 20pt）。
            iconView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 20),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 60),
            iconView.heightAnchor.constraint(equalToConstant: 60),
            stack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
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
            fallback = SettingsIcon.make(["slider.horizontal.3"], color: .systemGray, side: 60, corner: 13, pointSize: 28, glyph: 32)
        } else if service.bundle.isEmpty {
            fallback = SettingsIcon.make(["gearshape.2.fill", "gear"], color: .systemOrange, side: 60, corner: 13, pointSize: 28, glyph: 34)
        } else {
            fallback = SettingsIcon.make(["app.fill", "square.fill"], color: .systemIndigo, side: 60, corner: 13, pointSize: 28, glyph: 32)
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
    var insets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}
