//
//  AppDelegate.swift
//  libhooker configurator
//
//  Created by CoolStar on 9/28/20.
//  Copyright © 2020 coolstar. All rights reserved.
//

import UIKit
import Metal
import CoreImage
import ObjectiveC

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    
    var window: UIWindow?

    /// 1.5.9.2：在主 storyboard 和任何 UISwitch 创建之前检查 GPU，必要时装上 CoreUI 的软件渲染兜底。
    override init() {
        super.init()
        LHGPUFallback.installIfNeeded()
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Override point for customization after application launch.
        LHUserDefaults.standard.register(defaults: [
            "tweaksEnabled": true,
            "webProcessTweaks": true
        ])
        if #available(iOS 13.0, *) {
            window?.tintColor = .lhAccent
        }
        return true
    }

}

/// 1.5.9.2：粗体文本 + 开/关标签时，UISwitch 在进程内用 CoreUI 的共享 CIContext 描画 I/O 标签；
/// 进程拿不到 Metal 设备时 CoreImage 退回 GL，GL 也拿不到就空指针崩溃。
/// 权限文件已补 iokit-user-client-class；这里是兜底：仅当 Metal 不可用时，
/// 把 +[CUIShapeEffectStack sharedCIContext] 换成 CPU 软件渲染的 CIContext。有 Metal 时什么都不做。
enum LHGPUFallback {
    private static var context: CIContext?

    static func installIfNeeded() {
        let device = MTLCreateSystemDefaultDevice()
        NSLog("LHC Metal device: %@", device?.name ?? "nil")
        guard device == nil else { return }
        guard let cls = objc_getClass("CUIShapeEffectStack") as? AnyClass,
              let method = class_getClassMethod(cls, NSSelectorFromString("sharedCIContext")) else {
            NSLog("LHC: no Metal device, CUIShapeEffectStack.sharedCIContext not found; fallback skipped")
            return
        }
        let ctx = CIContext(options: [.useSoftwareRenderer: true])
        context = ctx
        let block: @convention(block) (AnyObject) -> CIContext = { _ in ctx }
        method_setImplementation(method, imp_implementationWithBlock(block))
        NSLog("LHC: no Metal device, CoreUI CIContext now uses the software renderer")
    }
}
