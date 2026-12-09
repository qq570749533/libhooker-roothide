//
//  SettingsSwitchCell.swift
//  Sileo
//
//  Created by Amy on 16/03/2021.
//  Copyright © 2021 CoolStar. All rights reserved.
//
//  After all, why shouldn't I just copy this out of Sileo
import UIKit

/// 1.5.8：所有开关行的基类。开关作为 accessoryView（不再手写约束，长标题不会钻到开关下面，RTL/iPad 边距由系统处理）；
/// VoiceOver 把标题和开关合成一个元素（读作「标题, 开关, 开」，双击切换）。
class LHSwitchCell: UITableViewCell {
    public let control = UISwitch()

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        accessoryView = control
        textLabel?.font = LHFont.body()
        textLabel?.lhAdjustsFontForContentSize()
        isAccessibilityElement = true
    }

    override var accessibilityLabel: String? {
        get { textLabel?.text }
        set { }
    }
    override var accessibilityTraits: UIAccessibilityTraits {
        get { control.accessibilityTraits }
        set { }
    }
    override var accessibilityValue: String? {
        get { control.accessibilityValue }
        set { }
    }
    override func accessibilityActivate() -> Bool {
        guard control.isEnabled, isUserInteractionEnabled else { return false }
        control.setOn(!control.isOn, animated: true)
        control.sendActions(for: .valueChanged)
        return true
    }
}

class SettingsSwitchTableViewCell: LHSwitchCell {
    weak var presentVC: UIViewController?
    /// 1.5.8：无 defaultKey 时（详情页）用闭包回调，复用时在 prepareForReuse 清空，不再从外部 addTarget。
    var onChange: ((Bool) -> Void)?

    var defaultKey: String? {
        didSet {
            if let key = defaultKey { control.isOn = LHUserDefaults.standard.bool(forKey: key) }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onChange = nil
    }

    @objc private func didChange(sender: UISwitch!) {
        Haptics.selection()
        if let key = defaultKey {
            LHUserDefaults.standard.set(sender.isOn, forKey: key)
            if LHUserDefaults.standard.synchronize() {
                NotificationCenter.default.post(name: Notification.Name(key), object: nil)
            } else {
                sender.setOn(LHUserDefaults.standard.bool(forKey: key), animated: true)   // 1.5.8：回滚也带动画
                presentVC?.showPreferenceError()
            }
        } else {
            onChange?(sender.isOn)
        }
    }
}

#if !LHC_ROOTHIDE
class TweaksEnabledSwitch: LHSwitchCell {
    var presentVC: UIViewController?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
        control.isOn = !FileManager.default.fileExists(atPath: "/.disable_tweakinject")
    }
    
    @objc private func didChange(sender: UISwitch!) {
        Haptics.selection()
        if control.isOn {
            enableTweaks()
        } else {
            disableTweaks()
        }
        let title =  "\(userspaceRebootSupported() ? String(localizationKey: "Userspace Reboot") : String(localizationKey: "LDRestart"))" + " " + String(localizationKey: "Required")
        let message = "\(userspaceRebootSupported() ? String(localizationKey: "A userspace reboot") : String(localizationKey: "An ldrestart"))"
            + " " + String(localizationKey: "is required to apply changes")
        let applyNowTitle = userspaceRebootSupported() ? String(localizationKey: "Reboot Userspace") : String(localizationKey: "ldRestart")
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Later"), style: .cancel))
        alert.addAction(UIAlertAction(title: applyNowTitle, style: .destructive) { _ in
            userspaceReboot()
        })
        self.presentVC?.present(alert, animated: true, completion: nil)
    }
}

class OldABIEnabledSwitch: LHSwitchCell {
    var presentVC: UIViewController?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
        control.isOn = !FileManager.default.fileExists(atPath: "/.libhooker_disableOldABI")
    }
    
    @objc private func didChange(sender: UISwitch!) {
        Haptics.selection()
        if control.isOn {
            enableOldABI()
        } else {
            disableOldABI()
        }
        let title =  "\(userspaceRebootSupported() ? String(localizationKey: "Userspace Reboot") : String(localizationKey: "LDRestart"))" + " " + String(localizationKey: "Required")
        let message = "\(userspaceRebootSupported() ? String(localizationKey: "A userspace reboot") : String(localizationKey: "An ldrestart"))"
            + " " + String(localizationKey: "is required to apply changes")
        let applyNowTitle = userspaceRebootSupported() ? String(localizationKey: "Reboot Userspace") : String(localizationKey: "ldRestart")
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localizationKey: "Later"), style: .cancel))
        alert.addAction(UIAlertAction(title: applyNowTitle, style: .destructive) { _ in
            userspaceReboot()
        })
        self.presentVC?.present(alert, animated: true, completion: nil)
    }
}

#endif

class ConfigSwitch: LHSwitchCell {
    var saveFunc: ((_ state: Bool) -> Void)?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        // 1.5.8：长插件名不缩字，中间截断，整列字号一致。
        textLabel?.adjustsFontSizeToFitWidth = false
        textLabel?.lineBreakMode = .byTruncatingMiddle
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        saveFunc = nil   // 自带的 didChange target 保留；外部回调只走 saveFunc
    }
    
    @objc private func didChange(sender: UISwitch!) {
        Haptics.selection()
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.isOn)
    }
}

class SegmentedCell: UITableViewCell {
    public var segment: UISegmentedControl = CapsuleSegmentedControl()   // 1.5.8：与列表页同一个胶囊分段控件
    var keys = [String]() {
        didSet {
            guard keys != oldValue else { return }   // 1.5.8：标题不变时不重建分段（保留滑块状态）
            segment.removeAllSegments()
            for (index, key) in keys.enumerated() {
                segment.insertSegment(withTitle: key, at: index, animated: false)
            }
        }
    }
    var saveFunc: ((_ index: Int) -> Void)?
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        
        self.selectionStyle = .none
        self.contentView.addSubview(segment)
        segment.translatesAutoresizingMaskIntoConstraints = false
        // 1.5.8：挂在 contentView 的边距上，左右对称，上下有约束（大字号下行高自适应，不再被裁切）。
        let g = contentView.layoutMarginsGuide
        let height = segment.heightAnchor.constraint(greaterThanOrEqualToConstant: LH.Size.segmentInRow)
        NSLayoutConstraint.activate([
            segment.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            segment.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            segment.topAnchor.constraint(equalTo: g.topAnchor),
            segment.bottomAnchor.constraint(equalTo: g.bottomAnchor),
            height
        ])
        segment.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        saveFunc = nil
    }
    
    @objc private func didChange(sender: UISegmentedControl!) {
        Haptics.selection()
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.selectedSegmentIndex)
    }
}

/// 1.5.8：胶囊形分段控件。外框圆角 = 高度/2，系统选中滑块也裁成胶囊（圆角 = 滑块高度/2）；
/// 仍是系统 UISegmentedControl：选中滑动动画、配色、深浅色、无障碍、selectedSegmentIndex/valueChanged 均不变。
/// iOS 12 没有滑块且边框由系统描绘，裁切会切掉边框，保持系统外观。
class CapsuleSegmentedControl: UISegmentedControl {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard #available(iOS 13.0, *) else { return }
        applyCapsule()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }

    @available(iOS 13.0, *)
    private func applyCapsule() {
        layer.cornerRadius = bounds.height / 2
        layer.cornerCurve = .circular
        layer.masksToBounds = true
        guard let indicator = selectionIndicator() else { return }   // 找不到就只保留外框胶囊，不崩
        indicator.layer.cornerRadius = indicator.bounds.height / 2
        indicator.layer.cornerCurve = .circular
        indicator.layer.masksToBounds = true
    }

    /// iOS 13+ 的选中滑块是排在各段背景之后、下标为 numberOfSegments 的 UIImageView；
    /// 私有结构变化时退回按类名 / 尺寸识别，仍找不到就返回 nil。
    private func selectionIndicator() -> UIView? {
        guard numberOfSegments > 0, bounds.height > 0 else { return nil }
        let segmentWidth = bounds.width / CGFloat(numberOfSegments)
        func plausible(_ view: UIView) -> Bool {
            view.bounds.height > bounds.height * 0.5 && view.bounds.height <= bounds.height + 0.5
                && view.bounds.width > segmentWidth * 0.5 && view.bounds.width < bounds.width - 1
        }
        let views = subviews
        if numberOfSegments < views.count, views[numberOfSegments] is UIImageView, plausible(views[numberOfSegments]) {
            return views[numberOfSegments]
        }
        for view in views {
            let name = String(describing: type(of: view))
            if (name.contains("Selection") || name.contains("Indicator")) && plausible(view) { return view }
        }
        return nil
    }
}
