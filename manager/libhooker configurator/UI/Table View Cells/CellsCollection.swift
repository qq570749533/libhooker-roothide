//
//  SettingsSwitchCell.swift
//  Sileo
//
//  Created by Amy on 16/03/2021.
//  Copyright © 2021 CoolStar. All rights reserved.
//
//  After all, why shouldn't I just copy this out of Sileo
import UIKit

class SettingsSwitchTableViewCell: UITableViewCell {
    
    public var control: UISwitch = UISwitch()

    weak var presentVC: UIViewController?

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
        
        self.selectionStyle = .none
        LHStyle.prepare(self)
        self.contentView.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor).isActive = true
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }
    
    @objc private func didChange(sender: UISwitch!) {
        if let key = defaultKey {
            LHUserDefaults.standard.set(sender.isOn, forKey: key)
            if LHUserDefaults.standard.synchronize() {
                PendingRestart.shared.note(.all) // 全局开关影响所有进程。
                NotificationCenter.default.post(name: Notification.Name(key), object: nil)
            } else {
                sender.isOn = LHUserDefaults.standard.bool(forKey: key)
                presentVC?.showPreferenceError()
            }
        }
    }
}

#if !LHC_ROOTHIDE
class TweaksEnabledSwitch: UITableViewCell {
    private var control: UISwitch = UISwitch()
    var presentVC: UIViewController?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        
        self.selectionStyle = .none
        LHStyle.prepare(self)
        self.contentView.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor).isActive = true
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
        control.isOn = !FileManager.default.fileExists(atPath: "/.disable_tweakinject")
    }
    
    @objc private func didChange(sender: UISwitch!) {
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

class OldABIEnabledSwitch: UITableViewCell {
    private var control: UISwitch = UISwitch()
    var presentVC: UIViewController?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        
        self.selectionStyle = .none
        LHStyle.prepare(self)
        self.contentView.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor).isActive = true
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
        control.isOn = !FileManager.default.fileExists(atPath: "/.libhooker_disableOldABI")
    }
    
    @objc private func didChange(sender: UISwitch!) {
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

class ConfigSwitch: UITableViewCell {
    public var control: UISwitch = UISwitch()
    var saveFunc: ((_ state: Bool) -> Void)?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        
        self.selectionStyle = .none
        LHStyle.prepare(self)
        self.contentView.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor).isActive = true
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }
    
    @objc private func didChange(sender: UISwitch!) {
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.isOn)
    }
}

class SegmentedCell: UITableViewCell {
    public var segment: UISegmentedControl = UISegmentedControl()
    var keys = [String]() {
        didSet {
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
        LHStyle.prepare(self)
        self.contentView.addSubview(segment)
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.centerYAnchor.constraint(equalTo: self.centerYAnchor).isActive = true
        segment.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor, constant: 2.5).isActive = true
        segment.leadingAnchor.constraint(equalTo: self.layoutMarginsGuide.leadingAnchor, constant: 2.5).isActive = true
        segment.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)
    }
    
    @objc private func didChange(sender: UISegmentedControl!) {
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.selectedSegmentIndex)
    }
}


/// 首页状态卡：版本、iOS 并排，越狱名称单独一行（名称较长，如 Dopamine RootHide 3.0.13-31）。
class StatusCardCell: UITableViewCell {
    private let versionBlock = StatusCardCell.block()
    private let iOSBlock = StatusCardCell.block()
    private let jailbreakBlock = StatusCardCell.block()

    private static func block() -> (UIStackView, UILabel, UILabel) {
        let value = UILabel()
        value.font = .systemFont(ofSize: 17, weight: .semibold)
        value.textColor = ThemeManager.labelColour
        value.adjustsFontSizeToFitWidth = true
        value.minimumScaleFactor = 0.7
        let caption = UILabel()
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = ThemeManager.secondaryLabelColour
        let stack = UIStackView(arrangedSubviews: [value, caption])
        stack.axis = .vertical
        stack.spacing = 2
        return (stack, value, caption)
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        let top = UIStackView(arrangedSubviews: [versionBlock.0, iOSBlock.0])
        top.axis = .horizontal
        top.distribution = .fillEqually
        top.spacing = 12
        let divider = UIView()
        if #available(iOS 13.0, *) { divider.backgroundColor = .separator } else { divider.backgroundColor = .lightGray }
        let stack = UIStackView(arrangedSubviews: [top, divider, jailbreakBlock.0])
        stack.axis = .vertical
        stack.spacing = 12
        contentView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
        ])
        versionBlock.2.text = String(localizationKey: "Version")
        iOSBlock.2.text = String(localizationKey: "iOS")
        jailbreakBlock.2.text = String(localizationKey: "Jailbreak")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(version: String, jailbreak: String, iOS: String) {
        versionBlock.1.text = version
        jailbreakBlock.1.text = jailbreak
        iOSBlock.1.text = iOS
    }
}

/// 首页大标题下方的状态胶囊：注入中 / 已暂停 / 待生效。
class LHStatusHeaderView: UIView {
    enum State { case loading, active, paused, pending }

    private let pill = UIView()
    private let dot = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.backgroundColor = ThemeManager.backgroundColour
        pill.layer.cornerRadius = 15
        if #available(iOS 13.0, *) { pill.layer.cornerCurve = .continuous }
        dot.layer.cornerRadius = 4
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = ThemeManager.labelColour
        addSubview(pill)
        pill.addSubview(dot)
        pill.addSubview(label)
        for view in [pill, dot, label] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            pill.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            pill.heightAnchor.constraint(equalToConstant: 30),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 12),
            dot.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
        preservesSuperviewLayoutMargins = true
        update(state: .loading)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(state: State) {
        switch state {
        case .loading:
            dot.backgroundColor = .lightGray
            label.text = String(localizationKey: "Loading settings…")
        case .active:
            dot.backgroundColor = .systemGreen
            label.text = String(localizationKey: "Injecting tweaks")
        case .paused:
            dot.backgroundColor = .systemGray
            label.text = String(localizationKey: "Tweaks paused")
        case .pending:
            dot.backgroundColor = .systemOrange
            label.text = String(localizationKey: "Changes pending restart")
        }
    }
}
