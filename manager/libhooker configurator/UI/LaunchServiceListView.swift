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

    static let SpringBoard = LaunchService(name: String(localizationKey: "SpringBoard"),
                                           path: "/System/Library/CoreServices/SpringBoard.app/SpringBoard",
                                           bundle: "com.apple.springboard")
    static let empty = LaunchService(name: String(localizationKey: "Default Configuration"), path: "", bundle: "")
}

class LaunchServiceListView: BaseTableViewController {
    public var serviceFilter: LaunchServiceFilter?
    private var services: [LaunchService] = []
    private var visibleServices: [LaunchService] = []
    private var customizedServices: [LaunchService] = []
    private var otherServices: [LaunchService] = []
    // 1.5.6：用分段控件切换「已自定义 / 全部」，不再上下两段。
    private let segment: UISegmentedControl = CapsuleSegmentedControl(items: ["", ""])   // 1.5.8：胶囊外框 + 胶囊滑块
    private var showCustomized = false   // 1.5.7：首次默认「全部」，之后记住上次选择
    /// 记在 App 自己的标准 defaults 里（界面状态），不写入 libhooker 偏好。
    private var segmentDefaultsKey: String {
        "LHCListShowsCustomized." + (serviceFilter == .apps ? "apps" : "daemons")
    }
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
        let cell = reusableCell(withStyle: .subtitle, reuseIdentifier: "ProcessCell")
        let service = self.service(at: indexPath)
        cell.textLabel?.text = service.name
        cell.detailTextLabel?.text = service.bundle.isEmpty ? service.path : service.bundle
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.detailTextLabel?.textColor = .lhSecondaryLabel
        cell.textLabel?.font = LHFont.scaled(17, .medium)
        cell.detailTextLabel?.font = LHFont.footnote()
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.detailTextLabel?.lhAdjustsFontForContentSize()
        if let chip = StatusChip.make(for: service) {
            // 1.5.7：胶囊与 > 箭头放在同一个 accessory 里，可点击提示与其他行一致。
            cell.accessoryView = StatusChip.accessory(with: chip)
            cell.accessoryType = .none
        } else {
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
        }
        if serviceFilter == .apps {
            let placeholder = SettingsIcon.make(["app.fill", "square.fill"], color: .systemGray3Compat)
            cell.imageView?.image = AppIconLoader.cached(service.bundle) ?? placeholder
            if AppIconLoader.cached(service.bundle) == nil, !AppIconLoader.isMissing(service.bundle) {
                let bundle = service.bundle
                AppIconLoader.load(bundle) { [weak self, weak cell] image in
                    guard let self = self, let cell = cell, image != nil,
                          let path = self.tableView.indexPath(for: cell),
                          self.service(at: path).bundle == bundle else { return }
                    cell.imageView?.image = image
                }
            }
        } else {
            cell.imageView?.image = SettingsIcon.make(["gearshape.fill", "gear"], color: .systemOrange)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { nil }

    @objc private func segmentChanged() {
        Haptics.selection()
        showCustomized = segment.selectedSegmentIndex == 0
        UserDefaults.standard.set(showCustomized, forKey: segmentDefaultsKey)
        tableView.reloadData()
    }

    /// 有自定义项时显示分段控件（带数量），没有时去掉表头留白直接列出全部。
    private func updateSegmentHeader() {
        guard !customizedServices.isEmpty else {
            if !(tableView.tableHeaderView is SpacerHeader) {
                tableView.tableHeaderView = SpacerHeader(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))
            }
            return
        }
        segment.setTitle(String(localizationKey: "Customized Only") + " \(customizedServices.count)", forSegmentAt: 0)
        segment.setTitle(String(localizationKey: "All") + " \(visibleServices.count)", forSegmentAt: 1)
        if tableView.tableHeaderView?.subviews.first !== segment {
            // 宽度为 0（尚未布局）时也不冲突：trailing/bottom 取 999，表格布局后会把表头拉到正确宽度。
            let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 52))
            segment.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(segment)
            let trailing = segment.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor)
            trailing.priority = UILayoutPriority(999)
            let bottom = segment.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8)
            bottom.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([
                segment.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
                trailing,
                segment.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
                bottom,
                segment.heightAnchor.constraint(equalToConstant: 36)   // 1.5.8：32 → 36，胶囊更舒展
            ])
            header.preservesSuperviewLayoutMargins = true
            tableView.tableHeaderView = header
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 表头在 tableView 宽度确定后再对齐一次宽度。
        if let header = tableView.tableHeaderView, header.subviews.first === segment,
           tableView.bounds.width > 0, header.frame.width != tableView.bounds.width {
            header.frame.size.width = tableView.bounds.width
            tableView.tableHeaderView = header
        }
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 8 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == sectionLists.count - 1 ? listStatus : nil
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        RoundedGroup.apply(to: cell, at: indexPath, in: tableView)
    }


    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let controller: ConfigViewController
        if #available(iOS 13.0, *) { controller = ConfigViewController(style: .insetGrouped) }
        else { controller = ConfigViewController(style: .grouped) }
        controller.launchService = service(at: indexPath)
        navigationController?.pushViewController(controller, animated: true)
    }

    private static func appService(_ app: LSApplicationProxy, problems: inout ScanProblems) -> LaunchService? {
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
            if let tags = plist["SBAppTags"] as? [String], tags.contains("hidden") { return nil }
            if let visible = plist["SBIconVisibilityDefaultVisible"] as? Bool, !visible { return nil }
            guard let name = name, let identifier = identifier else {
                problems.append(source + "\n" + String(localizationKey: "Application name or identifier is unavailable."))
                return nil
            }
            let executable = plist["CFBundleExecutable"] as? String ?? ""
            let path = executable.isEmpty ? "" : LHPaths.logical(bundleURL.appendingPathComponent(executable).path)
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
        let filter = serviceFilter
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var services: [LaunchService]
            var status: String?
            if filter == .apps {
                var problems = ScanProblems()
                services = LSApplicationWorkspace.default().allInstalledApplications().compactMap {
                    LaunchServiceListView.appService($0, problems: &problems)
                }
                if services.isEmpty { status = String(localizationKey: "No visible applications were found. The application list may be unavailable.") }
                if let errors = problems.footer(title: String(localizationKey: "Some applications were skipped:")) {
                    status = (status.map { $0 + "\n\n" } ?? "") + errors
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
        customizedServices = visibleServices.filter(ConfigSummary.isCustomized)
        otherServices = visibleServices.filter { !ConfigSummary.isCustomized($0) }
        updateSegmentHeader()
        updateEmptyState(searching: !text.isEmpty)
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
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 17, weight: .semibold)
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
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }
}

final class SpacerHeader: UIView {}

/// 列表行右侧状态徽章：插件已关闭（红）/ 已自定义（品牌紫）。胶囊形。
enum StatusChip {
    static func make(for service: LaunchService) -> UIView? {
        guard ConfigSummary.isCustomized(service) else { return nil }
        let off = ConfigSummary.record(for: service)?["enableTweaks"] as? Bool == false
        let label = PaddedLabel()
        label.insets = UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9)
        label.font = LHFont.scaled(12, .semibold, style: .caption1)
        label.lhAdjustsFontForContentSize()
        label.text = String(localizationKey: off ? "Tweaks Off" : "Customized")
        let color: UIColor = off ? .systemRed : .lhAccent
        label.textColor = color
        label.backgroundColor = color.withAlphaComponent(0.16)
        label.sizeToFit()
        label.frame.size = label.intrinsicContentSize
        label.layer.cornerRadius = label.frame.height / 2
        label.layer.masksToBounds = true
        return label
    }

    /// 胶囊 + 系统样式的 > 箭头，作为一个 accessoryView。iOS 12 无 SF Symbols 时只显示胶囊。
    static func accessory(with chip: UIView) -> UIView {
        guard #available(iOS 13.0, *),
              let chevron = UIImage(systemName: "chevron.right",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)) else {
            return chip
        }
        let arrow = UIImageView(image: chevron.imageFlippedForRightToLeftLayoutDirection())
        arrow.tintColor = .tertiaryLabel
        arrow.sizeToFit()
        let spacing: CGFloat = 8
        let height = max(chip.frame.height, arrow.frame.height)
        let container = UIView(frame: CGRect(x: 0, y: 0, width: chip.frame.width + spacing + arrow.frame.width, height: height))
        chip.frame.origin = CGPoint(x: 0, y: (height - chip.frame.height) / 2)
        arrow.frame.origin = CGPoint(x: chip.frame.maxX + spacing, y: (height - arrow.frame.height) / 2)
        container.addSubview(chip)
        container.addSubview(arrow)
        return container
    }
}
