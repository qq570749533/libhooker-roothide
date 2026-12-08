//
//  ThemeManager.swift
//  libhooker configurator
//
//  Created by Andromeda on 30/03/2021.
//  Copyright © 2021 coolstar. All rights reserved.
//
//  2026-12: 改为与 CocoaTop 现代版一致的设计语言（24pt 大圆角卡片、分组背景、彩色图标）。
//

import UIKit

class ThemeManager {

    static var labelColour: UIColor {
        if #available(iOS 13.0, *) {
            return .label
        } else {
            return .black
        }
    }

    static var secondaryLabelColour: UIColor {
        if #available(iOS 13.0, *) {
            return .secondaryLabel
        } else {
            return .gray
        }
    }

    /// 卡片（cell）背景。
    static var backgroundColour: UIColor {
        if #available(iOS 13.0, *) {
            return .secondarySystemGroupedBackground
        } else {
            return .white
        }
    }

    /// 页面背景。
    static var pageBackgroundColour: UIColor {
        if #available(iOS 13.0, *) {
            return .systemGroupedBackground
        } else {
            return UIColor(white: 0.94, alpha: 1)
        }
    }
}

/// 设计令牌，数值与 CocoaTop 现代版保持一致。
enum LHStyle {
    static let sectionCorner: CGFloat = 24
    static let rowHeight: CGFloat = 56
    static let iconSize: CGFloat = 32
    static let iconCorner: CGFloat = 8

    /// 让 inset-grouped 表格整体使用 24pt 圆角和分组背景。
    static func style(_ tableView: UITableView) {
        tableView.backgroundColor = ThemeManager.pageBackgroundColour
        guard #available(iOS 13.0, *), tableView.style == .insetGrouped else { return }
        // 私有 setter：让 UIKit 自己按我们的圆角绘制分组背景、高亮和分隔线（CocoaTop 同款做法）。
        let selector = NSSelectorFromString("_setSectionCornerRadius:")
        if tableView.responds(to: selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
            let setter = unsafeBitCast(tableView.method(for: selector), to: Setter.self)
            setter(tableView, selector, sectionCorner)
        }
    }

    /// 私有 setter 不可用时的兜底：按分组首尾行裁圆角。
    static func round(_ cell: UITableViewCell, in tableView: UITableView, at indexPath: IndexPath) {
        guard #available(iOS 13.0, *), tableView.style == .insetGrouped else { return }
        let rows = tableView.numberOfRows(inSection: indexPath.section)
        var mask: CACornerMask = []
        if indexPath.row == 0 { mask.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if indexPath.row == rows - 1 { mask.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        cell.layer.cornerCurve = .continuous
        cell.layer.maskedCorners = mask
        cell.layer.cornerRadius = mask.isEmpty ? 0 : sectionCorner
        cell.clipsToBounds = !mask.isEmpty
    }

    private static var iconCache: [String: UIImage] = [:]

    /// 32pt 彩色圆角方块 + 白色 SF Symbol，与 CocoaTop 行图标同尺寸。
    static func icon(_ symbol: String, color: UIColor) -> UIImage? {
        guard #available(iOS 13.0, *) else { return nil }
        let key = symbol + "|" + color.description
        if let cached = iconCache[key] { return cached }
        let size = CGSize(width: iconSize, height: iconSize)
        let configuration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        guard let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: iconCorner).fill()
            let glyphSize = glyph.size
            glyph.draw(in: CGRect(x: (size.width - glyphSize.width) / 2, y: (size.height - glyphSize.height) / 2,
                                  width: glyphSize.width, height: glyphSize.height))
        }
        iconCache[key] = image
        return image
    }

    /// 行高至少 56pt（自适应高度时的下限），与 CocoaTop 的卡片行接近。
    static func prepare(_ cell: UITableViewCell) {
        let identifier = "lh.minimumRowHeight"
        guard !cell.contentView.constraints.contains(where: { $0.identifier == identifier }) else { return }
        let constraint = cell.contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: rowHeight)
        constraint.priority = UILayoutPriority(999)
        constraint.identifier = identifier
        constraint.isActive = true
    }

    static var indigo: UIColor {
        if #available(iOS 13.0, *) { return .systemIndigo } else { return .purple }
    }

    static var teal: UIColor {
        if #available(iOS 13.0, *) { return .systemTeal } else { return .cyan }
    }

    static func titleFont() -> UIFont { .systemFont(ofSize: 17, weight: .semibold) }
}

/// 改完即存；这里只记录"哪些进程要重启才生效"，用底部胶囊横幅提示（仅本次运行有效）。
final class PendingRestart {
    enum Scope: Equatable {
        case none
        case process(String)
        case springBoard
        case all
    }

    static let shared = PendingRestart()
    static let didChange = Notification.Name("LHPendingRestartDidChange")
    private(set) var scope: Scope = .none

    func note(_ service: LaunchService) {
        if service.bundle.isEmpty && service.path.isEmpty { note(.all); return }
        if service.bundle == LaunchService.SpringBoard.bundle { note(.springBoard); return }
        note(.process(service.name))
    }

    func note(_ added: Scope) {
        let merged: Scope
        switch (scope, added) {
        case (.none, _): merged = added
        case (_, .none): merged = scope
        case (.all, _), (_, .all): merged = .all
        case let (old, new) where old == new: merged = old
        default: merged = .all // 不同进程混在一起时统一提示注销/重启用户空间。
        }
        scope = merged
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func clear() {
        scope = .none
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    var message: String? {
        switch scope {
        case .none: return nil
        case .springBoard: return String(localizationKey: "Saved. Respring from Dopamine to apply.")
        case .all: return String(localizationKey: "Saved. Respring or reboot userspace from Dopamine to apply.")
        case .process(let name):
            return String(format: String(localizationKey: "Saved. Restart %@ to apply."), name)
        }
    }
}

/// 底部毛玻璃胶囊横幅（48pt 起，24pt 圆角），挂在导航控制器上，跨页面保持显示。
final class LHRestartBanner: UIView {
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private static weak var current: LHRestartBanner?

    static let reservedHeight: CGFloat = 72

    static func attach(to navigationController: UINavigationController?) {
        guard let host = navigationController?.view else { return }
        if let banner = current, banner.superview === host { banner.refresh(); return }
        current?.removeFromSuperview()
        let banner = LHRestartBanner()
        host.addSubview(banner)
        banner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            banner.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            banner.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
        current = banner
        banner.refresh()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let background: UIView
        if #available(iOS 13.0, *) {
            background = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
            layer.cornerCurve = .continuous
        } else {
            background = UIView()
            background.backgroundColor = UIColor(white: 0.97, alpha: 0.96)
        }
        layer.cornerRadius = 24
        clipsToBounds = true
        alpha = 0
        isHidden = true
        addSubview(background)
        background.translatesAutoresizingMaskIntoConstraints = false

        let dot = UIView()
        dot.backgroundColor = .systemOrange
        dot.layer.cornerRadius = 4
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = ThemeManager.labelColour
        label.numberOfLines = 2
        button.setTitle(String(localizationKey: "Got It"), for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        button.addTarget(self, action: #selector(dismissPressed), for: .touchUpInside)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [dot, label, button] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: PendingRestart.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc func refresh() {
        let message = PendingRestart.shared.message
        label.text = message
        let hidden = message == nil
        guard hidden != isHidden || alpha == 0 else { return }
        if !hidden { isHidden = false; superview?.bringSubviewToFront(self) }
        UIView.animate(withDuration: 0.2, animations: { self.alpha = hidden ? 0 : 1 },
                       completion: { _ in self.isHidden = PendingRestart.shared.message == nil })
    }

    @objc private func dismissPressed() {
        PendingRestart.shared.clear()
    }
}
