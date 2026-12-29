# 配置格式：App 扩展跟随宿主与白名单模式（引擎 1.6.9-36 / Configurator 1.6.0）

本文是 `org.coolstar.libhooker.plist` 的读写约定，注入端（`injector/config-policy.c`）、Configurator（`manager/`）和其它读写这份配置的工具（如 CocoaReborn）都按这里实现。旧字段的含义见 `injector/config-policy.h` 顶部注释，这里只写新增部分。

## 顶层结构

```
org.coolstar.libhooker.plist
├─ tweaksEnabled / webProcessTweaks   全局开关，两种模式共用，切换模式时不动
├─ configurationMode                  整数 1 = 白名单；其它（缺失、布尔、小数、字符串、其它整数）= 黑名单
├─ tweakconfigs                       当前生效的一套，注入端只读这一套
└─ stashedTweakconfigs                另一种模式的那套；注入端不读，其它工具也不要改
```

- 两套配置放在同一个文件里，切换是一次原子写（读最新内容 → 应用修改 → 写临时文件并 fsync → rename）。不要拆成两个文件，也不要用符号链接（注入端拒绝符号链接，并按配置损坏 fail-closed：不注入任何插件）。
- 文件不得超过 4 MiB（`MAX_CONFIGURATION_BYTES`）。超限时注入端按配置损坏 fail-closed（不注入任何插件），所以写入方必须在写之前检查大小。
- 布尔值只认 CFBoolean，整数只认非浮点 CFNumber。`<integer>1</integer>` 不是 true，`<false/>` 也不是整数 0。

## 记录选择

对每个进程只选一条记录，字段不合并：

1. `tweakconfigs.bundles[进程 bundle id]`
   - 若该记录的 `inheritBundle` 是非空字符串且不等于自身：改用 `bundles[inheritBundle]` 整条记录（只跳一次）；宿主没有记录，或宿主记录自身带有效 `inheritBundle`（链式跟随）时，都视为宿主没有记录，直接进入第 3 步，不再查 `paths`。跟随记录的其它字段一律忽略。
   - `inheritBundle` 不是字符串、为空或指向自己时，这条记录按普通记录处理。
2. `tweakconfigs.paths[逻辑可执行路径]`
3. 黑名单模式：`tweakconfigs.default`；白名单模式：**没有记录 = 不注入**（即使 default 被改成允许）。
4. 内建默认值（`enableTweaks` 默认 true）。

选中记录的 `enableTweaks`：缺失 = true；存在但不是布尔值（整数、字符串等）时，黑名单模式按缺失处理（true，与旧版一致），**白名单模式视为不注入**（宁可少注入，不让一个写错类型的值把进程加进白名单）。

`tweaksEnabled = false` 和 `webProcessTweaks = false`（对 WebContent）在两种模式下都优先。

### App 扩展

扩展进程（`PlugIns/*.appex`、iOS 16 的 `Extensions/*.appex`）的 main bundle 就是 appex 本身，所以用 appex 自己的 `CFBundleIdentifier` 匹配 `bundles`。没有记录的扩展走 default（黑名单）或不注入（白名单），**不会自动继承宿主**。「跟随宿主」写成：

```
bundles["com.foo.app.widget"] = { inheritBundle: "com.foo.app", enableTweaks: false }
```

`enableTweaks: false` 是写给不认识 `inheritBundle` 的旧注入端看的：它们会把跟随记录当普通记录，没有这个字段就等于「全部加载」，有了就是屏蔽。新注入端选中跟随记录后只读宿主记录，跟随记录自己的字段（包括这个）一律忽略。读取方不要依赖它存在（旧 Configurator 写的跟随记录没有它）。

关闭「跟随宿主」时，Configurator 把扩展此刻实际生效的配置（按上面的规则解析，宿主自己也在跟随时就是 default / 白名单下不注入）另存为扩展自己的记录，效果与继承相同时不留记录。

不要用路径做扩展的键：容器路径里带 UUID，App 更新或重装后会变。

## 白名单模式的约定

- `tweakconfigs.default` 固定为 `{enableTweaks: false}`，这样不认识 `configurationMode` 的旧版本读到的意思也是对的。发现被改动时 Configurator 提示「修复」。
- 允许一个进程：写 `{enableTweaks: true}`（或带自选插件列表的完整记录）。移出（Configurator 与 CocoaReborn 相同）：记录里除 `enableTweaks`（和跟随记录的 `inheritBundle`）外还有别的字段（如自选插件列表）时，保留为 `{enableTweaks: false, …其它字段}`，再次允许时恢复原来的列表；否则删除该记录，但如果还有启用的路径记录会让它继续注入，就改写一条 `{enableTweaks: false}` 的 bundle 记录盖住（不删路径记录）。跟随记录移出时整条删除（或换成屏蔽记录）。除此之外白名单里不保留 `enableTweaks = false` 的记录（和没有记录等价）。WebContent 在白名单下也要单独允许 `bundles["com.apple.WebKit.WebContent"]`。
- 单个进程的修改永远只写 `tweakconfigs`（当前生效的那套），不碰 `stashedTweakconfigs`。
- 切换模式：`stashedTweakconfigs` ↔ `tweakconfigs` 互换并写 `configurationMode`，三项在同一次写入中完成。黑名单 → 白名单的「从当前配置生成」：有记录且会注入的进程（含跟随记录）原样复制，关闭的记录丢弃，`default` 设为屏蔽。反方向不做转换，直接恢复保存的黑名单。
- 会覆盖已保存的另一套时、重置、恢复备份、修复配置文件之前，Configurator 先把整个文件备份成 `org.coolstar.libhooker.plist.bak-yyyyMMdd-HHmmss`（UTC；同一秒内再备份依次加 `-01`…`-99`，不会互相覆盖；保留最近 3 份；只有严格符合这个格式的文件才算备份、才会被清理），「更多 › 恢复备份」可还原。备份在锁内、对刚重新读到的最新内容做（是否需要备份也按它判断），备份失败就不写；只有写入成功后才清理旧备份，恢复时刚选中的那份一定保留。
- 重置：按文件里最新的模式（在锁内判断）。黑名单删掉全部记录；白名单重建为只允许 SpringBoard、设置、WebContent（屏蔽的 default 照旧）。另一套不动。
- 所有写入（单个进程、移出白名单、批量、重置、切换）都在 `<plist>.lock` 锁内对重新读到的最新文件计算，模式已被别处切换时，针对旧模式的修改直接跳过（内容没有变化时不重写文件，界面提示未保存）。批量操作逐个按注入端规则判断、像单个修改一样归一化，且不会移出/关闭 SpringBoard、设置、WebContent，也不会允许、启用或关闭跟随宿主的扩展（由宿主决定）。
- 锁文件 `<plist>.lock`：以 `O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC`、0644 打开（不改属主；mobile 只读打开即可 flock），必须是只有一个链接的普通文件，否则拒绝写入。持锁只有几毫秒，等锁最多约 0.5 秒，拿不到就放弃这次修改并告诉用户没有保存。

## 不在这一层解决的事

- 白名单只决定 libhooker 往哪些进程加载插件；systemhook、TweakLoader 仍会进入每个进程，所以它不能防越狱检测，那要靠 RootHide 黑名单。不要把未允许的 App 自动同步进 RootHide 黑名单（iOS 15 arm64e 开启 dyld 修复时被拉黑的扩展会走 REJECT 路由，拉不起来）。
- 配置文件存在但损坏、超限或被换成符号链接时注入端 fail-closed：不注入任何插件并记录错误，白名单不会因文件损坏静默失效；文件不存在（从未配置，或已被删除）才按默认全部加载，删除与从未配置不可区分，等同重置。Configurator 用与注入端相同的读取规则（`O_NOFOLLOW`、必须是普通文件、不超过 4 MiB、必须能解析成字典 plist）：符号链接、非普通文件、超限或内容无效时按空配置显示，拒绝普通修改，首页提示并提供「修复配置文件」（先备份，再换成普通文件：符号链接目标可读时复制其内容，否则重置为空）；修复或删除文件后注入恢复。
