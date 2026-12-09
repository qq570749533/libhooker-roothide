//
//  LaunchServiceListView.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//

import UIKit

enum LaunchServiceFilter { case apps, daemons }

struct LaunchService: Hashable {
    let name: String
    let path: String
    let bundle: String
    /// Non-empty for an App extension (.appex): the containing app. Defaults keep memberwise calls intact.
    var hostBundle: String = ""
    var hostName: String = ""
    var extensionPoint: String = ""

    var isAppExtension: Bool { !hostBundle.isEmpty }
    /// Lists show an extension as "Host › Extension".
    var listName: String { isAppExtension ? (hostName.isEmpty ? hostBundle : hostName) + " › " + name : name }
    /// Extensions have no Home screen icon of their own; use the host's.
    var iconBundle: String { isAppExtension ? hostBundle : bundle }

    static let SpringBoard = LaunchService(name: String(localizationKey: "SpringBoard"),
                                           path: "/System/Library/CoreServices/SpringBoard.app/SpringBoard",
                                           bundle: "com.apple.springboard")
    static let empty = LaunchService(name: String(localizationKey: "Default Configuration"), path: "", bundle: "")
}

extension LaunchService {
    /// WebKit XPC services (the injector matches com.apple.WebKit.WebContent by bundle id): not Apps,
    /// so a record for them is never an "uninstalled App" leftover.
    static func isSystemService(_ bundle: String) -> Bool { bundle.hasPrefix("com.apple.WebKit.") }
}

/// 1.6.0：已装插件的 Filter 直接点名的进程（Bundles 里的 bundle id、Executables 里的可执行文件名）。
/// 只看点名，不展开 com.apple.UIKit 这类框架过滤（那会命中所有 App）；Classes 需要运行时，忽略。
/// 与注入端（injector.c filter_matches）一致：Executables 区分大小写；Bundles/Classes/Executables 不是数组、
/// 或含非字符串元素时注入端整个 Filter 不匹配，这里整个插件跳过。
struct TweakTargets {
    private(set) var bundles: [String: Int] = [:]
    private(set) var executables: [String: Int] = [:]
    /// Filter plists are tiny; a larger file is not one.
    static let maxFilterBytes = 1024 * 1024

    /// nil when present but not an array of strings; [] when missing.
    private static func strings(_ value: Any?) -> [String]? {
        guard let value = value else { return [] }
        guard let array = value as? [Any] else { return nil }
        var result: [String] = []
        for element in array {
            guard let string = element as? String else { return nil }
            result.append(string)
        }
        return result
    }

    static func scan() -> TweakTargets {
        var targets = TweakTargets()
        let directory = LHPaths.jailbreak("/usr/lib/TweakInject")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return targets }
        let dylibs = Set(names.filter { $0.hasSuffix(".dylib") }.map { String($0.dropLast(6)) })
        for name in names where name.hasSuffix(".plist") && dylibs.contains(String(name.dropLast(6))) {
            // Only a regular, small file (fstat after a non-blocking open): never a FIFO, device or huge file.
            // Symbolic links are followed because the engine (CFURL) follows them too.
            guard case .data(let data)? = try? lhReadRegularFile(directory + "/" + name, follow: true, maxBytes: maxFilterBytes),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  let filter = plist["Filter"] as? [String: Any],
                  plist["IsTweakManager"] == nil || LHStrict.bool(plist["IsTweakManager"]) != nil,
                  let bundles = strings(filter["Bundles"]), strings(filter["Classes"]) != nil,
                  let executables = strings(filter["Executables"]) else { continue }
            for id in Set(bundles) { targets.bundles[id, default: 0] += 1 }
            for exe in Set(executables) { targets.executables[exe, default: 0] += 1 }
        }
        return targets
    }

    /// 点名这个进程的插件数（0 = 没有插件会 hook 它）。
    func count(for service: LaunchService) -> Int {
        let byBundle = service.bundle.isEmpty ? 0 : bundles[service.bundle] ?? 0
        let exe = (service.path as NSString).lastPathComponent
        let byExe = exe.isEmpty ? 0 : executables[exe] ?? 0
        return max(byBundle, byExe)
    }
    func isTargeted(_ service: LaunchService) -> Bool { count(for: service) > 0 }
}

class LaunchServiceListView: BaseTableViewController {
    /// 1.6.0：白名单下高亮、置顶「会被插件 hook」的进程（Filter 点名）。
    private var tweakTargets = TweakTargets()
    public var serviceFilter: LaunchServiceFilter?
    private var services: [LaunchService] = []
    private var visibleServices: [LaunchService] = []
    private var customizedServices: [LaunchService] = []
    /// 1.5.9.4：已安装但在列表中隐藏的 App（SBAppTags hidden 等），有独立规则时也要出现在「已自定义」里。
    private var hiddenServices: [String: LaunchService] = [:]
    /// 1.5.9.4：配置里有记录、但设备上已没有这个 App 的 bundle id（首页计数包含它们）。
    private var orphanBundles = Set<String>()
    /// 1.6.0：配置里有记录的 App 扩展（appex 的 bundle id → 带宿主的 LaunchService）。它们不是「未安装」。
    private var extensionServices: [String: LaunchService] = [:]
    /// 1.6.0：上一次 fetch 已经查过宿主的「多出来的 id」。只有查过且找不到的才算未安装（可左滑删除）。
    private var resolvedExtras = Set<String>()
    /// 1.5.8：配置快照，在 updateSearchResults 开头取一次，cellForRow 复用。
    private var summary = ConfigSummary.Snapshot()
    // 1.5.6：用分段控件切换「已自定义 / 全部」，不再上下两段。
    private let segment = CapsuleSegmentedControl(items: ["", ""])   // 1.5.9：自绘胶囊分段（外框与滑块都是胶囊）
    private var showCustomized = false   // 1.5.7：首次默认「全部」，之后记住上次选择
    /// 记在 App 自己的标准 defaults 里（界面状态），不写入 libhooker 偏好。
    private var segmentDefaultsKey: String {
        // 1.6.0：两种模式分别记住上次选的分段。
        "LHCListShowsCustomized." + (serviceFilter == .apps ? "apps" : "daemons") + (LHUserDefaults.standard.mode == .allow ? ".allow" : "")
    }
    private var allowlist: Bool { summary.mode == .allow }
    private var sectionLists: [[LaunchService]] {
        if customizedServices.isEmpty || !showCustomized { return [visibleServices] }
        return [customizedServices]
    }
    private var listStatus: String?
    private let searchController = UISearchController()
    private var foregroundObserver: NSObjectProtocol?
    private var isVisible = false
    private var isFetching = false
    private var refreshPending = false

    private struct ScanProblems {
        private var count = 0
        private var details: [String] = []

        mutating func append(_ detail: String) {
            count += 1
            if details.count < 5 { details.append(detail) }
        }

        func footer(title: String) -> String? {
            guard count > 0 else { return nil }
            var text = "\(title) \(count)"
            if count > details.count { text += "\n" + String(localizationKey: "Only the first 5 errors are shown.") }
            return text + "\n\n" + details.joined(separator: "\n\n")
        }
    }

    deinit {
        if let observer = foregroundObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory else { return }
        tableView.reloadData()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localizationKey: serviceFilter == .apps ? "Applications" : "Daemons")
        navigationItem.largeTitleDisplayMode = .never
        showCustomized = UserDefaults.standard.object(forKey: segmentDefaultsKey) as? Bool ?? false
        segment.selectedSegmentIndex = showCustomized ? 0 : 1
        segment.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        updateSegmentHeader()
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
        // 1.6.0：右上角「批量」——对当前列表（含搜索结果）一键允许/取消（白名单），或一键开启/关闭插件（黑名单）。
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localizationKey: "Batch"), style: .plain,
                                                            target: self, action: #selector(showBulkActions))
        navigationItem.rightBarButtonItem?.isEnabled = LHUserDefaults.standard.canWrite
        tableView.register(ProcessListCell.self, forCellReuseIdentifier: "ProcessListCell")
        listStatus = String(localizationKey: "Loading process list…")
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(fetch), for: .valueChanged)
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isVisible, self.viewIfLoaded?.window != nil else { return }
            self.fetch()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        deselectSelectedRowAlongsideTransition()
    }

    // 1.5.8：刷新推迟到 viewDidAppear，侧滑返回到一半时不再整表刷新（取消侧滑也不闪）。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !services.isEmpty { updateSearchResults(for: searchController) }
        fetch()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sectionLists.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sectionLists[section].count }

    private func service(at indexPath: IndexPath) -> LaunchService { sectionLists[indexPath.section][indexPath.row] }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ProcessListCell", for: indexPath) as! ProcessListCell
        let service = self.service(at: indexPath)
        let orphan = isOrphan(service)
        cell.backgroundColor = ThemeManager.backgroundColour
        cell.textLabel?.text = service.listName
        cell.detailTextLabel?.text = orphan ? nil : (service.bundle.isEmpty ? service.path : service.bundle)
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        cell.textLabel?.font = LH.Font.rowTitle
        cell.detailTextLabel?.font = LH.Font.subtitle
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.lhAdjustsFontForContentSize()
        // 1.5.8：所有行统一系统 > 箭头；状态胶囊放在 contentView 右侧。
        cell.accessoryType = orphan ? .none : .disclosureIndicator
        cell.selectionStyle = orphan ? .none : .gray
        let chip: (text: String, color: UIColor)? = orphan
            ? (String(localizationKey: "Not Installed"), UIColor.lhSecondaryLabel)
            : StatusChip.content(for: service, in: summary)
        cell.setChip(chip)
        if orphan {
            cell.imageView?.image = SettingsIcon.make(["app.fill", "square.fill"], tint: .brand)
        } else if serviceFilter == .apps {
            let placeholder = SettingsIcon.make(["app.fill", "square.fill"], tint: .brand)
            cell.imageView?.image = AppIconLoader.cached(service.iconBundle) ?? placeholder
            if AppIconLoader.cached(service.iconBundle) == nil, !AppIconLoader.isMissing(service.iconBundle) {
                let bundle = service.iconBundle
                AppIconLoader.load(bundle) { [weak self, weak cell] image in
                    guard let self = self, let cell = cell, let image = image,
                          let path = self.tableView.indexPath(for: cell),
                          self.service(at: path).iconBundle == bundle, let imageView = cell.imageView else { return }
                    // 1.5.8：占位图 → 真实图标交叉淡入，不再「跳」一下。
                    UIView.transition(with: imageView, duration: 0.15, options: .transitionCrossDissolve,
                                      animations: { imageView.image = image })
                }
            }
        } else {
            cell.imageView?.image = SettingsIcon.make(["gearshape.fill", "gear"], tint: .brand)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { nil }

    @objc private func segmentChanged() {
        // 1.5.9：触感由 CapsuleSegmentedControl 自己给出。
        showCustomized = segment.selectedSegmentIndex == 0
        UserDefaults.standard.set(showCustomized, forKey: segmentDefaultsKey)
        // 1.5.8：切换分段时列表交叉淡入，不再硬刷。
        UIView.transition(with: tableView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.tableView.reloadData() })
    }

    /// 有自定义项时显示分段控件（带数量），没有时去掉表头留白直接列出全部。
    private func updateSegmentHeader() {
        guard !customizedServices.isEmpty else {
            if !(tableView.tableHeaderView is SpacerHeader) {
                tableView.tableHeaderView = SpacerHeader(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))
            }
            return
        }
        segment.setTitle(String(localizationKey: allowlist ? "Allowed" : "Customized Only") + " \(customizedServices.count)", forSegmentAt: 0)
        segment.setTitle(String(localizationKey: "All") + " \(visibleServices.count)", forSegmentAt: 1)
        if tableView.tableHeaderView?.subviews.first !== segment {
            // 宽度为 0（尚未布局）时也不冲突：trailing/bottom 取 999，表格布局后会把表头拉到正确宽度。
            // 1.5.8：上下 12 / 12，分段 36 高，与卡片之间统一 12pt 节奏。
            let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: Self.segmentHeaderHeight))
            segment.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(segment)
            let trailing = segment.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor)
            trailing.priority = UILayoutPriority(999)
            let bottom = segment.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -LH.Space.m)
            bottom.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([
                segment.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
                trailing,
                segment.topAnchor.constraint(equalTo: header.topAnchor, constant: LH.Space.m),
                bottom,
                segment.heightAnchor.constraint(equalToConstant: LH.Size.segment)   // 1.5.8：32 → 36，胶囊更舒展
            ])
            header.preservesSuperviewLayoutMargins = true
            tableView.tableHeaderView = header
        }
    }

    private static let segmentHeaderHeight = LH.Space.m + LH.Size.segment + LH.Space.m

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 1.5.8：搜索框做成胶囊（与分段控件一致）。
        if #available(iOS 13.0, *) {
            let field = searchController.searchBar.searchTextField
            if field.bounds.height > 0 {
                field.layer.cornerRadius = field.bounds.height / 2
                field.layer.cornerCurve = .circular
                field.layer.masksToBounds = true
            }
        }
        // 表头在 tableView 宽度确定后再对齐一次宽度。
        if let header = tableView.tableHeaderView, header.subviews.first === segment,
           tableView.bounds.width > 0, header.frame.width != tableView.bounds.width {
            header.frame.size.width = tableView.bounds.width
            tableView.tableHeaderView = header
        }
    }

    // 1.5.8：有分段表头时由表头底部 12pt 提供间距；没有时留 12pt。
    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        tableView.tableHeaderView?.subviews.first === segment ? CGFloat.leastNonzeroMagnitude : LH.Space.m
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == sectionLists.count - 1 ? listStatus : nil
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
        // 1.6.0 白名单：已装插件会 hook、但还没被允许注入的进程整行淡紫高亮（在「全部」里也已排到最前）；允许后取消高亮。
        if #available(iOS 13.0, *), allowlist, !isOrphan(service(at: indexPath)), tweakTargets.isTargeted(service(at: indexPath)),
           !summary.isEnabled(service(at: indexPath)) {
            cell.backgroundView?.backgroundColor = Self.allowedRowColor
        }
    }

    @available(iOS 13.0, *)
    private static let allowedRowColor = UIColor { trait in
        func rgba(_ color: UIColor) -> (CGFloat, CGFloat, CGFloat) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: trait).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b)
        }
        let base = rgba(.secondarySystemGroupedBackground), tint = rgba(.lhAccent)
        let k: CGFloat = trait.userInterfaceStyle == .dark ? 0.22 : 0.10
        return UIColor(red: base.0 + (tint.0 - base.0) * k, green: base.1 + (tint.1 - base.1) * k,
                       blue: base.2 + (tint.2 - base.2) * k, alpha: 1)
    }


    /// 批量操作的对象：当前可见列表（随分段与搜索），不含未安装残留。
    private var bulkTargets: [LaunchService] {
        (sectionLists.first ?? []).filter { !isOrphan($0) }
    }

    @objc private func showBulkActions() {
        // 设置还没读完（或读取失败）时快照是空的黑名单，按它批量写会放开几十个进程。
        guard LHUserDefaults.standard.canWrite else { return }
        let targets = bulkTargets
        guard !targets.isEmpty else { return }
        let summary = self.summary
        // 只用于显示数量；真正写入时在锁内按最新文件、用注入端规则逐个重新判断（LHConfigMigration.bulk）。
        let unprotected = targets.filter { !LHConfigMigration.protectedBundles.contains($0.bundle) }
        let alert: LHAlertController
        if allowlist {
            // 跟随宿主的扩展由宿主决定，批量允许不动它们（LHConfigMigration.bulk 同样跳过）。
            let toAllow = targets.filter { !summary.follows($0) && !summary.isEnabled($0) }
            let toRemove = unprotected.filter { summary.isEnabled($0) }
            alert = LHAlertController(title: String(localizationKey: "Batch"),
                                      message: String(format: String(localizationKey: "%d shown: %d allowed, %d not allowed. Changes apply to the list as shown, including search results."),
                                                      targets.count, targets.count - toAllow.count, toAllow.count),
                                      preferredStyle: .alert)
            let hooked = toAllow.filter { tweakTargets.isTargeted($0) }
            if !hooked.isEmpty {
                alert.addAction(LHAlertAction(title: String(format: String(localizationKey: "Allow Highlighted (%d)"), hooked.count), style: .default) { [weak self] _ in
                    self?.applyBulk(.allow, hooked, mode: .allow)
                })
            }
            if !toAllow.isEmpty {
                alert.addAction(LHAlertAction(title: String(format: String(localizationKey: "Allow All (%d)"), toAllow.count), style: .default) { [weak self] _ in
                    self?.applyBulk(.allow, toAllow, mode: .allow)
                })
            }
            if !toRemove.isEmpty {
                alert.addAction(LHAlertAction(title: String(format: String(localizationKey: "Remove All (%d)"), toRemove.count), style: .destructive) { [weak self] _ in
                    self?.applyBulk(.remove, toRemove, mode: .allow)
                })
            }
        } else {
            // 与注入端相同的判断（default 关闭时没有记录的进程也是关闭的）；跟随宿主的扩展由宿主决定，不动。
            let toEnable = targets.filter { !summary.follows($0) && !summary.isEnabled($0) }
            let toDisable = unprotected.filter { !summary.follows($0) && summary.isEnabled($0) }
            alert = LHAlertController(title: String(localizationKey: "Batch"),
                                      message: String(format: String(localizationKey: "%d shown, %d with tweaks off. Changes apply to the list as shown, including search results."),
                                                      targets.count, toEnable.count),
                                      preferredStyle: .alert)
            if !toEnable.isEmpty {
                alert.addAction(LHAlertAction(title: String(format: String(localizationKey: "Enable All (%d)"), toEnable.count), style: .default) { [weak self] _ in
                    self?.applyBulk(.enable, toEnable, mode: .deny)
                })
            }
            if !toDisable.isEmpty {
                alert.addAction(LHAlertAction(title: String(format: String(localizationKey: "Disable All (%d)"), toDisable.count), style: .destructive) { [weak self] _ in
                    self?.applyBulk(.disable, toDisable, mode: .deny)
                })
            }
        }
        alert.addAction(LHAlertAction(title: String(localizationKey: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    /// 一次排队、一次 synchronize()（一次原子写）；每个进程在锁内对最新文件重新判断并归一化。
    private func applyBulk(_ edit: LHBulkEdit, _ services: [LaunchService], mode: LHConfigMode, protecting: Bool = true) {
        let defaults = LHUserDefaults.standard
        guard defaults.canWrite else { return }
        let keys = services.map { LHProcessKey(bundle: $0.bundle, path: $0.path) }
        defaults.updateActiveConfigs(in: mode, LHConfigMigration.bulk(edit, keys, mode: mode, protecting: protecting))
        let saved = defaults.synchronize()
        if !saved { showPreferenceError() }
        else if defaults.mode != mode { showModeChangedAlert() }   // 模式已在别处切换：什么也没写
        else { Haptics.warning() }
        UIView.transition(with: tableView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.updateSearchResults(for: self.searchController) })
    }

    private func isOrphan(_ service: LaunchService) -> Bool {
        serviceFilter == .apps && service.path.isEmpty && !service.isAppExtension && orphanBundles.contains(service.bundle)
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        !isOrphan(service(at: indexPath))
    }

    // 1.5.9.4：未安装 App 的残留记录可左滑删除。
    // 1.6.0：白名单模式下每行可左滑「允许 / 移出」，不用逐个进详情页。
    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let service = self.service(at: indexPath)
        guard LHUserDefaults.standard.canWrite else { return nil }   // 设置读完之前不允许写
        // 跟随宿主且未生效的扩展由宿主决定：不提供「允许」（会丢掉跟随关系），到详情页里改。
        if allowlist && !isOrphan(service) && (summary.isAllowed(service) || !summary.follows(service)) {
            let allowed = summary.isAllowed(service)
            let title = String(localizationKey: allowed ? "Remove" : "Allow")
            let action = UIContextualAction(style: allowed ? .destructive : .normal, title: title) { [weak self] _, _, done in
                guard let self = self else { done(false); return }
                let defaults = LHUserDefaults.standard
                // 只写当前生效的 tweakconfigs；移出 = 删除记录（白名单下没有记录即不注入；带自选插件等字段时保留为 enableTweaks: false），
                // 仍有启用的路径记录时改写一条屏蔽记录盖住它。在锁内按最新文件决定；单个操作不受保护名单限制。
                let key = [LHProcessKey(bundle: service.bundle, path: service.path)]
                defaults.updateActiveConfigs(in: .allow, LHConfigMigration.bulk(allowed ? .remove : .allow, key,
                                                                                mode: .allow, protecting: false))
                let saved = defaults.synchronize()
                let skipped = saved && defaults.mode != .allow   // 模式已在别处切换：什么也没写
                if !saved { self.showPreferenceError() }
                else if skipped { self.showModeChangedAlert() }
                else { Haptics.selection() }
                done(saved && !skipped)
                self.updateSearchResults(for: self.searchController)
            }
            if !allowed { action.backgroundColor = .lhAccent }
            let configuration = UISwipeActionsConfiguration(actions: [action])
            configuration.performsFirstActionWithFullSwipe = true
            return configuration
        }
        guard isOrphan(service) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: String(localizationKey: "Delete")) { [weak self] _, _, done in
            guard let self = self else { done(false); return }
            let defaults = LHUserDefaults.standard
            defaults.setProcessConfiguration(nil, bundle: service.bundle, path: "")
            let saved = defaults.synchronize()
            Haptics.warning()
            if !saved { self.showPreferenceError() }
            done(saved)
            self.updateSearchResults(for: self.searchController)
        }
        let configuration = UISwipeActionsConfiguration(actions: [delete])
        configuration.performsFirstActionWithFullSwipe = true
        return configuration
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard !isOrphan(service(at: indexPath)) else { return }
        // 1.5.8：不在 push 前取消选中，返回时随转场渐隐（viewWillAppear）。
        let controller: ConfigViewController
        if #available(iOS 13.0, *) { controller = ConfigViewController(style: .insetGrouped) }
        else { controller = ConfigViewController(style: .grouped) }
        controller.launchService = service(at: indexPath)
        navigationController?.pushViewController(controller, animated: true)
    }

    private static func appService(_ app: LSApplicationProxy, problems: inout ScanProblems,
                                   hidden: inout [String: LaunchService]) -> LaunchService? {
        let name = app.localizedName()
        let identifier = app.lhIdentifier()
        let bundleURL = app.bundleURL()
        let application = identifier ?? name ?? bundleURL?.lastPathComponent ?? String(localizationKey: "Unknown application")
        guard let bundleURL = bundleURL else {
            problems.append(application + "\n" + String(localizationKey: "Application bundle URL is unavailable."))
            return nil
        }
        let plistURL = bundleURL.appendingPathComponent("Info.plist")
        let source = application + " (" + LHPaths.logical(plistURL.path) + ")"
        do {
            let data = try Data(contentsOf: plistURL)
            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                problems.append(source + "\n" + String(localizationKey: "Property list is not a dictionary."))
                return nil
            }
            var isHidden = false
            if let tags = plist["SBAppTags"] as? [String], tags.contains("hidden") { isHidden = true }
            if let visible = plist["SBIconVisibilityDefaultVisible"] as? Bool, !visible { isHidden = true }
            let executable = plist["CFBundleExecutable"] as? String ?? ""
            let path = executable.isEmpty ? "" : LHPaths.logical(bundleURL.appendingPathComponent(executable).path)
            if isHidden {
                if let identifier = identifier {
                    hidden[identifier] = LaunchService(name: name ?? identifier, path: path, bundle: identifier)
                }
                return nil
            }
            guard let name = name, let identifier = identifier else {
                problems.append(source + "\n" + String(localizationKey: "Application name or identifier is unavailable."))
                return nil
            }
            return LaunchService(name: name, path: path, bundle: identifier)
        } catch {
            problems.append(source + "\n" + error.localizedDescription)
            return nil
        }
    }

    #if LHC_ROOTHIDE
    private static func daemonServices() -> (services: [LaunchService], status: String) {
        let directories = ["/System/Library/LaunchDaemons", LHPaths.jailbreak("/Library/LaunchDaemons")]
        var byPath: [String: LaunchService] = [:]
        var problems = ScanProblems()
        for directory in directories {
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: directory),
                                                                   includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                    .sorted {
                        let left = LHPaths.logical($0.path), right = LHPaths.logical($1.path)
                        return left == right ? $0.path < $1.path : left < right
                    }
            } catch {
                problems.append(String(localizationKey: "Could not read daemon directory:") + " "
                                + LHPaths.logical(directory) + "\n" + error.localizedDescription)
                continue
            }
            for url in urls where url.pathExtension == "plist" {
                do {
                    let data = try Data(contentsOf: url)
                    guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                        problems.append(LHPaths.logical(url.path) + "\n" + String(localizationKey: "Property list is not a dictionary."))
                        continue
                    }
                    guard let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first,
                          program.hasPrefix("/") else {
                        problems.append(LHPaths.logical(url.path) + "\n" + String(localizationKey: "Daemon plist does not specify an absolute executable path."))
                        continue
                    }
                    let path = LHPaths.logical(program)
                    let name = plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
                    if byPath[path] == nil {
                        byPath[path] = LaunchService(name: name, path: path, bundle: "")
                    }
                } catch { problems.append(LHPaths.logical(url.path) + "\n" + error.localizedDescription) }
            }
        }
        var status = String(localizationKey: "Lists installed launch daemon plists, including services that are not currently running. Services sharing an executable share its configuration.")
        if byPath.isEmpty { status += "\n\n" + String(localizationKey: "No configurable daemons were found.") }
        if let errors = problems.footer(title: String(localizationKey: "Some daemon directories or plists were skipped:")) {
            status += "\n\n" + errors
        }
        return (Array(byPath.values), status)
    }
    #endif

    @objc private func fetch() {
        guard isVisible else { refreshControl?.endRefreshing(); return }
        guard !isFetching else { refreshPending = true; return }
        isFetching = true
        // 列表页也读一次最新设置（可能是在首页读完之前进来的）；读完后才允许批量/左滑写入。
        LHUserDefaults.standard.reloadAsync { [weak self] _ in
            guard let self = self, !self.services.isEmpty else { return }
            self.updateSearchResults(for: self.searchController)
        }
        let filter = serviceFilter
        // Read on the main thread (LHUserDefaults is main-owned); resolve hosts in the background.
        let configured = ConfigSummary.customizedBundles.subtracting([LaunchService.SpringBoard.bundle])
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var services: [LaunchService]
            var status: String?
            var hidden: [String: LaunchService] = [:]
            var extensions: [String: LaunchService] = [:]
            var extras = Set<String>()
            let targets = TweakTargets.scan()
            if filter == .apps {
                var problems = ScanProblems()
                services = LSApplicationWorkspace.default().allInstalledApplications().compactMap {
                    LaunchServiceListView.appService($0, problems: &problems, hidden: &hidden)
                }
                if services.isEmpty { status = String(localizationKey: "No visible applications were found. The application list may be unavailable.") }
                if let errors = problems.footer(title: String(localizationKey: "Some applications were skipped:")) {
                    status = (status.map { $0 + "\n\n" } ?? "") + errors
                }
                // 1.6.0：记录里多出来的 id 先查是不是某个已安装 App 的扩展，避免被当成「未安装」误删。
                let installed = services + Array(hidden.values)
                extras = configured.subtracting(installed.map { $0.bundle })
                for identifier in extras {
                    if let info = AppExtensionCatalog.resolve(identifier, installedApps: installed) {
                        extensions[identifier] = info.service
                    }
                }
            } else {
                #if LHC_ROOTHIDE
                let result = LaunchServiceListView.daemonServices()
                services = result.services
                status = result.status
                #else
                services = launchdList().map { LaunchService(name: $0[0], path: $0[1], bundle: "") }
                if services.isEmpty { status = String(localizationKey: "No configurable daemons were found.") }
                #endif
            }
            services.sort {
                let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return $0.path == $1.path ? $0.bundle < $1.bundle : $0.path < $1.path
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isFetching = false
                self.tweakTargets = targets
                guard self.isVisible else {
                    self.refreshPending = false
                    self.refreshControl?.endRefreshing()
                    return
                }
                if self.refreshPending {
                    self.refreshPending = false
                    self.fetch()
                    return
                }
                self.services = services
                self.hiddenServices = hidden
                self.extensionServices = extensions
                self.resolvedExtras = extras
                self.listStatus = status
                self.updateSearchResults(for: self.searchController)
                self.refreshControl?.endRefreshing()
            }
        }
    }
}

extension LaunchServiceListView: UISearchBarDelegate, UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        visibleServices = text.isEmpty ? services : services.filter {
            $0.name.localizedCaseInsensitiveContains(text) || $0.bundle.localizedCaseInsensitiveContains(text)
                || $0.path.localizedCaseInsensitiveContains(text)
        }
        let previousMode = summary.mode
        summary = ConfigSummary.Snapshot()
        let summary = self.summary
        if previousMode != summary.mode {
            showCustomized = UserDefaults.standard.object(forKey: segmentDefaultsKey) as? Bool ?? false
            segment.selectedSegmentIndex = showCustomized ? 0 : 1
        }
        // 1.6.0：白名单模式下这一段是「已允许」——有记录且会注入的进程。
        customizedServices = visibleServices.filter { summary.mode == .allow ? summary.isAllowed($0) : summary.isCustomized($0) }
        // 1.6.0 白名单：已装插件会 hook 的进程排到最前（各自保持原来的字母顺序）。
        if summary.mode == .allow {
            let targets = tweakTargets
            visibleServices = visibleServices.filter { targets.isTargeted($0) } + visibleServices.filter { !targets.isTargeted($0) }
        }
        if serviceFilter == .apps, !services.isEmpty {
            // 1.5.9.4：与首页计数一致——配置里的每条 App 记录都列出来（隐藏 App 照常可进；未安装的标「未安装」）。
            let listed = Set(services.map { $0.bundle })
            let extra = summary.customizedBundles
                .subtracting([LaunchService.SpringBoard.bundle])
                .subtracting(listed)
            // 1.6.0：扩展记录不是孤儿；还没查过宿主的新 id 也先不算（下次 fetch 再定），只有查过且找不到的才可删除。
            // WebKit 的 XPC 服务（WebContent 等）不是 App，也不是孤儿：删掉它们的记录会悄悄改变注入。
            orphanBundles = extra.filter {
                hiddenServices[$0] == nil && extensionServices[$0] == nil && resolvedExtras.contains($0)
                    && !LaunchService.isSystemService($0)
            }
            let matches: (LaunchService) -> Bool = {
                text.isEmpty || $0.listName.localizedCaseInsensitiveContains(text) || $0.bundle.localizedCaseInsensitiveContains(text)
            }
            let others = extra.map { hiddenServices[$0] ?? extensionServices[$0] ?? LaunchService(name: $0, path: "", bundle: $0) }
                .filter(matches)
                .filter { summary.mode != .allow || orphanBundles.contains($0.bundle) || summary.isAllowed($0) }
                .sorted { $0.listName.localizedCaseInsensitiveCompare($1.listName) == .orderedAscending }
            customizedServices += others
        }
        updateSegmentHeader()
        updateEmptyState(searching: !text.isEmpty)
        navigationItem.rightBarButtonItem?.isEnabled = LHUserDefaults.standard.canWrite
        tableView.reloadData()
    }

    private func updateEmptyState(searching: Bool) {
        guard visibleServices.isEmpty, !isFetching else {
            tableView.backgroundView = nil
            return
        }
        let symbol = searching ? "magnifyingglass" : "tray"
        let title = String(localizationKey: searching ? "No Results" : "Nothing Found")
        tableView.backgroundView = EmptyStateView(symbol: symbol, title: title)
    }
}

extension UIColor {
    static var systemGray3Compat: UIColor {
        if #available(iOS 13.0, *) { return .systemGray3 }
        return .lightGray
    }
}

/// 列表为空或搜索无结果时的占位：大号符号 + 一行说明。
final class EmptyStateView: UIView {
    private var centerY: NSLayoutConstraint!

    // 1.5.8：横屏较矮时上移更多，不压到搜索框。
    override func layoutSubviews() {
        let constant = min(-40, -bounds.height * 0.1)
        if centerY.constant != constant { centerY.constant = constant }
        super.layoutSubviews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        let label = UILabel()
        label.text = title
        label.font = LH.Font.emptyTitle
        label.lhAdjustsFontForContentSize()
        label.textColor = .lhSecondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [label])
        if #available(iOS 13.0, *) {
            let image = UIImageView(image: UIImage(systemName: symbol,
                                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)))
            image.tintColor = .systemGray3
            image.contentMode = .scaleAspectFit
            stack.insertArrangedSubview(image, at: 0)
        }
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        centerY = stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerY,
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }
}

final class SpacerHeader: UIView {}

/// 列表行右侧状态徽章：插件已关闭（红）/ 已自定义（品牌紫）。胶囊形。
enum StatusChip {
    static func content(for service: LaunchService, in summary: ConfigSummary.Snapshot) -> (text: String, color: UIColor)? {
        guard summary.isCustomized(service) else { return nil }
        if summary.mode == .allow {
            // 1.6.0 白名单：有记录且开启显示「已允许」，开了自选插件显示「已允许 · 自选」，其他不显示。
            guard summary.isEnabled(service) else { return nil }
            if summary.follows(service) { return (String(localizationKey: "Following Host"), .lhAccent) }
            let custom = LHStrict.bool(summary.effectiveRecord(for: service)?["customConfig"]) ?? false
            return (String(localizationKey: custom ? "Allowed · Custom" : "Allowed"), .lhAccent)
        }
        if summary.follows(service) { return (String(localizationKey: "Following Host"), .lhAccent) }
        let off = LHStrict.bool(summary.record(for: service)?["enableTweaks"]) == false
        return off ? (String(localizationKey: "Tweaks Off"), LH.Color.dangerText) : (String(localizationKey: "Customized"), .lhAccent)
    }
}

/// 1.5.8：进程列表行。状态胶囊放在 contentView 右侧（箭头统一用系统 .disclosureIndicator），
/// 标题/副标题让出胶囊的位置；VoiceOver 读出胶囊文字（accessibilityValue）。
final class ProcessListCell: UITableViewCell {
    private let chip = PaddedLabel()

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .subtitle, reuseIdentifier: reuseIdentifier)
        selectionStyle = .gray
        chip.isHidden = true
        chip.isAccessibilityElement = false
        contentView.addSubview(chip)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setChip(nil)
    }

    func setChip(_ content: (text: String, color: UIColor)?) {
        chip.isHidden = content == nil
        accessibilityValue = content?.text
        guard let content = content else { return }
        LH.Chip.style(chip, color: content.color)
        chip.text = content.text
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !chip.isHidden else { return }
        let size = chip.intrinsicContentSize
        let bounds = contentView.bounds
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let x = rtl ? LH.Space.s : bounds.width - LH.Space.s - size.width
        chip.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        for label in [textLabel, detailTextLabel].compactMap({ $0 }) {
            var frame = label.frame
            if rtl {
                let minX = chip.frame.maxX + LH.Space.s
                if frame.minX < minX { frame.size.width -= minX - frame.minX; frame.origin.x = minX }
            } else {
                let maxX = chip.frame.minX - LH.Space.s
                if frame.maxX > maxX { frame.size.width = max(0, maxX - frame.minX) }
            }
            label.frame = frame
        }
    }
}
