# 更新记录

各版本的改动说明，新版本在前。完整安装包见 [Releases](https://github.com/doimty/libhooker-roothide/releases)。

`1.6.9-38` 安全模式标记改 O_NOFOLLOW+普通文件校验：标记路径被预置为符号链接时不再跟随截断目标文件（崩溃信号处理器中以 SpringBoard 权限运行）；注入端管理器与插件双上限都满后早停，不再逐个解析剩余 Filter plist。

`1.6.9-37` 配置文件存在但损坏、超限或为符号链接时注入端改 fail-closed：不注入任何插件并记录错误，白名单不再因文件损坏静默失效；文件不存在（从未配置或已删除）仍按默认全部注入，删除等同重置。CI 改 macos-15-intel。

`1.6.9-36` 注入端支持 App 扩展跟随宿主（`inheritBundle`，只跳一次）和白名单模式（`configurationMode` = 1 时没有记录的进程一律不注入），配合 Configurator 1.6.0；格式约定见 [配置格式](docs/configuration-modes.md)。

`1.6.9-35` 在 -32 基础上撤回 -28 的三处代码改动（加载器空目录提前返回与按路径识别 SpringBoard、镜像路径查询改回 dladdr、加载器恢复强制依赖引擎），保留 -29 到 -32 的引擎改动与改名。



`1.6.9-32` 只改一处：内存后端查询页权限时 `mach_vm_region_recurse` 改用 short info（`VM_REGION_SUBMAP_SHORT_INFO_COUNT_64`），只取 `is_submap`/`protection`，不再让内核统计整个共享缓存区域的驻留/脏页；其余与 -31 相同，用于验证 refresh/targets 耗时是否下降。`1.6.9-31` 回退 `1.6.9-30`：用户反馈 -30 在 iOS 15.1.1 Dopamine RootHide 上越狱后黑屏无法启动，-29 正常；引擎、加载器与安装脚本整体回到 -29 代码（不含 Filter 缓存、锁外预解析、哈希线程表、脏区间写入、新增日志与 prerm），只在 -29 原有的 `libhooker commit:` debug 日志行后追加分段耗时（暂停、刷新、校验、中继、入口、恢复、收尾）。`1.6.9-29` 降低 Hook 引擎在已注入插件的进程里的开销：线程暂停与内存后端的预热改为每进程一次（原先每个 Hook 事务都重复），引擎加载时镜像登记只记 header、路径改为查询时解析（避免与镜像数平方相关的 dyld 查询），`MSFindSymbol(NULL, …)` 对共享缓存镜像不再逐个 dlopen/dlclose、先查内存符号表再读磁盘本地符号区；提交事务新增 debug 级耗时日志（`libhooker commit:`）便于在设备上测量。`1.6.9-28` 降低每个新进程的加载开销（加载器不再强制把 Hook 引擎载入每个进程，和 ElleKit 一致；插件目录为空时加载器不初始化 CoreFoundation；镜像登记改用路径查询，不再逐镜像 dladdr），修复 Sileo 刷新时大量 mv/chown/chmod 子进程导致的卡顿。此前版本基于上游 `w2599/libhooker-roothide` 1.6.9-25（含入口覆盖分析、共享缓存索引、系统子框架 header-relay 修复），合入本 fork 的 iOS 15 镜像查找、fork-state 修复与 Configurator；Dopamine 2 内存后端沿用本 fork 的增强移植（写入器内重试权限恢复）。移植范围、回归方法和剩余限制见 [移植记录](docs/upstream-memory-port.md)。
