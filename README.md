# libhooker

libhooker RootHide 版：iOS 15+ Hook 引擎、插件加载器与安全模式（thin arm64e）

## 基本信息

- 包名：`org.coolstar.libhooker`
- 当前版本：`1.6.9-38`
- 架构：`iphoneos-arm64e`
- 依赖：`firmware (>= 15.0), firmware (<< 18.0), roothide`
- 构建：GitHub Actions，Intel 免 brew（macos-15-intel）

## 详细说明

面向 iOS 15–17 RootHide 越狱（Dopamine RootHide）的 libhooker：Hook 引擎、插件加载器、安全模式，以及可选的插件管理器 libhooker Configurator。基于 CoolStar 的 libhooker 和 w2599 的 roothide 移植，由 Doimty 继续维护。

当前版本：**libhooker 1.6.9-38**，**Configurator 1.6.0**。

## 安装

在 Sileo / Zebra 中添加软件源：

```
https://doimty.github.io/
```

然后安装 `libhooker`，需要按进程管理插件时再装 `libhooker Configurator`。也可以从 [Releases](https://github.com/doimty/libhooker-roothide/releases) 下载 DEB 手动安装。安装或升级后重启用户空间，已有进程才会载入新版。

libhooker 与 ElleKit、Substrate、Substitute 互斥，并以 `Provides` 方式满足依赖它们的插件。

## 特点

- **低开销加载**：加载器不再把 Hook 引擎强制载入每个进程；线程暂停与内存后端预热每进程一次；查询页权限只取简要信息，解决 Sileo 刷新、安装时整机卡顿的问题。
- **RootHide 内存后端**：优先使用 bootstrap 提供的 `substrate_vm_protect` / `substrate_hook_memory`；缺失时（如 Dopamine 2.4.9.x）改用基于调试权限的本地 COW 写入，失败可回滚。
- **iOS 15 适配**：现代 dyld 后端与共享缓存符号查询，不依赖 iOS 16 才有的 dyld 接口。
- **兼容层**：提供 Substrate 与 ElleKit 接口，`TweakLoader.dylib` / `TweakInject.dylib` 指向 libhooker 加载器。
- **安全模式**：SpringBoard 崩溃保护与安全模式界面。

## libhooker Configurator

`manager/` 是基于 CoolStar libhooker Configurator 的独立附加包（1.6.0，需要 libhooker 1.6.9-23 或更新版本）：

- 按 App、SpringBoard、系统进程启停插件，逐进程设置插件允许/禁止列表。
- **白名单模式**：没有记录的进程一律不注入；未放行但装有插件的目标进程会以紫色标出。
- App 扩展可**跟随宿主**设置（只跳一层）。
- 配置损坏、符号链接、过大文件、外部写入时给出警告并可修复；支持重置和恢复备份、批量操作与左滑快捷操作。

设置自动保存，在目标进程下次启动时生效。配置格式见 [配置模式](docs/configuration-modes.md)，集成说明见 [Configurator 集成](docs/configurator-roothide.md)。

## 构建

配置好 roothide 版 `THEOS` 和 `build-config.mk` 指定的 iOS SDK 后，在仓库根目录执行：

```sh
make package          # 打包，产物在 packages/
make do               # 编译、打包并安装到设备（默认 SSH 别名 15，可用 THEOS_DEVICE_IP 指定）
make -C manager -f build-roothide.mk package   # 构建 Configurator，产物在 manager/packages/
```

`./mybuild.sh 1` 构建并安装默认引擎，`./mybuild.sh 2` 只打包。也可以用 `codemagic.yaml` 在 Codemagic 上构建，流程会先跑宿主测试再打包。

需要原上游构建方式时，执行 `make clean THEOS_PACKAGE_SCHEME=` 后再 `make package THEOS_PACKAGE_SCHEME=`。

## 代码结构

| 目录或文件 | 职责 |
| --- | --- |
| `libhooker/as-aarch64/`、`libhooker/disas-aarch64/` | AArch64 指令编码与重定位 |
| `libhooker/func/` | 函数入口 Hook、原调用跳板与短函数兼容 |
| `libhooker/mem/` | 内存后端、线程暂停、影子页事务、资源回滚和头部中继 |
| `libhooker/dyld/` | Mach-O 符号解析、镜像生命周期和共享缓存查询 |
| `libblackjack/objc/` | Objective-C 方法 Hook 与继承方法跳板 |
| `compat/` | Substrate 与 ElleKit 兼容接口 |
| `injector/`、`safemode/` | 插件筛选加载、崩溃保护与安全模式界面 |
| `roothide.mk`、`build-config.mk`、`layout/` | roothide 构建配置、安装布局和维护脚本 |
| `packaging/` | 原上游包信息与独立安装布局 |
| `tests/`、`scripts/` | 回归用例、包校验及设备测试工具 |

`roothide.mk` 按符号、重定位、内存、Objective-C 和兼容层分组维护实际源码清单。上游实现继续由根 `Makefile` 的非 roothide 分支管理。

## 本地验证

以下命令在仓库根目录执行：

```sh
python3 tests/test-ios15-packaging.py
bash scripts/test-host.sh
make package
python3 scripts/verify-package.py packages/org.coolstar.libhooker_1.6.9-38_iphoneos-arm64e.deb
bash scripts/build-device-rollback.sh
bash scripts/build-device-compat.sh
bash scripts/build-device-image-lookup.sh
```

宿主测试在 macOS 上使用 Xcode 命令行工具及 AddressSanitizer、UndefinedBehaviorSanitizer，覆盖指令编码、影子页、线程暂停、内存后端、Hook 资源、头部中继和符号缓存。包校验另需 `dpkg-deb`，检查元数据、相对链接、双架构、最低系统版本、引擎依赖及导出接口；更改包版本后应传入对应 DEB。校验 `libhooker` 名称的产物时，在命令末尾追加 `libhooker`。

`build-device-rollback.sh` 使用 `tests/device-rollback.entitlements.plist` 签名独立的双架构回滚测试程序，输出到 `worker/device-rollback/`，不连接或安装到设备。

`build-device-compat.sh` 使用含 XPC 头文件的 Xcode SDK 生成 `worker/device-compat/DeviceCompat-{arm64,arm64e}`。在设备上以引擎真实路径为参数运行，可验证 Mach-O 同页 Hook 与 launchd 使用的 `xpc_receive_mach_msg` 拦截及回复；测试仅修改自身进程。回滚工具的 `legacy-self-page` 案例额外验证本地后端重写自身代码页。

本地测试与打包通过不代表设备验收完成。注入、安全模式和实际 Hook 行为仍需在目标设备上验证。构建中间文件位于 `.theos/`、`worker/`，发行包位于 `packages/`，均不纳入版本控制。

`1.6.9-22+roothide` 是 iOS 15 镜像查找修复候选，不代表完整 ElleKit ABI 兼容或真机重启验收完成。崩溃地址与断言的对应关系、宿主回归覆盖和尚未验证的项目见 [调查记录](docs/ios15-launchd-lookup.md)。`worker/lh-image-probe` 在独立进程中查询 IOSurface 与两个私有符号，不安装 Hook、不写目标内存、不操作 launchd，也不会自动安装或运行到设备上。

## 更新记录

各版本改动见 [CHANGELOG](docs/CHANGELOG.md)，上游移植范围与剩余限制见 [移植记录](docs/upstream-memory-port.md)。

## 致谢与许可

- [CoolStar](https://github.com/coolstar) —— libhooker 与 libhooker Configurator 原作者。
- [w2599](https://github.com/w2599/libhooker-roothide) —— libhooker 的 roothide 移植。
- 本仓库在其基础上独立维护，保留完整提交历史。

This product includes software developed by CoolStar. 许可证见 [LICENSE](LICENSE)，Configurator 原许可证完整保留于 `manager/LICENSE`。
