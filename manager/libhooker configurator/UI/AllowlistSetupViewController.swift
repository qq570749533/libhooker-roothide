//
//  AllowlistSetupViewController.swift
//  libhooker configurator
//
//  1.6.0：生成白名单前的预览——从当前配置生成或空白名单，推荐项（SpringBoard、设置）可多选，
//  显示「将允许 N 个进程，另外 M 个已安装的 App 不再注入」。确认后由首页一次写入完成切换。
//

import UIKit

final class AllowlistSetupViewController: UITableViewController {
    /// true = 从当前（黑名单）配置生成；false = 空白名单，只加推荐项。
    var convert = true
    /// 「重新生成…」时让用户选择来源。
    var askSource = false

    private struct Recommendation {
        let key: LHProcessKey
        let nameKey: String
        let symbols: [String]
    }
    // 不允许「设置」的话 PreferenceLoader 不加载，插件的设置页会消失。
    // 与重置、批量保护用的是同一组（LHConfigMigration.recommended）。
    // 白名单下网页插件也要单独允许 WebContent（「网页插件」总开关只是额外的一道门）。
    private let recommendations = zip(LHConfigMigration.recommended, [
        ("SpringBoard", ["house.fill"]), ("Settings", ["gearshape.fill", "gear"]), ("Web Content", ["globe"])
    ]).map { Recommendation(key: $0.0, nameKey: $0.1.0, symbols: $0.1.1) }
    private var selected = Set<LHProcessKey>()
    private var installedIdentifiers: [String]?
    private let active = LHUserDefaults.standard.dictionary(forKey: "tweakconfigs") ?? [:]

    private var sourceSection: Int? { askSource ? 0 : nil }
    private var recommendedSection: Int { askSource ? 1 : 0 }

    // 作为卡片弹窗（LHAlertController.contentController）的内容显示；取消/切换按钮由弹窗提供。
    override func viewDidLoad() {
        super.viewDidLoad()
        // 推荐项默认勾选；在当前黑名单里被关闭的默认不勾。
        let webTweaks = LHUserDefaults.standard.bool(forKey: "webProcessTweaks")
        for item in recommendations where LHProcessConfiguration.processEnabled(in: active, bundle: item.key.bundle,
                                                                              path: item.key.path, allowlist: false) {
            if LaunchService.isSystemService(item.key.bundle) && !webTweaks { continue }
            selected.insert(item.key)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let identifiers = LSApplicationWorkspace.default().allInstalledApplications().compactMap { $0.lhIdentifier() }
            DispatchQueue.main.async { [weak self] in
                self?.installedIdentifiers = identifiers
                self?.tableView.reloadData()
            }
        }
    }

    private var seeds: [LHProcessKey] { recommendations.map { $0.key }.filter { selected.contains($0) } }

    private var nextConfigs: [String: Any] {
        convert ? LHConfigMigration.allow(fromDeny: active, seeds: seeds) : LHConfigMigration.freshAllow(seeds: seeds)
    }

    private var preview: String {
        let next = nextConfigs
        let allowed = LHConfigMigration.allowedCount(next)
        guard let identifiers = installedIdentifiers else {
            return String(format: String(localizationKey: "%d processes will be allowed."), allowed)
        }
        let blocked = identifiers.filter {
            !LHProcessConfiguration.processEnabled(in: next, bundle: $0, path: "", allowlist: true)
        }.count
        return String(format: String(localizationKey: "%d processes will be allowed; %d other installed apps will no longer load tweaks."),
                      allowed, blocked)
    }

    /// 当前选择对应的切换方式（弹窗的「切换」按钮读取）。
    var seed: LHSwitchSeed { convert ? .convert(seeds) : .fresh(seeds) }

    override func numberOfSections(in tableView: UITableView) -> Int { askSource ? 2 : 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == sourceSection ? 2 : recommendations.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        String(localizationKey: section == sourceSection ? "Start From" : "Also Allow")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == sourceSection {
            return String(localizationKey: convert
                ? "Processes with their own rule keep it; processes without one stop loading tweaks."
                : "Only the processes selected below will load tweaks.")
        }
        return String(localizationKey: "Without Settings, tweak preference pages (PreferenceLoader) disappear.") + "\n\n" + preview
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell") ?? UITableViewCell(style: .default, reuseIdentifier: "Cell")
        cell.textLabel?.font = LHFont.body()
        cell.textLabel?.lhAdjustsFontForContentSize()
        cell.textLabel?.textColor = ThemeManager.labelColour
        cell.tintColor = .lhAccent
        if indexPath.section == sourceSection {
            let isConvert = indexPath.row == 0
            cell.textLabel?.text = String(localizationKey: isConvert ? "Generate from Current Configuration" : "Empty Allowlist (Recommended Only)")
            cell.imageView?.image = SettingsIcon.make(isConvert ? ["arrow.triangle.2.circlepath", "arrow.2.circlepath"] : ["square.dashed", "square"], tint: .brand)
            cell.accessoryType = convert == isConvert ? .checkmark : .none
            return cell
        }
        let item = recommendations[indexPath.row]
        cell.textLabel?.text = String(localizationKey: item.nameKey)
        cell.imageView?.image = SettingsIcon.make(item.symbols, tint: .brand)
        cell.accessoryType = selected.contains(item.key) ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        Haptics.selection()
        if indexPath.section == sourceSection {
            convert = indexPath.row == 0
        } else {
            let key = recommendations[indexPath.row].key
            if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
        }
        tableView.reloadData()
    }
}
