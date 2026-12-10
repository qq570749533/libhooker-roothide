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
        let alert = LHAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Later"), style: .cancel))
        alert.addAction(LHAlertAction(title: applyNowTitle, style: .destructive) { _ in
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
        let alert = LHAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(LHAlertAction(title: String(localizationKey: "Later"), style: .cancel))
        alert.addAction(LHAlertAction(title: applyNowTitle, style: .destructive) { _ in
            userspaceReboot()
        })
        self.presentVC?.present(alert, animated: true, completion: nil)
    }
}

#endif

class ConfigSwitch: LHSwitchCell {
    var saveFunc: ((_ state: Bool) -> Void)?
    /// 单击左半区：只读查看完整描述。
    var onTapDescription: (() -> Void)?
    /// 单击右半区：编辑该插件备注。
    var onTapNote: (() -> Void)?
    /// 长按：在 Sileo 中打开该插件详情。
    var onLongPressOpen: (() -> Void)?
    /// 当前行对应的 dylib 全名：异步图标回填时据此防止复用错位。
    var rowIdentifier: String?
    /// 当前进行中的图标下载任务：复用/重配时取消，避免无效下载。
    var iconTask: URLSessionDataTask?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        // .subtitle 才能让 detailTextLabel（备注副标题）生效。
        super.init(style: .subtitle, reuseIdentifier: reuseIdentifier)
        // 1.5.8：长插件名不缩字，中间截断，整列字号一致。
        textLabel?.adjustsFontSizeToFitWidth = false
        textLabel?.lineBreakMode = .byTruncatingMiddle
        control.addTarget(self, action: #selector(self.didChange(sender:)), for: .valueChanged)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        contentView.addGestureRecognizer(tap)
        contentView.addGestureRecognizer(longPress)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        saveFunc = nil   // 自带的 didChange target 保留；外部回调只走 saveFunc
        onTapDescription = nil
        onTapNote = nil
        onLongPressOpen = nil
        rowIdentifier = nil
        iconTask?.cancel()
        iconTask = nil
        detailTextLabel?.text = nil
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        // 左半区（图标 + 标题）查看描述；右半区（靠近开关）编辑备注。
        let point = gesture.location(in: contentView)
        if point.x < contentView.bounds.midX {
            onTapDescription?()
        } else {
            onTapNote?()
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onLongPressOpen?()
    }

    @objc private func didChange(sender: UISwitch!) {
        Haptics.selection()
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.isOn)
    }
}

class SegmentedCell: UITableViewCell {
    public let segment = CapsuleSegmentedControl(items: nil)   // 1.5.9：与列表页同一个自绘胶囊分段控件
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
        let height = segment.heightAnchor.constraint(greaterThanOrEqualToConstant: LH.Size.segmentInRow)   // 1.5.9：36，与列表页一致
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
    
    @objc private func didChange(sender: CapsuleSegmentedControl) {
        // 1.5.9：触感由控件在用户改变选中时自己给出。
        guard let saveFunc = saveFunc else { return }
        saveFunc(sender.selectedSegmentIndex)
    }
}

/// 1.5.9：完全自绘的胶囊分段控件（UIControl 子类），不再依赖 UISegmentedControl 的私有子视图。
/// 1.5.8 在 layoutSubviews 里给系统滑块（subviews[numberOfSegments]）设 cornerRadius：系统滑块的小圆角与阴影是画在
/// 可拉伸图片里的，图片视图本身还外扩了阴影边距，裁剪它的 layer 改不了图片里那块圆角矩形的形状；系统在切换/布局动画时
/// 也会重设它。所以真机上只有外框变成胶囊。这里外框、滑块、文字、手势、动画、无障碍全部自己做，iOS 12–18 同一实现。
///
/// 对外接口与 UISegmentedControl 常用部分一致：init(items:)、selectedSegmentIndex（代码设置不发事件，带滑动动画）、
/// numberOfSegments、insertSegment(withTitle:at:animated:)、removeSegment(at:animated:)、removeAllSegments()、
/// setTitle(_:forSegmentAt:)、titleForSegment(at:)、addTarget(_:action:for: .valueChanged)。
/// 用户点击或拖动滑块改变选中时才发 .valueChanged，并给 selection 触感（调用方不必再触发）。
final class CapsuleSegmentedControl: UIControl {
    static let noSegment = UISegmentedControl.noSegment   // -1

    private static let thumbInset: CGFloat = 2
    private static let springDuration: TimeInterval = 0.3
    private static let springDamping: CGFloat = 0.85
    private static let pressedScale: CGFloat = 0.95

    private var titles: [String] = []
    private var labels: [UILabel] = []
    private let thumb = UIView()
    private var segmentElements: [SegmentElement] = []

    private var selectedIndex = CapsuleSegmentedControl.noSegment
    /// 滑块当前显示在哪一段（拖动中与 selectedIndex 不同）。
    private var displayedIndex = CapsuleSegmentedControl.noSegment
    /// 本次触摸是否从滑块上开始（是则拖动滑块）。
    private var isDraggingThumb = false
    private var touchDownIndex = CapsuleSegmentedControl.noSegment
    private var lastThumbSize = CGSize.zero

    // MARK: 初始化

    init(items: [Any]?) {
        super.init(frame: .zero)
        titles = (items ?? []).map { ($0 as? String) ?? String(describing: $0) }
        commonInit()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = Self.trackColour
        if #available(iOS 13.0, *) { layer.cornerCurve = .continuous }

        thumb.isUserInteractionEnabled = false
        thumb.backgroundColor = Self.thumbColour
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.12
        thumb.layer.shadowRadius = 4
        thumb.layer.shadowOffset = CGSize(width: 0, height: 2)
        thumb.layer.borderWidth = 0.5
        if #available(iOS 13.0, *) { thumb.layer.cornerCurve = .continuous }
        thumb.isHidden = true
        addSubview(thumb)
        updateThumbBorder()

        isAccessibilityElement = false
        rebuildLabels()
    }

    // MARK: 外观

    /// 轨道：系统 tertiarySystemFill（深浅色自适应）；iOS 12 用其浅色值。
    private static var trackColour: UIColor {
        if #available(iOS 13.0, *) { return .tertiarySystemFill }
        return UIColor(red: 118 / 255, green: 118 / 255, blue: 128 / 255, alpha: 0.12)
    }

    /// 滑块：浅色白色，深色 systemGray4（接近系统选中色）。
    private static var thumbColour: UIColor {
        if #available(iOS 13.0, *) {
            return UIColor { $0.userInterfaceStyle == .dark ? UIColor.systemGray4.resolvedColor(with: $0) : UIColor.white }
        }
        return .white
    }

    private static var textColour: UIColor {
        if #available(iOS 13.0, *) { return .label }
        return .black
    }

    private static var selectedFont: UIFont { LHFont.scaled(13, .semibold, style: .footnote) }
    private static var normalFont: UIFont { LHFont.scaled(13, .regular, style: .footnote) }

    private func updateThumbBorder() {
        // 系统同款：浅色下一圈极淡的描边，深色下不要。
        var dark = false
        if #available(iOS 13.0, *) { dark = traitCollection.userInterfaceStyle == .dark }
        thumb.layer.borderColor = UIColor.black.withAlphaComponent(dark ? 0 : 0.04).cgColor
        thumb.layer.shadowOpacity = dark ? 0.2 : 0.12
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateThumbBorder()
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateLabelFonts(animated: false)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    override var isEnabled: Bool {
        didSet {
            alpha = isEnabled ? 1 : 0.5
            for element in segmentElements { element.refresh() }
        }
    }

    override var intrinsicContentSize: CGSize {
        let line = max(Self.selectedFont.lineHeight, Self.normalFont.lineHeight)
        return CGSize(width: UIView.noIntrinsicMetric, height: max(LH.Size.segment, ceil(line) + 16))
    }

    // MARK: 对外接口（与 UISegmentedControl 一致）

    var numberOfSegments: Int { titles.count }

    var selectedSegmentIndex: Int {
        get { selectedIndex }
        set {
            let index = (0..<titles.count).contains(newValue) ? newValue : Self.noSegment
            guard index != selectedIndex || index != displayedIndex else { return }
            selectedIndex = index
            // 代码设置：不发 valueChanged；已在屏幕上时滑动过去。
            moveThumb(to: index, animated: window != nil && bounds.width > 0 && !thumb.isHidden)
        }
    }

    func insertSegment(withTitle title: String?, at segment: Int, animated: Bool) {
        let index = min(max(segment, 0), titles.count)
        titles.insert(title ?? "", at: index)
        if selectedIndex >= index { selectedIndex += 1 }
        if displayedIndex >= index { displayedIndex += 1 }
        rebuildLabels()
    }

    func removeSegment(at segment: Int, animated: Bool) {
        guard titles.indices.contains(segment) else { return }
        titles.remove(at: segment)
        if selectedIndex == segment { selectedIndex = Self.noSegment } else if selectedIndex > segment { selectedIndex -= 1 }
        displayedIndex = selectedIndex
        rebuildLabels()
    }

    func removeAllSegments() {
        titles.removeAll()
        selectedIndex = Self.noSegment
        displayedIndex = Self.noSegment
        rebuildLabels()
    }

    func setTitle(_ title: String?, forSegmentAt segment: Int) {
        guard titles.indices.contains(segment) else { return }
        let value = title ?? ""
        guard titles[segment] != value else { return }
        titles[segment] = value
        labels[segment].text = value
        segmentElements[segment].accessibilityLabel = value
    }

    func titleForSegment(at segment: Int) -> String? {
        titles.indices.contains(segment) ? titles[segment] : nil
    }

    // MARK: 布局

    private func rebuildLabels() {
        labels.forEach { $0.removeFromSuperview() }
        labels = titles.map { title in
            let label = UILabel()
            label.text = title
            label.textAlignment = .center
            label.textColor = Self.textColour
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.75
            label.lineBreakMode = .byTruncatingTail
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            addSubview(label)   // 在滑块之上
            return label
        }
        segmentElements = titles.indices.map { SegmentElement(control: self, index: $0) }
        accessibilityElements = segmentElements
        updateLabelFonts(animated: false)
        setNeedsLayout()
    }

    private func segmentRect(_ index: Int) -> CGRect {
        guard titles.count > 0 else { return .zero }
        let inset = Self.thumbInset
        let width = (bounds.width - inset * 2) / CGFloat(titles.count)
        return CGRect(x: inset + width * CGFloat(index), y: inset, width: width, height: bounds.height - inset * 2)
    }

    private func index(at point: CGPoint) -> Int {
        guard titles.count > 0, bounds.width > 0 else { return Self.noSegment }
        let width = (bounds.width - Self.thumbInset * 2) / CGFloat(titles.count)
        let raw = Int(floor((point.x - Self.thumbInset) / max(width, 1)))
        return min(max(raw, 0), titles.count - 1)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        for (i, label) in labels.enumerated() {
            label.frame = segmentRect(i).insetBy(dx: 6, dy: 0)
        }
        placeThumb(at: displayedIndex)
        for element in segmentElements { element.refresh() }
    }

    /// 不经过 transform 设置滑块位置（按下时滑块有缩放 transform，所以只改 bounds / center）。
    private func placeThumb(at index: Int) {
        guard titles.indices.contains(index), bounds.width > 0 else {
            thumb.isHidden = true
            return
        }
        thumb.isHidden = false
        let rect = segmentRect(index)
        if thumb.bounds.size != rect.size {
            thumb.bounds = CGRect(origin: .zero, size: rect.size)
        }
        thumb.center = CGPoint(x: rect.midX, y: rect.midY)
        if lastThumbSize != rect.size {
            lastThumbSize = rect.size
            thumb.layer.cornerRadius = rect.height / 2
            thumb.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: rect.size),
                                                  cornerRadius: rect.height / 2).cgPath
        }
    }

    private func moveThumb(to index: Int, animated: Bool) {
        let wasHidden = thumb.isHidden
        displayedIndex = index
        updateLabelFonts(animated: animated)
        for element in segmentElements { element.refresh() }
        guard animated, !wasHidden, titles.indices.contains(index) else {
            placeThumb(at: index)
            return
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: { self.placeThumb(at: index) })
        } else {
            UIView.animate(withDuration: Self.springDuration, delay: 0,
                           usingSpringWithDamping: Self.springDamping, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: { self.placeThumb(at: index) })
        }
    }

    private func updateLabelFonts(animated: Bool) {
        for (i, label) in labels.enumerated() {
            let font = i == displayedIndex ? Self.selectedFont : Self.normalFont
            guard label.font != font else { continue }
            if animated {
                UIView.transition(with: label, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                                  animations: { label.font = font })
            } else {
                label.font = font
            }
        }
    }

    private func setThumbPressed(_ pressed: Bool) {
        let transform = pressed ? CGAffineTransform(scaleX: Self.pressedScale, y: Self.pressedScale) : .identity
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: { self.thumb.transform = transform })
    }

    private func setLabelHighlighted(_ index: Int?) {
        for (i, label) in labels.enumerated() {
            let alpha: CGFloat = (i == index && i != displayedIndex) ? 0.5 : 1
            guard label.alpha != alpha else { continue }
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: { label.alpha = alpha })
        }
    }

    // MARK: 触摸（点击选段、按住滑块拖动）

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard titles.count > 0 else { return false }
        let point = touch.location(in: self)
        touchDownIndex = index(at: point)
        isDraggingThumb = touchDownIndex == displayedIndex && displayedIndex != Self.noSegment
        if isDraggingThumb {
            setThumbPressed(true)
        } else {
            setLabelHighlighted(touchDownIndex)
        }
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        if isDraggingThumb {
            let target = index(at: point)
            if target != displayedIndex {
                moveThumb(to: target, animated: true)
                Haptics.selection()
            }
        } else {
            let inside = bounds.insetBy(dx: -20, dy: -20).contains(point)
            setLabelHighlighted(inside && index(at: point) == touchDownIndex ? touchDownIndex : nil)
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        defer { finishTouch() }
        if isDraggingThumb {
            // 拖动：松手时滑块停在哪段就选哪段（拖动中每跨一段已给过触感）。
            commitSelection(displayedIndex, haptic: false)
            return
        }
        guard let touch = touch else { return }
        let point = touch.location(in: self)
        guard bounds.insetBy(dx: -20, dy: -20).contains(point) else { return }
        let target = index(at: point)
        guard target == touchDownIndex else { return }
        commitSelection(target, haptic: true)
    }

    override func cancelTracking(with event: UIEvent?) {
        finishTouch()
        if displayedIndex != selectedIndex { moveThumb(to: selectedIndex, animated: true) }
    }

    private func finishTouch() {
        if isDraggingThumb { setThumbPressed(false) }
        setLabelHighlighted(nil)
        isDraggingThumb = false
        touchDownIndex = Self.noSegment
    }

    /// 用户操作的选中：只有选中真的改变才发 valueChanged。
    fileprivate func commitSelection(_ index: Int, haptic: Bool) {
        guard titles.indices.contains(index) else { return }
        if displayedIndex != index { moveThumb(to: index, animated: true) }
        guard index != selectedIndex else { return }
        selectedIndex = index
        if haptic { Haptics.selection() }
        for element in segmentElements { element.refresh() }
        sendActions(for: .valueChanged)
    }

    /// 从滑块上开始的横向拖动归滑块，外层滚动视图的拖动手势不抢（同 UISlider 的做法）。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if isDraggingThumb, gestureRecognizer.view !== self, let pan = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: self)
            if abs(velocity.x) > abs(velocity.y) { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    // MARK: 无障碍：每段一个按钮元素（选中段带 selected）

    private final class SegmentElement: UIAccessibilityElement {
        private weak var control: CapsuleSegmentedControl?
        let index: Int

        init(control: CapsuleSegmentedControl, index: Int) {
            self.control = control
            self.index = index
            super.init(accessibilityContainer: control)
            refresh()
        }

        func refresh() {
            guard let control = control else { return }
            accessibilityLabel = control.titleForSegment(at: index)
            accessibilityFrameInContainerSpace = control.segmentRect(index)
            var traits: UIAccessibilityTraits = .button
            if control.selectedIndex == index { traits.insert(.selected) }
            if !control.isEnabled { traits.insert(.notEnabled) }
            accessibilityTraits = traits
        }

        override func accessibilityActivate() -> Bool {
            guard let control = control, control.isEnabled else { return false }
            control.commitSelection(index, haptic: true)
            return true
        }
    }
}
