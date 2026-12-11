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
    /// 展示标题：优先中文包名 / 中文描述，回退英文包名或基名；仅用于显示与排序，不作主键。
    var title: String

    /// 1.5.8：只用于兜底——去掉前导/尾随空白（如 " Crane.dylib"）和 .dylib；保存仍用原始文件名。
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix(".dylib") ? String(trimmed.dropLast(6)) : trimmed
    }
}

class ConfigViewController: UITableViewController {
    private var enableTweaks = true
    private var customConfig = false
    private var allowDeny = 1
    /// 1.6.0：App 扩展页面「跟随宿主 App」——记录写成 {inheritBundle: 宿主}，注入端运行时读宿主记录。
    private var followHost = false
    /// 1.6.0：App 页面的「App 插件」（扩展）列表，后台枚举。
    private var extensions: [AppExtensionInfo] = []
    /// 1.6.0：上一次渲染到表格的结构。就地增删分区/行时以它为旧状态（不再从表格结构反推）。
    private struct Layout: Equatable { var enable: Bool; var custom: Bool; var follow: Bool; var row1: Bool }
    private var rendered: Layout?
    private var layout: Layout { Layout(enable: enableTweaks, custom: customConfig, follow: followHost || defaultLocked, row1: hasSecondRow) }
    /// 1.6.0 白名单：页面展示时生效的模式。模式在别处被切换后，这一页显示的已不是当前那套配置。
    private var mode: LHConfigMode = .deny
    private var shownMode: LHConfigMode?
    /// 1.6.0：customConfig 打开但 tweakConfigs 格式有误，注入端会忽略这份列表（等同不限制）。
    private var ignoredTweakList = false
    private var allowlist: Bool { mode == .allow }
    private var isDefaultPage: Bool { launchService.map { $0.bundle.isEmpty && $0.path.isEmpty } ?? false }
    /// 白名单模式下默认配置固定为「不注入」，页面只读。
    private var defaultLocked: Bool { allowlist && isDefaultPage }
    private var isExtension: Bool { launchService?.isAppExtension ?? false }
    /// 第 0 区第 1 行：扩展页面是「跟随宿主」开关；App 页面有扩展时是「App 插件」入口。
    private var hasSecondRow: Bool { isExtension || !extensions.isEmpty }
    /// 只有带 bundle id 的真正 App 才枚举扩展（不含扩展自身、守护进程和默认配置）。
    private var listsExtensions: Bool {
        guard let service = launchService, !service.isAppExtension, !service.bundle.isEmpty else { return false }
        return service.path.contains(".app/")
    }
    public var launchService: LaunchService?
    private var tweaksList: [TweakConfig] = []
    /// 1.6.1：搜索过滤后的可见插件行，section 2 数据源。
    private var visibleTweaks: [TweakConfig] = []
    private let searchController = UISearchController()
    /// 1.6.1：上一次快照到本次，插件行的顺序/集合是否变化（开启置顶重排后，就地按行刷新会错位，需整区重建）。
    private var section2OrderChanged = false
    private var currentRecord: [String: Any] = [:]
    private var filenames: [String] = []
    /// 本次目录读取是否成功。仅在成功时才把偏好里已不在目录中的卸载条目从展示列表剔除；
    /// 读取失败时保留旧条目，避免目录瞬时不可读导致整列消失。
    private var directoryScanSucceeded = false
    private var tweakListError: String?
    private var preferencesReady = false
    private var loading = false
    /// 1.5.8：已经用内存中的设置展示过一次。之后的后台刷新不再整页灰显、不禁用编辑
    /// （LHUserDefaults 的读取按 generation 防护，保存之后开始的旧读取不会覆盖保存）。
    private var hasShownSnapshot = false
    private var isInteractive: Bool { preferencesReady && (!loading || hasShownSnapshot) }
    private var refreshPending = false
    private var lastCompletedRefresh: TimeInterval = 0
    private var foregroundObserver: NSObjectProtocol?
    private let scanQueue = DispatchQueue(label: "libhooker.tweak-list", qos: .userInitiated)
    private let headerView = ProcessHeaderView(frame: CGRect(x: 0, y: 0, width: 320, height: 176))
    /// 顶栏小标题：头部离开后淡入。title 本身保留，给下一级页面的返回按钮用。
    private let titleLabel = UILabel()
    /// 1.5.9：titleView 换成透明容器，标题 alpha 设在容器里的 label 上。导航栏在 push/pop（含侧滑返回、
    /// 取消侧滑）时会自己把 titleView 的 alpha 动画到 1，直接淡 titleView 会被系统改回来，标题就忽闪。
    private let titleContainer = UIView()

    deinit {
        if let observer = foregroundObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 1.5.8：颜色都是动态色，只有字号变化才需要重排（进后台时系统的深浅色快照不再触发两次刷新）。
        guard traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory else { return }
        titleLabel.sizeToFit()
        titleContainer.frame.size = titleLabel.frame.size
        view.setNeedsLayout()
        reloadTable()
    }

    private func reloadTable() {
        tableView.reloadData()
        rendered = layout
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
            titleLabel.frame.origin = .zero
            titleContainer.frame = titleLabel.frame
            titleContainer.addSubview(titleLabel)
            navigationItem.titleView = titleContainer
            tableView.tableHeaderView = headerView
            updateHeader()
        }
        // 1.6.1：插件列表顶部搜索框（与应用程序子菜单同款）。
        searchController.loadViewIfNeeded()
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.enablesReturnKeyAutomatically = false
        searchController.searchBar.returnKeyType = .done
        searchController.searchBar.placeholder = String(localizationKey: "Search")
        searchController.searchBar.delegate = self
        definesPresentationContext = true
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        tableView.register(SettingsSwitchTableViewCell.self, forCellReuseIdentifier: "SwitchCell")
        tableView.register(SegmentedCell.self, forCellReuseIdentifier: "SegmentedCell")
        tableView.register(ConfigSwitch.self, forCellReuseIdentifier: "TweakCell")
        tableView.register(TweakFooterView.self, forHeaderFooterViewReuseIdentifier: "TweakFooter")
        tableView.register(ValueDisclosureCell.self, forCellReuseIdentifier: "PluginsCell")
        // 1.5.8：设置已在首页读过时直接用内存快照展示，不再每次进入先整页灰显再恢复。
        if LHUserDefaults.standard.hasLoaded, LHUserDefaults.standard.lastError == nil {
            preferencesReady = true
            applySnapshot()
            hasShownSnapshot = true
        }
        rendered = layout   // 表格首次加载就按这个结构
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

    override func numberOfSections(in tableView: UITableView) -> Int { sectionCount(layout) }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return hasSecondRow ? 2 : 1
        case 1: return customConfig ? 2 : 1
        case 2: return visibleTweaks.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.isUserInteractionEnabled = isInteractive
        cell.contentView.alpha = isInteractive ? 1 : 0.5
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
        guard navigationItem.titleView === titleContainer else { return }
        let headerBottom = headerView.frame.maxY - tableView.contentOffset.y - tableView.adjustedContentInset.top
        titleLabel.alpha = max(0, min(1, (40 - headerBottom) / 40))
        // 1.5.8：长名称不再压到右上角按钮，标题最宽为屏宽的一半（截断显示）。
        let fit = titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44)).width
        let width = min(fit, view.bounds.width * 0.5)
        if abs(titleLabel.frame.width - width) > 0.5 {
            titleLabel.frame.size.width = width
            titleContainer.frame.size = titleLabel.frame.size
        }
    }

    private func updateHeader() {
        guard let service = launchService else { return }
        let text: String
        let color: UIColor
        if followHost {
            text = String(localizationKey: "Following Host"); color = .lhAccent
        } else if allowlist {
            if isDefaultPage {
                text = String(localizationKey: "Default Configuration"); color = .systemGray
            } else if enableTweaks {
                text = String(localizationKey: customConfig ? "Allowed · Custom" : "Allowed"); color = .lhAccent
            } else {
                text = String(localizationKey: "Not Allowed"); color = .systemGray
            }
        } else if !enableTweaks {
            text = String(localizationKey: "Tweaks Off"); color = LH.Color.dangerText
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
        if let item = navigationItem.rightBarButtonItem {
            item.title = String(localizationKey: allowlist ? "Remove from Allowlist" : "Inherit")
            if defaultLocked { item.isEnabled = false }
        }
        view.setNeedsLayout()
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 2, !tweaksList.isEmpty else { return nil }
        let selected = tweaksList.filter { $0.state }.count
        return String(format: String(localizationKey: "Tweaks · %d/%d selected"), selected, tweaksList.count)
    }

    private func enablePressed(_ isOn: Bool) {
        guard isInteractive else { return }
        enableTweaks = isOn
        save()
    }

    private func overrideConfigPressed(_ isOn: Bool) {
        guard isInteractive else { return }
        customConfig = isOn
        save()
    }

    /// 1.6.0：打开 = 写跟随记录 {inheritBundle: 宿主, enableTweaks: false}；关闭 = 把扩展此刻实际生效的配置
    /// （按注入端规则解析：宿主记录；宿主没有记录或宿主自己也在跟随时 = 默认 / 白名单下不注入）另存为扩展
    /// 自己的记录。与继承的效果相同时 differsFromInherited 会删掉记录。
    private func followPressed(_ isOn: Bool) {
        guard isInteractive, let service = launchService, service.isAppExtension else { return }
        if !isOn {
            let configs = LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:]
            var start = LHProcessConfiguration.effectiveRecord(in: configs, bundle: service.bundle, path: service.path,
                                                               allowlist: allowlist)
                ?? (allowlist ? LHConfigMigration.blockedDefault : [:])
            start.removeValue(forKey: LHProcessConfiguration.inheritBundleKey)
            currentRecord = start
            enableTweaks = LHProcessConfiguration.recordEnabled(start, allowlist: allowlist)
            customConfig = LHStrict.bool(start["customConfig"]) ?? false
            allowDeny = LHStrict.int(start["allowDeny"]) == 0 ? 0 : 1
        }
        followHost = isOn
        save()
    }

    private func pluginsCountText() -> String { "\(extensions.count)" }

    private func showExtensions() {
        guard let service = launchService else { return }
        let controller: AppExtensionListView
        if #available(iOS 13.0, *) { controller = AppExtensionListView(style: .insetGrouped) }
        else { controller = AppExtensionListView(style: .grouped) }
        controller.host = service
        controller.extensions = extensions
        navigationController?.pushViewController(controller, animated: true)
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        indexPath == IndexPath(row: 1, section: 0) && !isExtension && !extensions.isEmpty
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath == IndexPath(row: 1, section: 0), !isExtension, !extensions.isEmpty, isInteractive else {
            tableView.deselectRow(at: indexPath, animated: true)
            return
        }
        showExtensions()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let selected = tableView.indexPathForSelectedRow { tableView.deselectRow(at: selected, animated: true) }
    }

    @objc private func useInheritedConfiguration() {
        guard isInteractive, let service = launchService else { return }
        let alert = allowlist
            ? LHAlertController(title: String(localizationKey: "Remove from Allowlist"),
                                message: String(localizationKey: "Remove this process's record. In allowlist mode it will no longer load any tweaks."),
                                preferredStyle: .alert)
            : LHAlertController(title: String(localizationKey: "Use Inherited Configuration"),
                                message: String(localizationKey: "Remove this process override and use the next matching path or default record."),
                                preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Yes"), style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            let defaults = LHUserDefaults.standard
            // 在锁内按最新文件决定（另一个 App 可能刚加了路径记录或切换了模式）。
            if self.allowlist { defaults.removeFromAllowlist(bundle: service.bundle, path: service.path) }
            else {
                defaults.updateActiveConfigs(in: .deny) {
                    LHProcessConfiguration.setting(nil, in: $0, bundle: service.bundle, path: service.path)
                }
            }
            let saved = defaults.synchronize()
            if !saved { self.showPreferenceError() }
            if saved, defaults.mode != self.mode {
                // 文件已被切换到另一种模式：这次修改没有写入（同 save()）。
                self.navigationController?.popToRootViewController(animated: true)
                return
            }
            Haptics.warning()
            self.applySnapshot()
            self.applyStateInPlace()   // 1.5.8：开关/分区带动画过渡，不整表硬切
        })
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    // 1.5.8：注册后复用单元格（以前每次 new），回调用闭包并在 prepareForReuse 清空。
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 && indexPath.row == 1 {
            if let service = launchService, service.isAppExtension {
                let cell = tableView.dequeueReusableCell(withIdentifier: "SwitchCell", for: indexPath) as! SettingsSwitchTableViewCell
                let host = service.hostName.isEmpty ? service.hostBundle : service.hostName
                cell.textLabel?.text = String(format: String(localizationKey: "Follow “%@”"), host)
                cell.imageView?.image = SettingsIcon.make(["link", "arrow.triangle.branch"], tint: .brand)
                cell.textLabel?.textColor = ThemeManager.labelColour
                cell.backgroundColor = ThemeManager.backgroundColour
                cell.control.isEnabled = true
                cell.control.lhSetOn(followHost, animated: false)
                cell.onChange = { [weak self] isOn in self?.followPressed(isOn) }
                return cell
            }
            let cell = tableView.dequeueReusableCell(withIdentifier: "PluginsCell", for: indexPath)
            cell.textLabel?.text = String(localizationKey: "App Plugins")
            cell.textLabel?.textColor = ThemeManager.labelColour
            cell.textLabel?.font = LHFont.body()
            cell.detailTextLabel?.text = pluginsCountText()
            cell.detailTextLabel?.textColor = .lhSecondaryLabel
            cell.detailTextLabel?.font = LHFont.body()
            cell.imageView?.image = SettingsIcon.make(["puzzlepiece.extension.fill", "puzzlepiece.fill", "square.stack.3d.up.fill"], tint: .brand)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .gray
            cell.backgroundColor = ThemeManager.backgroundColour
            return cell
        }
        if indexPath.section == 0 || (indexPath.section == 1 && indexPath.row == 0) {
            let cell = tableView.dequeueReusableCell(withIdentifier: "SwitchCell", for: indexPath) as! SettingsSwitchTableViewCell
            let enable = indexPath.section == 0
            cell.textLabel?.text = String(localizationKey: enable ? (allowlist && !isDefaultPage ? "Allow Injection" : "Enable Tweaks")
                                                                  : "Custom Tweak Selection")
            cell.imageView?.image = enable ? SettingsIcon.make(["bolt.fill"], tint: .brand)
                                           : SettingsIcon.make(["checklist", "list.bullet"], tint: .brand)
            cell.textLabel?.textColor = ThemeManager.labelColour
            cell.backgroundColor = ThemeManager.backgroundColour
            cell.control.isEnabled = !(enable && (followHost || defaultLocked))   // 跟随宿主 / 白名单默认配置：只显示
            cell.control.lhSetOn(enable ? enableTweaks : customConfig, animated: false)
            cell.onChange = { [weak self] isOn in
                if enable { self?.enablePressed(isOn) } else { self?.overrideConfigPressed(isOn) }
            }
            return cell
        }
        if indexPath.section == 1 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "SegmentedCell", for: indexPath) as! SegmentedCell
            cell.keys = [String(localizationKey: "Allow (0)"), String(localizationKey: "Deny (1)")]
            let index = min(max(allowDeny, 0), 1)
            if cell.segment.selectedSegmentIndex != index { cell.segment.selectedSegmentIndex = index }
            cell.backgroundColor = ThemeManager.backgroundColour
            cell.saveFunc = { [weak self] index in
                guard let self = self, self.isInteractive, (0...1).contains(index) else { return }
                self.allowDeny = index
                self.save()
            }
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "TweakCell", for: indexPath) as! ConfigSwitch
        let tweak = visibleTweaks[indexPath.row]
        cell.rowIdentifier = tweak.name
        cell.textLabel?.text = tweak.title
        cell.imageView?.image = Self.tweakIcon(selected: tweak.state)
        cell.iconTask?.cancel()
        cell.iconTask = Self.packageIcon(forDylibName: tweak.name) { [weak cell] icon in
            guard let cell = cell, cell.rowIdentifier == tweak.name else { return }
            cell.imageView?.image = icon ?? Self.tweakIcon(selected: tweak.state)
        }
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.control.lhSetOn(tweak.state, animated: false)
        cell.backgroundColor = ThemeManager.backgroundColour
        // 备注副标题：有备注显示灰色小字，无备注清空。
        let note = Self.notesCache[Self.noteKey(for: tweak)] ?? ""
        cell.detailTextLabel?.text = note.isEmpty ? nil : note
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        cell.detailTextLabel?.font = LH.Font.subtitle
        cell.saveFunc = { [weak self] state in
            guard let self = self, self.isInteractive,
                  let index = self.tweaksList.firstIndex(where: { $0.name == tweak.name }) else { return }
            self.tweaksList[index].state = state
            self.save()
        }
        // 左半区点击：查看完整描述；右半区点击：编辑备注；长按：在 Sileo 打开。
        cell.onTapDescription = { [weak self] in self?.showDescription(for: tweak) }
        cell.onTapNote = { [weak self] in self?.editNote(for: tweak) }
        cell.onLongPressOpen = { [weak self] in self?.openInSileo(for: tweak) }
        return cell
    }

    // MARK: - 备注与包映射（跨进程配置页共享，独立 plist 持久化）

    /// 备注独立偏好文件，不写入 libhooker 引擎主偏好。
    private static let notesURL: URL = {
        let path = LHPaths.jailbreak("/var/mobile/Library/Preferences/org.coolstar.libhooker.configurator.notes.plist")
        return URL(fileURLWithPath: path)
    }()
    /// 图标诊断日志：记录每行图标取值分支与远程结果，便于真机回传定位。
    private static let iconDebugURL: URL = {
        let path = LHPaths.jailbreak("/var/mobile/Library/Preferences/org.coolstar.libhooker.configurator.icondebug.plist")
        return URL(fileURLWithPath: path)
    }()
    private static var iconDebug: [String: [String: String]] = [:]
    private static func logIcon(_ key: String, _ status: String, _ detail: String) {
        var entry = iconDebug[key] ?? [:]
        entry["status"] = status
        if !detail.isEmpty { entry["detail"] = detail }
        iconDebug[key] = entry
        var snapshot = iconDebug
        snapshot["__build"] = ["detail": "1.6.0-ats-lists"]
        for (label, info) in sourceScan { snapshot["__src-\(label)"] = ["detail": info] }
        DispatchQueue.global().async {
            do {
                let dir = Self.iconDebugURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(fromPropertyList: snapshot, format: .binary, options: 0)
                try data.write(to: Self.iconDebugURL, options: .atomic)
            } catch { /* 诊断落盘失败不影响功能 */ }
        }
    }
    private static var notesCache: [String: String] = {
        (try? NSDictionary(contentsOf: notesURL) as? [String: String]) ?? [:]
    }()
    /// dylib / plist 基名 -> 软件包 id（惰性构建，整 App 共享一份）。
    private static var baseNameToPackage: [String: String]?
    private static var packageById: [String: Package]?
    /// pid -> 该包安装的 PreferenceBundle 目录（来自 dpkg info/*.list 中含 .bundle 的路径）。
    private static var pidToBundles: [String: [String]]?
    /// pid -> 源索引（apt lists Packages）里的图标地址；status 漏记 Icon 时回退用。
    private static var sourceIconById: [String: String]?
    /// pid -> 源索引（apt lists Packages）里的 depiction 地址；status 漏存 Sileodepiction 时回退用。
    private static var sourceDepictionById: [String: String]?
    /// 源索引扫描实况诊断：目录标签 -> exists/files/segments/icons 计数，写进 icondebug.plist。
    private static var sourceScan: [String: String] = [:]

    private static func loadPackageById() -> [String: Package] {
        if let cached = packageById { return cached }
        let list = PackageListManager.shared.packagesList()
        packageById = list
        return list
    }

    /// 按空行切分多段 control 数据（兼容 \r\n 行尾），逐段交 Parser；与 status 解析同一套分段规则。
    /// 单个 Packages 文件内含数百个连续包段，整文件喂单段 Parser 会在首个空行抛错被静默跳过。
    private static func splitSections(_ data: Data) -> [[String: String]] {
        guard !data.isEmpty else { return [] }
        let nl = "\n".data(using: .utf8)!
        var separator = "\n\n".data(using: .utf8)!
        if let firstNL = data.range(of: nl)?.lowerBound,
           firstNL > data.startIndex,
           data[data.index(before: firstNL)] == 13 {
            separator = "\r\n\r\n".data(using: .utf8)!
        }
        var out: [[String: String]] = []
        var index = data.startIndex
        while index < data.endIndex {
            let range = data.range(of: separator, options: [], in: index..<data.endIndex)
            let newIndex = range?.lowerBound ?? data.endIndex
            let section = data.subdata(in: index..<newIndex)
            index = range != nil ? newIndex + separator.count : data.endIndex
            guard let dict = try? ControlFileParser.dictionary(controlData: section, isReleaseFile: false),
                  !dict.isEmpty else { continue }
            out.append(dict)
        }
        return out
    }

    /// 扫描本地源索引缓存（apt lists 下的 Packages），建 pid -> 图标地址字典。
    /// dpkg status 常漏记 Icon / Sileodepiction，而源索引里仍保留；两处合并后再走本地文件/远程下载。
    private static func loadSourceIcons() -> [String: String] {
        if let cached = sourceIconById { return cached }
        var map: [String: String] = [:]
        var depMap: [String: String] = [:]
        let fm = FileManager.default
        let dpkgLists = PackageListManager.shared.dpkgDir().appendingPathComponent("lists").path
        let dirs: [(String, String)] = [
            ("dpkg-lists", dpkgLists),
            ("jb-apt", LHPaths.jailbreak("/var/lib/apt/lists")),
            ("jb-apt-alt", LHPaths.jailbreak("/Library/apt/lists"))
        ]
        for (label, dir) in dirs {
            let exists = fm.fileExists(atPath: dir)
            guard exists, let files = try? fm.contentsOfDirectory(atPath: dir) else {
                sourceScan[label] = "exists=\(exists ? 1 : 0) files=0"
                continue
            }
            var pkgFiles = 0, segments = 0, icons = 0, deps = 0
            for name in files {
                guard name.localizedCaseInsensitiveContains("Packages") else { continue }
                let path = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
                pkgFiles += 1
                for section in splitSections(data) {
                    segments += 1
                    guard let pid = section["package"], !pid.isEmpty else { continue }
                    if let icon = section["icon"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !icon.isEmpty, map[pid] == nil { map[pid] = icon; icons += 1 }
                    if let dep = (section["sileodepiction"] ?? section["depiction"])?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !dep.isEmpty, depMap[pid] == nil {
                        depMap[pid] = dep; deps += 1
                    }
                }
            }
            sourceScan[label] = "exists=1 files=\(pkgFiles) segments=\(segments) icons=\(icons) depictions=\(deps)"
        }
        sourceIconById = map
        sourceDepictionById = depMap
        return map
    }

    /// 展示标题解析：优先 control 包名（中文包名保留中文），取不到再用 dylib 基名。
    /// 完整描述不塞进标题，点击左侧单独弹窗查看。
    private static func displayTitle(forDylibName name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasSuffix(".dylib") ? String(trimmed.dropLast(6)) : trimmed
        guard let pid = loadPackageMap()[base],
              let pkg = loadPackageById()[pid] else { return base }
        if let nm = pkg.name?.trimmingCharacters(in: .whitespacesAndNewlines), !nm.isEmpty {
            return nm
        }
        return base
    }

    /// 取插件包完整描述（多行合并去首尾空白）；无描述返回 nil。
    private static func packageDescription(forDylibName name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasSuffix(".dylib") ? String(trimmed.dropLast(6)) : trimmed
        guard let pid = loadPackageMap()[base],
              let pkg = loadPackageById()[pid],
              let desc = pkg.rawControl["description"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !desc.isEmpty else { return nil }
        return desc
    }

    private static func loadPackageMap() -> [String: String] {
        if let cached = baseNameToPackage { return cached }
        var map: [String: String] = [:]
        var bundles: [String: [String]] = [:]
        let infoDir = PackageListManager.shared.dpkgDir().appendingPathComponent("info")
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(atPath: infoDir.path) {
            for file in files where file.hasSuffix(".list") {
                var pid = String(file.dropLast(5))
                if let colon = pid.firstIndex(of: ":") { pid = String(pid[..<colon]) }
                guard !pid.isEmpty else { continue }
                let listPath = infoDir.appendingPathComponent(file)
                let list = (try? String(contentsOf: listPath, encoding: .utf8)) ?? ""
                for line in list.components(separatedBy: .newlines) {
                    let full = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !full.isEmpty else { continue }
                    // 收集该包安装的 PreferenceBundle 目录（截到 .bundle 段为止）。
                    if let r = full.range(of: ".bundle", options: .caseInsensitive) {
                        let bundleDir = String(full[..<r.upperBound])
                        if !bundleDir.isEmpty, !(bundles[pid]?.contains(bundleDir) ?? false) {
                            bundles[pid, default: []].append(bundleDir)
                        }
                    }
                    let base = (full as NSString).lastPathComponent
                    guard !base.isEmpty else { continue }
                    let key: String?
                    if base.hasSuffix(".dylib") {
                        key = String(base.dropLast(6))
                    } else if base.hasSuffix(".plist") {
                        key = String(base.dropLast(6))
                    } else {
                        continue
                    }
                    if let key = key, map[key] == nil { map[key] = pid }
                }
            }
        }
        baseNameToPackage = map
        pidToBundles = bundles
        return map
    }

    /// 按 dylib 全名查软件包 id；查不到返回 nil。
    private static func packageID(forDylibName name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasSuffix(".dylib") ? String(trimmed.dropLast(6)) : trimmed
        return loadPackageMap()[base]
    }

    /// 备注键：包 id 优先，显示名兜底（插件未在包管理器登记时仍可存备注）。
    private static func noteKey(for tweak: TweakConfig) -> String {
        if let pid = packageID(forDylibName: tweak.name) { return pid }
        return tweak.displayName
    }

    private func persistNotes() {
        do {
            let dir = Self.notesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
            let data = try PropertyListSerialization.data(fromPropertyList: Self.notesCache, format: .binary, options: 0)
            try data.write(to: Self.notesURL, options: .atomic)
        } catch {
            showPreferenceError()
        }
    }

    /// 重置配置时一并清空全部插件备注：内存缓存与独立 plist 同时清除。
    static func clearPersistedNotes() {
        notesCache.removeAll()
        try? FileManager.default.removeItem(at: notesURL)
    }

    /// 点击左半区：只读展示该插件完整描述（备注编辑走右侧）。
    private func showDescription(for tweak: TweakConfig) {
        guard isInteractive else { return }
        let desc = Self.packageDescription(forDylibName: tweak.name)
        let message = desc ?? String(localizationKey: "No description available.")
        showSimpleAlert(title: tweak.title, message: message)
    }

    private func editNote(for tweak: TweakConfig) {
        guard isInteractive else { return }
        let key = Self.noteKey(for: tweak)
        let current = Self.notesCache[key] ?? ""
        let alert = UIAlertController(title: tweak.title,
                                      message: String(localizationKey: "Set a note for this tweak (leave blank to clear)."),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = String(localizationKey: "Note")
        }
        alert.addAction(UIAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localizationKey: "Save"), style: .default) { [weak self] _ in
            guard let self = self else { return }
            let newValue = alert.textFields?.first?.text ?? ""
            if newValue.isEmpty { Self.notesCache.removeValue(forKey: key) }
            else { Self.notesCache[key] = newValue }
            self.persistNotes()
            self.refreshNoteRow(for: tweak)
        })
        present(alert, animated: true)
    }

    private func refreshNoteRow(for tweak: TweakConfig) {
        guard isViewLoaded, let index = visibleTweaks.firstIndex(where: { $0.name == tweak.name }) else { return }
        tableView.reloadRows(at: [IndexPath(row: index, section: 2)], with: .automatic)
    }

    private func openInSileo(for tweak: TweakConfig) {
        guard let pid = Self.packageID(forDylibName: tweak.name) else {
            showSimpleAlert(title: String(localizationKey: "Unable to Open"),
                            message: String(localizationKey: "This tweak is not registered in the package manager, so it cannot be opened in Sileo."))
            return
        }
        guard let url = URL(string: "sileo://package/\(pid)") else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            guard !success else { return }
            self?.showSimpleAlert(title: String(localizationKey: "Unable to Open"),
                                  message: String(localizationKey: "Sileo is not installed, or the tweak cannot be opened."))
        }
    }

    private func showSimpleAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Ok"), style: .default))
        present(alert, animated: true)
    }

    /// 1.6.1：按搜索词过滤插件列表（显示名或文件名包含即命中）。
    private func applySearchFilter() {
        let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        if text.isEmpty { visibleTweaks = tweaksList }
        else {
            visibleTweaks = tweaksList.filter {
                $0.title.localizedCaseInsensitiveContains(text)
                    || $0.displayName.localizedCaseInsensitiveContains(text)
                    || $0.name.localizedCaseInsensitiveContains(text)
            }
        }
    }

    /// 1.5.8：插件行图标——选中品牌紫，未选中灰（以前颜色参数被忽略，全是紫色）。
    private static func tweakIcon(selected: Bool) -> UIImage? {
        SettingsIcon.make(["puzzlepiece.extension.fill", "puzzlepiece.fill", "cube.fill"], tint: selected ? .brand : .muted)
    }

    /// 图标缩略图缓存：NSCache 在内存紧张时自动驱逐，避免只增不减。
    private static let iconCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        return cache
    }()
    /// 已确认不可用的图标地址：复用时直接回占位，不再重复读盘或下载。
    private static var failedIcons = Set<String>()

    /// 图标专用会话：等待连接恢复、允许蜂窝、忽略本地缓存，避免共享会话干扰。
    private static let iconSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = true
        cfg.allowsCellularAccess = true
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 40
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    /// 包图标：本地 PreferenceBundle 内嵌图标优先，其次 status 账本 / lists 索引 Icon，
    /// 再走本地 file 路径，最后 depiction headerImage 联网下载；返回进行中任务（cell 复用时取消）。
    @discardableResult
    private static func packageIcon(forDylibName name: String, apply: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasSuffix(".dylib") ? String(trimmed.dropLast(6)) : trimmed
        let pid = loadPackageMap()[base]
        let pkg = pid.flatMap { loadPackageById()[$0] }
        // status 优先；status 漏记 Icon 时回退本地源索引（apt lists Packages）。
        let statusRaw = pkg?.rawControl["icon"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceRaw: String? = pid.flatMap { Self.loadSourceIcons()[$0] }
        let raw = (statusRaw?.isEmpty == false) ? statusRaw : sourceRaw

        // 0. 本地 bundle 内嵌图标优先（control Icon 缺失或远程不可达时离线兜底）。
        if let bundleIcon = loadBundleIcon(base: base, pid: pid) {
            Self.logIcon(base, "local-bundle", pid ?? "")
            apply(bundleIcon)
            return nil
        }

        guard let raw = raw, !raw.isEmpty else {
            // 本地 bundle、status 账本、lists 索引都无图标时，最后尝试 depiction headerImage 联网兜底。
            if let pid = pid {
                return Self.loadDepictionIcon(pid: pid, base: base, apply: apply)
            }
            Self.logIcon(base, "no-map", "")
            apply(nil); return nil
        }
        if let cached = iconCache.object(forKey: raw as NSString) { apply(cached); return nil }
        guard !failedIcons.contains(raw) else { apply(nil); return nil }

        if raw.hasPrefix("file://") || raw.hasPrefix("/") {
            let icon = loadLocalIcon(raw)
            if icon == nil { failedIcons.insert(raw) }
            Self.logIcon(base, icon == nil ? "local-file-fail" : "local-file", pid ?? "")
            apply(icon)
            return nil
        }
        guard let scheme = URL(string: raw)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            failedIcons.insert(raw); Self.logIcon(base, "bad-url", raw); apply(nil); return nil
        }
        return Self.downloadRemoteIcon(url: raw, base: base, pid: pid ?? "", apply: apply)
    }

    /// 远程下载图标：命中缓存直接回填，否则起 dataTask 拉取、解码、缩略图入缓存，结果写诊断。
    @discardableResult
    private static func downloadRemoteIcon(url: String, base: String, pid: String, apply: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        guard let u = URL(string: url) else { Self.logIcon(base, "bad-url", url); apply(nil); return nil }
        if let cached = iconCache.object(forKey: u.absoluteString as NSString) { apply(cached); return nil }
        guard !failedIcons.contains(u.absoluteString) else { apply(nil); return nil }
        let task = Self.iconSession.dataTask(with: u) { data, _, error in
            DispatchQueue.main.async {
                if let error = error {
                    // 复用导致的取消不算永久失败。
                    if (error as NSError).code == NSURLErrorCancelled { apply(nil); return }
                    failedIcons.insert(u.absoluteString)
                    Self.logIcon(base, "remote-fail", "code=\((error as NSError).code) \(error.localizedDescription)")
                    apply(nil); return
                }
                guard let data = data, let image = UIImage(data: data) else {
                    failedIcons.insert(u.absoluteString)
                    Self.logIcon(base, "decode-fail", "bytes=\(data?.count ?? 0)")
                    apply(nil); return
                }
                let thumb = Self.thumbnail(image, side: LH.Icon.row)
                Self.iconCache.setObject(thumb, forKey: u.absoluteString as NSString)
                Self.logIcon(base, "remote-ok", "bytes=\(data.count)")
                apply(thumb)
            }
        }
        task.resume()
        return task
    }

    /// depiction 兜底：拉取 Sileodepiction/Depiction 的 js.json，正则提取 headerImage/icon 图标地址，再走远程下载。
    private static func loadDepictionIcon(pid: String, base: String, apply: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        // 先扫 lists 源索引，供 status 漏存 Sileodepiction 时回退。
        _ = Self.loadSourceIcons()
        let pkg = loadPackageById()[pid]
        var dep = (pkg?.rawControl["sileodepiction"] ?? pkg?.rawControl["depiction"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var depSource = "status"
        if dep.isEmpty {
            dep = sourceDepictionById?[pid] ?? ""
            depSource = "lists"
        }
        guard !dep.isEmpty else {
            Self.logIcon(base, "no-icon", "\(pid) 无 depiction 字段")
            apply(nil); return nil
        }
        guard let depURL = URL(string: dep), let scheme = depURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            Self.logIcon(base, "no-icon", "\(pid) dep=\(dep) 非 http/https")
            apply(nil); return nil
        }
        let task = Self.iconSession.dataTask(with: depURL) { data, _, error in
            DispatchQueue.main.async {
                if let error = error {
                    if (error as NSError).code == NSURLErrorCancelled { apply(nil); return }
                    Self.logIcon(base, "depiction-fail", "code=\((error as NSError).code) dep=\(dep) src=\(depSource)")
                    apply(nil); return
                }
                guard let data = data, let text = String(data: data, encoding: .utf8) else {
                    Self.logIcon(base, "depiction-fail", "bytes=\(data?.count ?? 0) dep=\(dep) src=\(depSource)")
                    apply(nil); return
                }
                guard let imageURL = Self.depictionImageURL(in: text) else {
                    Self.logIcon(base, "depiction-noimage", "dep=\(dep) src=\(depSource)")
                    apply(nil); return
                }
                Self.downloadRemoteIcon(url: imageURL, base: base, pid: pid, apply: apply)
            }
        }
        task.resume()
        return task
    }

    /// 从 depiction js.json 文本中提取首个 http/https 图标地址（headerImage > iconURL > icon > image）。
    /// js.json 多为宽松 JSON（尾逗号等），用字段正则提取而非全量解析，避免解析失败。
    private static func depictionImageURL(in text: String) -> String? {
        let keys = ["headerImage", "iconURL", "icon", "image"]
        for key in keys {
            guard let regex = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"([^\"]+)\"") else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges >= 2,
                  let r = Range(match.range(at: 1), in: text) else { continue }
            let url = String(text[r])
            if let u = URL(string: url), let s = u.scheme?.lowercased(), s == "http" || s == "https" {
                return url
            }
        }
        return nil
    }

    /// PreferenceBundle 内常见图标文件名（按优先级）。
    private static let bundleIconNames = [
        "icon@3x.png", "icon@2x.png", "icon.png",
        "Icon@3x.png", "Icon@2x.png", "Icon.png",
        "icon@3x~ipad.png", "logo.png", "logo@3x.png",
    ]

    /// 读 PreferenceBundle 内嵌图标：优先经包安装清单定位 bundle 目录，再按同名目录兜底。
    /// 命中读盘并缩略图进缓存（缓存键为文件路径）；未命中返回 nil，交由远程链路兜底。
    private static func loadBundleIcon(base: String, pid: String?) -> UIImage? {
        var dirs: [String] = []
        if let pid = pid { dirs += pidToBundles?[pid] ?? [] }
        // 同名约定兜底：PreferenceBundles/<base>.bundle（目录不存在时读盘自然失败，无副作用）。
        dirs.append("/Library/PreferenceBundles/\(base).bundle")
        for rawDir in dirs where !rawDir.isEmpty {
            let dir: String
            if rawDir.hasPrefix("/var/jb") || rawDir.hasPrefix("/rootfs") || rawDir.hasPrefix("/var/mobile") {
                dir = rawDir
            } else {
                dir = LHPaths.jailbreak(rawDir)
            }
            for name in bundleIconNames {
                let path = dir.hasSuffix("/") ? dir + name : dir + "/" + name
                guard let image = UIImage(contentsOfFile: path) else { continue }
                let thumb = thumbnail(image, side: LH.Icon.row)
                iconCache.setObject(thumb, forKey: path as NSString)
                return thumb
            }
        }
        return nil
    }

    /// 读取本地图标路径：去 file:// 前缀，系统根路径经越狱根映射后加载，缩略图进缓存。
    private static func loadLocalIcon(_ raw: String) -> UIImage? {
        var path = raw
        if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
        guard path.hasPrefix("/") else { return nil }
        let mapped: String
        if path.hasPrefix("/var/jb") || path.hasPrefix("/rootfs") || path.hasPrefix("/var/mobile") {
            mapped = path
        } else {
            mapped = LHPaths.jailbreak(path)
        }
        guard let image = UIImage(contentsOfFile: mapped) else { return nil }
        let thumb = thumbnail(image, side: LH.Icon.row)
        iconCache.setObject(thumb, forKey: raw as NSString)
        return thumb
    }

    /// 等比铺满正方形图标框，套超椭圆圆角，避免不同图标尺寸不一。
    private static func thumbnail(_ image: UIImage, side: CGFloat) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let renderer = UIGraphicsImageRenderer(size: rect.size)
        return renderer.image { ctx in
            Squircle.path(in: rect, exponent: 4.6).addClip()
            let scale = max(side / image.size.width, side / image.size.height)
            let dw = image.size.width * scale, dh = image.size.height * scale
            image.draw(in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
        }.withRenderingMode(.alwaysOriginal)
    }

    /// 允许模式且一个插件都没选：此进程不会加载任何插件，橙色提示。
    private var allowsNothing: Bool { enableTweaks && customConfig && allowDeny == 0 && !tweaksList.contains { $0.state } }

    private var tweakFooter: (text: String, warning: Bool)? {
        if tweaksList.isEmpty {
            return (String(localizationKey: "No tweak dylibs were found. An empty Allow list permits no tweaks."), false)
        }
        if ignoredTweakList && !followHost {
            return (String(localizationKey: "The saved tweak list is malformed, so libhooker ignores it and loads every tweak. Saving here rewrites it."), true)
        }
        if allowsNothing { return (String(localizationKey: "Allow mode with no tweaks selected: this process will load no tweaks."), true) }
        return nil
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 2 else { return nil }
        let footer = tableView.dequeueReusableHeaderFooterView(withIdentifier: "TweakFooter") as? TweakFooterView
        footer?.configure(tweakFooter)
        return footer
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0:
            if loading && !hasShownSnapshot { return String(localizationKey: "Loading settings…") }
            if let error = LHUserDefaults.standard.lastError {
                return String(localizationKey: "Pull to refresh and retry reading settings.") + "\n" + error.localizedDescription
            }
            if defaultLocked {
                return String(localizationKey: "In allowlist mode, processes that are not listed never load tweaks. The default configuration cannot be changed.")
            }
            var text = String(localizationKey: allowlist
                ? "Allowlist mode: only allowed processes load tweaks. Helper processes such as WebContent, App extensions and daemons must be allowed separately. Restart the target app or respring SpringBoard to apply changes."
                : "Disabling tweaks skips all tweaks in this process. A process override replaces the whole record: bundle, then executable path, then default, then built-in settings. Restart the target app or respring SpringBoard to apply changes.")
            if isExtension {
                text += "\n\n" + String(localizationKey: followHost
                    ? "This extension uses the host app's configuration. Changes to the host apply here too."
                    : (allowlist
                        ? "App extensions run as separate processes. In allowlist mode an extension without its own record loads no tweaks; it does not use the host app's configuration unless it follows the host."
                        : "App extensions run as separate processes. Without its own record an extension uses the default configuration, not the host app's."))
                text += " " + String(localizationKey: "Changes apply the next time the extension starts; widgets and keyboards may need a respring.")
            }
            return text
        case 1:
            var help = String(localizationKey: "With custom selection off, only the tweak's existing Filter applies. With it on, Allow (0) permits only selected tweaks; Deny (1) blocks selected tweaks. Filters still apply in both modes.")
            help += "\n\n" + String(localizationKey: "Tap a tweak name to edit its note; long-press to open it in Sileo.")
            if let error = tweakListError { help += "\n\n" + error }
            return help
        case 2:
            return nil   // 1.5.8：由 viewForFooterInSection 的 TweakFooterView 显示（支持橙色提示与就地更新）
        default: return nil
        }
    }

    // 两路磁盘读取都离开主线程；仅在首次读取期间禁用编辑，之后反复进入不再重排导航栏。
    private func fetch(force: Bool) {
        guard !loading else { refreshPending = true; return }
        let now = Date().timeIntervalSince1970
        if !force, preferencesReady, now - lastCompletedRefresh < 2 { return }
        loading = true
        let enumerateExtensions = listsExtensions
        var remaining = enumerateExtensions ? 3 : 2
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
            if let shown = self.shownMode, self.preferencesReady, LHUserDefaults.standard.mode != shown {
                // 配置模式在别处被切换：这一页显示的已不是当前生效的那套配置。
                self.navigationController?.popToRootViewController(animated: true)
                return
            }
            self.applySnapshot()
            if self.hasShownSnapshot {
                // 已在展示：就地同步（行数变化时 applyStateInPlace 自己退回 reloadData）。
                self.applyStateInPlace()
            } else {
                self.hasShownSnapshot = self.preferencesReady
                // 首次读完：灰显 → 正常用 0.2s 交叉淡入，而不是硬切。
                UIView.transition(with: self.tableView, duration: 0.2, options: .transitionCrossDissolve,
                                  animations: { self.reloadTable() })
            }
        }
        LHUserDefaults.standard.reloadAsync { [weak self] success in
            if success { self?.preferencesReady = true }
            finished()
        }
        if enumerateExtensions, let service = launchService {
            scanQueue.async {
                let found = AppExtensionCatalog.extensions(ofApplication: service.bundle, name: service.name, bundleURL: nil)
                DispatchQueue.main.async { [weak self] in
                    self?.extensions = found
                    finished()
                }
            }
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
                        self.directoryScanSucceeded = true
                        self.tweakListError = nil
                    case .failure(let error):
                        self.directoryScanSucceeded = false
                        self.tweakListError = String(localizationKey: "Could not read the installed tweak list:") + " " + error.localizedDescription
                    }
                }
                finished()
            }
        }
    }

    private func applySnapshot() {
        let defaults = LHUserDefaults.standard
        let configs = defaults.dictionary(forKey: "tweakconfigs") ?? [:]
        mode = defaults.mode
        if preferencesReady { shownMode = mode }
        var shown: [String: Any] = [:]
        if let service = launchService {
            // 1.6.0：跟随记录 {inheritBundle} 显示宿主生效的配置（以前会读到空记录，把「启用插件」显示成默认的开）。
            let own = LHProcessConfiguration.ownRecord(in: configs, bundle: service.bundle)
            followHost = service.isAppExtension && LHProcessConfiguration.inheritedHost(of: own, bundle: service.bundle) != nil
            if defaultLocked {
                shown = LHConfigMigration.blockedDefault
            } else {
                // 白名单下没有记录 = 不注入（注入端不回退到 default）。
                shown = LHProcessConfiguration.effectiveRecord(in: configs, bundle: service.bundle, path: service.path,
                                                               allowlist: allowlist) ?? (allowlist ? LHConfigMigration.blockedDefault : [:])
            }
            currentRecord = followHost ? [:] : shown
        } else { currentRecord = [:]; followHost = false }
        ignoredTweakList = LHProcessConfiguration.hasIgnoredTweakList(shown)
        // 1.6.0：与注入端同样严格的类型判断（<false/> 不是 allowDeny 0，整数 0/1 不是布尔）。
        enableTweaks = LHProcessConfiguration.recordEnabled(shown, allowlist: allowlist)
        customConfig = LHStrict.bool(shown["customConfig"]) ?? false
        allowDeny = LHStrict.int(shown["allowDeny"]) == 0 ? 0 : 1
        var tweaks = (shown["tweakConfigs"] as? [String: Any] ?? [:])
            .compactMapValues { LHStrict.bool($0) }
            .filter { LHProcessConfiguration.isTweakFilename($0.key) }
        // 目录读取成功时，剔除偏好里记录过但已卸载（文件不在目录）的条目，避免卸载后列表计数不变。
        // 仅在展示层过滤，偏好记录仍保留，重装后可恢复原开关；读取失败则保留旧条目以防整列消失。
        if directoryScanSucceeded {
            let installed = Set(filenames)
            tweaks = tweaks.filter { installed.contains($0.key) }
        }
        for filename in filenames where tweaks[filename] == nil { tweaks[filename] = false }
        let previousOrder = tweaksList.map { $0.name }
        tweaksList = tweaks.map { TweakConfig(name: $0.key, state: $0.value, title: Self.displayTitle(forDylibName: $0.key)) }
            .sorted {
                // 启用（开启）置顶、禁用在后；同一组内按标题字母序，name 兜底。
                if $0.state != $1.state { return $0.state && !$1.state }
                let order = $0.title.localizedCaseInsensitiveCompare($1.title)
                return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
            }
        section2OrderChanged = previousOrder != tweaksList.map { $0.name }
        applySearchFilter()
        if isViewLoaded { updateHeader() }
    }

    private func save() {
        guard isInteractive, let service = launchService else { return }
        guard !defaultLocked else { return }   // 白名单模式下默认配置固定为不注入
        let defaults = LHUserDefaults.standard
        ignoredTweakList = false   // 下面按当前开关重写 tweakConfigs
        if followHost && service.isAppExtension {
            // 1.6.0：新注入端只看 inheritBundle；enableTweaks: false 让不认识跟随的旧注入端屏蔽而不是全部加载。
            let follow = LHProcessConfiguration.followRecord(host: service.hostBundle)
            defaults.updateActiveConfigs(in: mode) {
                LHProcessConfiguration.setting(follow, in: $0, bundle: service.bundle, path: service.path)
            }
        } else {
            var record = currentRecord
            record.removeValue(forKey: LHProcessConfiguration.inheritBundleKey)
            record["enableTweaks"] = enableTweaks
            record["customConfig"] = customConfig
            record["allowDeny"] = allowDeny // 0 = Allow selected only; 1 = Deny selected.
            record["tweakConfigs"] = Dictionary(uniqueKeysWithValues: tweaksList.map { ($0.name, $0.state) })
            // 1.5.9.5：与继承的规则效果完全相同时不留独立记录（回到「继承默认」，不算已自定义）。
            // 1.6.0：比较时按注入端的严格规则归一化；关闭的记录其他字段无效（不再留下「已自定义」残留）。
            // 比较在锁内对最新文件做（另一个 App 可能刚改了它继承的路径/默认记录），模式已变时不写。
            defaults.setNormalizedProcessConfiguration(record, bundle: service.bundle, path: service.path, mode: mode)
        }
        let saved = defaults.synchronize()
        if !saved { showPreferenceError() }
        if saved, defaults.mode != mode {
            // 文件已被切换到另一种模式：这次修改没有写入，这一页显示的也不是当前那套配置。
            navigationController?.popToRootViewController(animated: true)
            return
        }
        applySnapshot() // No directory re-scan or second disk read after saving/resetting.
        // 1.5.8：不再整表 reloadData（会重建刚被拨动的开关，系统滑动动画被打断）；只做增删分区/行并就地更新。
        applyStateInPlace()
        if !saved {
            // 失败时开关已带动画拨回；动画结束后再整表刷新一次，让分区脚注显示错误信息。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.reloadTable() }
        }
    }

    private func sectionCount(_ l: Layout) -> Int { l.follow || !l.enable ? 1 : (l.custom ? 3 : 2) }

    /// 1.5.8：保存后就地同步界面。结构变化（总开关、自定义选择、跟随宿主、App 插件行）用分区/行的插入删除动画；
    /// 已显示的开关/分段控件仅在值不同时 setOn(_, animated: true)，正被拖动的开关不覆盖；
    /// 同时更新插件图标颜色、「已选 n/m」分区标题和头部徽章（applySnapshot 已调用 updateHeader）。
    /// 1.6.0：旧状态取自上一次渲染（rendered），不再从表格结构反推——跟随宿主时 enableTweaks 仍可能为 true。
    private func applyStateInPlace() {
        guard isViewLoaded else { return }
        let new = layout
        guard let old = rendered else { reloadTable(); return }
        let oldCount = sectionCount(old), newCount = sectionCount(new)
        // 顺序/集合变化，或分区/行数与当前表格对不上时整表重建。
        // 不能用 reloadSections 在动画上下文里做分区刷新：UIKit 会校验刷新前后分区行数一致，
        // 首次进页或异步刷新时序下表格缓存行数与 visibleTweaks.count 不一致即抛 Invalid Number Of Rows 闪退。
        let row2OK = oldCount < 3 || newCount < 3 || tableView.numberOfRows(inSection: 2) == visibleTweaks.count
        guard !section2OrderChanged, tableView.numberOfSections == oldCount,
              tableView.numberOfRows(inSection: 0) == (old.row1 ? 2 : 1),
              oldCount < 2 || tableView.numberOfRows(inSection: 1) == (old.custom ? 2 : 1),
              row2OK else {
            reloadTable()
            return
        }
        if old != new {
            tableView.beginUpdates()
            if old.row1 != new.row1 {
                if new.row1 { tableView.insertRows(at: [IndexPath(row: 1, section: 0)], with: .fade) }
                else { tableView.deleteRows(at: [IndexPath(row: 1, section: 0)], with: .fade) }
            }
            if newCount > oldCount { tableView.insertSections(IndexSet(oldCount..<newCount), with: .fade) }
            else if newCount < oldCount { tableView.deleteSections(IndexSet(newCount..<oldCount), with: .fade) }
            // 第 1 区新旧都在时，只增删它的第 1 行（分段控件）。
            if min(oldCount, newCount) >= 2, old.custom != new.custom {
                if new.custom { tableView.insertRows(at: [IndexPath(row: 1, section: 1)], with: .fade) }
                else { tableView.deleteRows(at: [IndexPath(row: 1, section: 1)], with: .fade) }
            }
            rendered = new
            tableView.endUpdates()
            // 插入/删除后原来的首末行不会再走 willDisplay，圆角按新的行数重新套一次。
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                if let cell = tableView.cellForRow(at: indexPath) { RoundedGroup.apply(to: cell, at: indexPath, in: tableView) }
            }
        }
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard let cell = tableView.cellForRow(at: indexPath) else { continue }
            switch (indexPath.section, indexPath.row) {
            case (0, 0):
                (cell as? SettingsSwitchTableViewCell)?.control.isEnabled = !(followHost || defaultLocked)
                (cell as? SettingsSwitchTableViewCell)?.control.lhSetOn(enableTweaks, animated: true)
            case (0, 1):
                if isExtension { (cell as? SettingsSwitchTableViewCell)?.control.lhSetOn(followHost, animated: true) }
                else { cell.detailTextLabel?.text = pluginsCountText() }
            case (1, 0): (cell as? SettingsSwitchTableViewCell)?.control.lhSetOn(customConfig, animated: true)
            case (1, 1):
                if let segment = (cell as? SegmentedCell)?.segment, segment.selectedSegmentIndex != allowDeny {
                    segment.selectedSegmentIndex = allowDeny
                }
            case (2, let row):
                guard !section2OrderChanged else { continue }
                guard row < visibleTweaks.count, let switchCell = cell as? ConfigSwitch else { continue }
                let state = visibleTweaks[row].state
                switchCell.control.lhSetOn(state, animated: true)
                // 图标保留 cellForRow 加载的真实图标（占位拼图仅在无包图标时使用），此处不重设。
            default: break
            }
        }
        if numberOfSections(in: tableView) > 2, let header = tableView.headerView(forSection: 2),
           let title = self.tableView(tableView, titleForHeaderInSection: 2) {
            header.lhSetTitle(title)
        }
        if numberOfSections(in: tableView) > 2, let footer = tableView.footerView(forSection: 2) as? TweakFooterView,
           footer.configure(tweakFooter) {
            // 提示出现/消失时只重新测量高度（不重建单元格，开关动画不受影响）。
            tableView.beginUpdates()
            tableView.endUpdates()
        }
    }
}

extension ConfigViewController: UISearchResultsUpdating, UISearchBarDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        applySearchFilter()
        tableView.reloadData()
    }
}

extension UISwitch {
    /// 1.5.8：值相同不动；用户正在拖动时不覆盖；否则（在窗口内时）用系统滑动动画切换。
    func lhSetOn(_ value: Bool, animated: Bool) {
        guard isOn != value, !isTracking else { return }
        setOn(value, animated: animated && window != nil)
    }
}

/// 「App 插件」入口行：标题 + 右侧计数 + 箭头。
final class ValueDisclosureCell: UITableViewCell {
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .value1, reuseIdentifier: reuseIdentifier)
        textLabel?.lhAdjustsFontForContentSize()
        detailTextLabel?.lhAdjustsFontForContentSize()
    }
}

/// 1.5.8：插件分区脚注。普通说明用次要文字色，「允许模式未选插件」用橙色；可就地改文字。
final class TweakFooterView: UITableViewHeaderFooterView {
    private let label = UILabel()
    private var current: String?
    private var isWarning = false

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        label.numberOfLines = 0
        label.font = LHFont.footnote()
        label.lhAdjustsFontForContentSize()
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        let bottom = label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -LH.Space.s)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: LH.Space.s),
            bottom
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 返回文字是否有变化（需要重新测量高度）。
    @discardableResult func configure(_ content: (text: String, warning: Bool)?) -> Bool {
        let changed = current != content?.text || isWarning != (content?.warning ?? false)
        current = content?.text
        isWarning = content?.warning ?? false
        label.text = content?.text
        label.textColor = isWarning ? .systemOrange : .lhSecondaryLabel
        label.isHidden = content == nil
        return changed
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
