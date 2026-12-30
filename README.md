# ZDroid KPW4 — Kindle Paperwhite 4 微信读书极简启动器

> **适用范围（请先核对）**
> - **仅针对机型**：**Kindle Paperwhite 4**（第 10 代，内核 `4.1.15-lab126`，已内置固件 `5.15.1` / `5.16.10.0.1` / `5.17.1.0.3` / `5.18.1` 驱动；**KPW3 / KPW5 / Oasis / Scribe 等其他机型不可用**）。
> - **仅针对优化版本**：**微信读书墨水屏版 `2.1.2`**（实机完整验证于 **KPW4 5.18.1 + 微信读书 2.1.2**；其他版本微信读书未做完整实测）。
> - **前提条件**：Kindle 已越狱，且书架里已经能直接点击运行 `.sh` 脚本（例如已装 WinterBreak / `sh_integration_launcher`，书架里能跑 `KOReader.sh` / `kTerm.sh` 的环境）。

专为 **KPW4（单核 Cortex-A9 / 512 MB 内存 / 1072×1448 300 ppi）** 从零编写的极简启动器：去掉多机型冗余包袱，**无需 SSH、无需懂命令行**，直接从本仓库下载文件拷入 Kindle，在书架点击图标即可完成离线安装、启动微信读书、合盖休眠与安全返回 Kindle 书架。

### 已安装 v1.2.x：更新到 v1.2.2

不用重装，微信读书的登录和已下的书都还在。第一次安装不要看这段，从下面「一、快速上手」做。

相对 v1.2.1，这一版重点强化了**长时间阅读防闪退、内存自愈与触控唤醒稳定性**：

- **内存防 OOM 与锁屏前自动瘦身**：将 `dalvik.vm.heapgrowthlimit` 提升至 `160m` 并重新启用 ART HSpace OOM 堆压缩，修复连续翻页/手写视图导致的 6 MB 堆分配闪退；同时新增锁屏冻结前按需触发 `trim-memory RUNNING_LOW`（阈值 `WEREAD_TRIM_MB=140`，30 分钟单调时钟冷却 + 刷新 `sleep.lock`），在无感时机主动回收微信读书冗余内存；
- **上游 0.4.123 深度调校同步**：加入 `epwfix`（`libinputflinger.so` `epoll_wait` 无超时修补，消除触控唤醒延迟）、`extra_free_kbytes=9094` 低内存水线保护、`wd_touch_quiet` 防读时看门狗误触发、`bgnice_tick` 绝对优先级 `renice` 与健壮 `zygote` 检测，以及 VM/JIT/块设备参数微调；
- **全版本 `vdloop` Mode 2 开箱即用（延续自 v1.2.1）**：离线底座包内置 `5.15.1` / `5.16.10.0.1` / `5.17.1.0.3` / `5.18.1` 全部 4 档 KPW4 固件的 `vdloop.ko`，与 `v1.2.1` 底座包完全一致（已是 v1.2.1 的老用户无需重复下载 127 MB 底座包）。

更新步骤（用鼠标即可）：

1. 在 Kindle 上先彻底退出：书架上的 **Stop**，或正在看书时左下角长按约 2 秒。退回到 Kindle 自己的书架后，再插电脑。
2. 从 [v1.2.2 发布页](https://github.com/iamzhangjinpeng/zdroid-kpw4/releases/tag/v1.2.2) 下载 **Source code (zip)**（如从 v1.2.0 或更早升级，需同时下载 **`zdroid-kpw4-assets-offline.tar.gz`**；已是 v1.2.1 则无需重下底座包），并解压。
   - zip 解开是一个文件夹（`zdroid-kpw4-1.2.2`），里面有 `runtime`、`config`、`entries`、`tools`，以及 `prebuilt/kpw4/veradroid-epd`。
   - tar.gz 解开是一个 `assets` 文件夹，里面有更新后的 `bin/hwcomposer.kindle.so`、`bin/vdminipanel` 以及全部 4 档固件的 `kmod/extra/4.1.15-lab126/pw4-*/vdloop.ko`（里面的 `bin/veradroid-epd` 仍是上游原件，不要用它盖掉第 5 步的新文件）。
3. 打开 Kindle 盘符里的 **`zdroid-kpw4`** 文件夹。不要动旁边的 **`zdroid-kpw4-sys.img`**，那是已经装好的系统盘，盖掉就要重装。
4. 用 zip 里的 `runtime`、`entries`、`tools` 三个文件夹，替换 Kindle 里 `zdroid-kpw4` 下的同名文件夹。`config` 里只覆盖 **`zdroid.conf`** 这一个文件。
5. （从 v1.2.0 或更早升级时）把 zip 里的 **`prebuilt/kpw4/veradroid-epd`** 覆盖到 Kindle 的 **`zdroid-kpw4/bin/veradroid-epd`**。
6. （从 v1.2.0 或更早升级时）把底座包 `assets/bin/` 里的 **`hwcomposer.kindle.so`** 和 **`vdminipanel`** 覆盖到 Kindle 的 **`zdroid-kpw4/bin/`**，并把 `assets/kmod/extra` 合并覆盖到 Kindle 的 **`zdroid-kpw4/kmod/extra`**（启用全版本 `vdloop` Mode 2）。
7. 若 Kindle 的 `documents` 里已经有 `ZDroid-WeRead.sh`、`ZDroid-Diag.sh`，用 zip 里 `entries` 下的同名文件盖上去。
8. 安全弹出，拔线，点书架上的 **ZDroid WeRead**。
9. 打开 `zdroid-kpw4/logs/start.log`，看到 `vdloop: mounted` 和 `mode 2` 即表示已启用模式 2。想改回以前的挂载方式，在 `zdroid-kpw4/state/loop-kmod` 里写入 `0`。

如果你本来就在这台电脑上用 git 更新，并且已把新版底座包解压到 `assets/`，可以一行完成：

```sh
git checkout main
git pull
sh tools/deploy-kpw4.sh --usb /Volumes/Kindle && sync
```

只克隆仓库、没有解压新版底座包的话，这条命令不会带上新版 `hwcomposer.kindle.so`、`vdminipanel` 和 `vdloop.ko`，请先解压新版底座包到 `assets/` 或改用上面的鼠标步骤。

![Kindle Paperwhite 4 书架脚本封面效果](docs/images/bookshelf-icons.png)

---

## 一、快速上手：小白也能直接从本仓库完成安装

![零 SSH 纯离线安装全景图](docs/images/install-flow.png)

你**不需要去上游到处找文件**，直接在本仓库就能拿齐除微信读书 APK 外的全部安装材料。

### 准备工作：准备 3 样东西 + 2 GB 空间
确保 Kindle 剩余空间 **>= 2.0 GB**，并在电脑上准备好以下 3 样文件：

1. **打开本仓库的 [Releases (`v1.2.2`)](https://github.com/iamzhangjinpeng/zdroid-kpw4/releases/tag/v1.2.2) 页面，在同一个页面里下载两个文件**：
   - **`Source code (zip)`**：本启动器的最新完整脚本代码（解压后得到 `zdroid-kpw4-1.2.2` 文件夹）；
   - **`zdroid-kpw4-assets-offline.tar.gz`**（约 127 MB）：KPW4 纯开源离线底座包（已内置最新 `hwcomposer.kindle.so 0.4.122`、`vdminipanel 0.4.88` 与全套 4 档固件 `vdloop.ko`，开箱即用 `vdloop` Mode 2）。自编译的 `veradroid-epd`（600ms 延迟全刷 + `fb.lock` 防撕裂）在源码包的 `prebuilt/kpw4/veradroid-epd` 里。
2. **微信读书墨水屏版 `2.1.2` APK**：请自行从官方渠道下载（闭源商业软件，本仓库不提供下载）。

---

### 第 1 步：合并底座包并拷贝到 Kindle（支持纯鼠标拖拽，无需命令行）

#### 方法 A：纯鼠标操作（不懂命令行直接照做）
1. 先解压从 Release 下载的 **`Source code (zip)`**（得到 `zdroid-kpw4-1.2.2` 文件夹），再解压 **`zdroid-kpw4-assets-offline.tar.gz`**（得到里面的 `assets` 文件夹，含 `bin`、`kmod`、`rootfs` 三个子目录）。
2. 把这个 `assets` 文件夹复制合并到 `zdroid-kpw4-1.2.2` 文件夹里，确认 `zdroid-kpw4-1.2.2/assets/rootfs/kpw4-rootfs.tar.gz` 存在。不要用底座包里的 `veradroid-epd` 覆盖 `prebuilt/kpw4/veradroid-epd`。
3. 把 Kindle 用数据线连上电脑，打开 Kindle 盘符，按下面 4 步复制文件：
   - 在 Kindle 根目录新建两个文件夹：`zdroid-kpw4-src` 和 `zdroid-apks`；
   - 把 `zdroid-kpw4-1.2.2` 里的 `runtime`、`config`、`entries`、`installer`、`tools`、`assets`、`prebuilt`、`LICENSE` 这 8 项全部复制到 Kindle 的 **`zdroid-kpw4-src/`** 里；
   - 把 `zdroid-kpw4-1.2.2/entries/ZDroid-Install.sh` 复制到 Kindle 的 **`documents/`** 里；
   - 把你准备好的 **微信读书 `2.1.2` APK** 复制到 Kindle 的 **`zdroid-apks/`** 里。
4. **拷贝完成后，拔线前请对照下面核对 Kindle U 盘目录结构**（最常见报错 `Missing .../assets/bin` 都是因为忘了解压 `.tar.gz` 或多套/少套了一层 `assets` 文件夹）：
   ```text
   Kindle 根目录/
   ├── documents/
   │   └── ZDroid-Install.sh
   ├── zdroid-apks/
   │   └── 微信读书_2.1.2.apk
   └── zdroid-kpw4-src/
       ├── runtime/
       ├── config/
       ├── entries/
       ├── installer/
       ├── tools/
       ├── prebuilt/
       │   └── kpw4/
       │       └── veradroid-epd      ← 本仓库的翻页修复，安装时盖掉底座包里的旧文件
       ├── LICENSE
       └── assets/                    ← 必须刚好这一层（不要多套 assets/assets/）
           ├── bin/                   ← 点进去能看到 fbink、veradroid-epd 等文件
           ├── kmod/
           └── rootfs/
               └── kpw4-rootfs.tar.gz
   ```
5. 核对无误后，在电脑上**安全弹出 Kindle**，拔掉数据线。

#### 方法 B：macOS / Linux 命令行一键完成（如果你习惯终端）
```sh
git clone https://github.com/iamzhangjinpeng/zdroid-kpw4.git
tar -xzf /你的下载路径/zdroid-kpw4-assets-offline.tar.gz -C zdroid-kpw4
cd zdroid-kpw4

# 1. 校验底座包完整性（应显示 ok=30 missing=0）
sh tools/prepare-assets.sh --verify

# 2. 一键写入离线安装包到 Kindle（macOS 默认挂载在 /Volumes/Kindle）
sh tools/deploy-kpw4.sh --stage-usb /Volumes/Kindle

# 3. 放入你本地下载的微信读书 2.1.2 APK 并刷盘
cp /你的下载路径/weread_2.1.2*.apk /Volumes/Kindle/zdroid-apks/
sync
```
执行完成后，安全弹出 Kindle 拔线即可。

---

### 第 2 步：在 Kindle 书架点击「离线安装 (ZDroid Install)」

1. 拔线后回到 Kindle 书架，你会看到一本带微信读书图标和 `INSTALL` 徽章的 **`ZDroid Install`**，点击它。
2. **安装过程中你会看到什么**：
   - 屏幕会依次显示中文进度：`检查 KPW4 4.1.15 binder.ko` → `正在创建 1536MB ext4 镜像（每 64MB 刷新一次进度）` → `格式化系统镜像` → `正在解压 KPW4 AOSP rootfs` → `安装完成！`。
   - **耗时约 3–6 分钟**，全程自动防休眠。期间屏幕短暂停在某个数字属于正常写盘，**切勿强按电源键或插拔数据线**。
   - 如果屏幕提示“缺少匹配的 binder 模块”，说明你的 KPW4 固件内核版本暂未被 4 个内置驱动覆盖，脚本会自动安全退出，**不会损伤 Kindle 系统**。
3. 看到 **「ZDroid KPW4 安装完成！」** 提示后，几秒钟会自动回到书架，书架上会出现无边框微信读书图标的 **`ZDroid WeRead`**（以及辅助脚本）。

---

### 第 3 步：第 1 次启动「微信读书 (ZDroid WeRead)」

1. 在书架点击 **`ZDroid WeRead`**。
2. **第 1 次启动会发生什么（总计约 3–5 分钟，仅首次如此）**：
   - 屏幕提示 `正在启动微信读书 (ZDroid KPW4)…`（后台会自动停掉 Kindle 原生书库框架，腾出约 110 MB 真物理内存）；
   - 自动安装你放进 `zdroid-apks/` 的微信读书 2.1.2 APK，并删掉安装包腾出空间；
   - 自动禁用 13 个无用后台组件（包含 512 MB 内存下最容易触发卡死的 `:seg` 分词子进程）；
   - 屏幕提示 **`首次启动正在预优化微信读书… 仅执行一次（约 1–2 分钟），请稍候`**（完成 `interpret-only` 预校验，防止首次冷启动卡死）；
   - 完成后自动直接进入微信读书界面。
3. **首次进去后建议做的事**：
   - 扫码登录你的微信读书账号；
   - **随便打开一本书，正常翻看 20–30 页，顺便点开目录、切换一下字体/字号** —— 这一步会让 Android 记录你的阅读与翻页热点，方便下一步自动编译成机器码。

---

### 第 4 步：第 2 次及以后启动（自动热点编译，后续 0 秒直进）

- **第 2 次启动 `ZDroid WeRead`**：系统检测到你刚才看书已经攒出阅读/翻页热点，会在进微信读书前自动把常用路径编译为 ARM 原生机器码（屏幕提示 **`正在将已记录的阅读热点编译为机器码…`**，耗时约 **2–3 分钟**）；编完后翻页、加载会明显更快。
- **第 3 次及以后的日常启动（每 7 天自动体检，平时 0 秒直进）**：
  - 7 天内的每次开机直接 **0 秒跳过编译**，约 **35–40 秒** 直进微信读书；
  - 距上次检查满 **7 天**（`AOT_BOOT_INTERVAL_D=7`）且存在新热点时，下次从 Kindle 启动微信读书前会自动调用 `--check-prof true` 由 `profman` 做精确去重判定：真新增 **>= 2%** 立即合编进机器码，无实质新增则 **3–5 秒跳过**并刷新计时，不依赖亮屏插电、也绝不反复磨损闪存。

---

### 第 5 步：安装完成后清理临时文件（强烈推荐，立省 134 MB）

确认微信读书运行顺畅后，退回 Kindle 书架并连上电脑 USB，删除安装期临时文件即可：
- 删除 Kindle 根目录的 **`zdroid-kpw4-src/`** 文件夹（立省 **134 MB**）；
- 删除 Kindle `documents/` 里的 **`ZDroid-Install.sh`**；
- **可选（让书架最清爽）**：由于默认 `KINDLE_UI=stop` 下退出会自动关闭容器、热点编译也会自动触发，你还可以把 `documents/` 里的 `ZDroid-Stop.sh` 和 `ZDroid-AOT.sh` 也删掉，书架只留 **`ZDroid-WeRead.sh`**（启动微信读书）和 **`ZDroid-Diag.sh`**（备用导出诊断日志）两张干净的微信读书封面图标。

> **千万不要删的文件**：Kindle 根目录的 **`zdroid-kpw4-sys.img`**（1.5 GB，存着系统和你的账号/书籍/字体）和 **`zdroid-kpw4/`** 文件夹（10 MB，运行核心）。

---

## 二、日常使用指南与正常现象说明

![ZDroidHome 自研桌面与控制面板](docs/images/zdroid-home-ui.png)

![KPW4 阅读手势与交互分布图](docs/images/gestures-guide.png)

### 1. 日常手势（0ms 单指翻页直通）
- **顶部最上沿向下滑**：呼出本仓库自研的 **`ZDroidHome` 精简中文悬浮控制面板**（纯 Java 零第三方库、内核 `inotify` 零轮询触发、无半透明灰幕防残影）：
  - **前光亮度**：支持步长 `1` 的 `－`/`＋` 精细调光、直接点击分段进度条一帧跳转、一键关/开灯（记忆上次亮度）；
  - **核心开关**：整屏全刷、清晰/高清切换（默认清晰模式均衡高速；高清模式启用 16 级全灰阶看图无残影）、夜间反色、Wi-Fi 开关；
  - **快捷操作**：回书架桌面（Kindle 3 列书封网格，以后多装其他阅读 App 自动排入）、安全清缓存（不删书与登录态，底栏纯黑清晰提示释放 MB）、返回 Kindle（已默认校准东八区北京时间，纯黑白分段条与空白底栏设计防叠影）。
- **右上角长按 2 秒**：随时手动整屏全刷清残影（平时每翻 10 页也会自动全刷一次）。
- **左下角 / 右下角长按 2 秒**：安全退出微信读书并返回 Kindle 原生书架（自动卸载镜像，退回后可直接插 USB 传书；默认 `KINDLE_UI=stop` 模式下两者效果相同，若在 `user.conf` 中改为 `KINDLE_UI=freeze`，左下角为冻结秒回，右下角为强制彻底关闭并卸载镜像）。
- **按电源键 / 合盖休眠（强烈推荐的日常用法）**：
  - 只是暂停看书几个小时，**不需要退回 Kindle**，直接按电源键或合盖即可！
  - 休眠时会自动抽取你当前在读的微信读书封面作为屏保并冻结省电，**开盖只需 3 秒即可分步解冻秒回刚才的阅读页**；
  - 默认不自动退出（`SAVER_EXIT_H=0`），隔夜唤醒也是秒回；**如果想要“连续息屏超过 8 小时后，下次唤醒自动彻底关闭容器”来保护电池**，在系统盘 `user.conf` 里加一行 `SAVER_EXIT_H=8` 即可。

### 2. 日常耗时预期与常见现象（遇到别慌）
| 场景 | 正常耗时 / 现象 | 说明 |
|---|---|---|
| 从 Kindle 书架进入微信读书 | 约 **40–50 秒** | 单核 512 MB 冷启动 Android 7.1 + 微信读书 2.1.2 的正常耗时；开机中段会自动避开整点 `:32–:59` 防止无响应，最多多等十几秒 |
| 从微信读书退回 Kindle 书架 | 约 **1 分钟** | 因为 `KINDLE_UI=stop` 模式启动时关闭了亚马逊原生框架以腾出 110 MB 内存，退回时需要重启 Kindle 框架；期间出现短暂白屏与「正在恢复 Kindle 书架」提示属正常，**不是死机** |
| 点开一本大书或刚换新下载字体 | 黑屏 / 加载约 **5–10 秒** | 单核加载大体积中文字体渲染排版所致；看熟后触发热点编译会逐步提速 |
| 下载云端字体时一直转圈 | 下载大字体包较慢 | 耐心等待下完即可，尽量不要连续狂点；另外系统也已自动把 Kindle 自带字体（黑体/宋体/楷体/Bookerly）只读映射到 Android 的 `KindleFonts/` 目录 |
| 偶发一次“应用已停止” | 点重新打开即可 | Android 7.1 系统 `libssl.so` 极低概率偶发网络关闭异常，与本启动器无关，重进即正常 |

### 3. 安装与使用其他 Android App（可选）
除微信读书外，也可以直接装入其他轻量阅读或笔记类 App，**无需命令行**：

1. **安装方式**：退回 Kindle 原生书架并插上 USB 数据线，把 `.apk` 文件直接复制到 Kindle 根目录的 **`zdroid-apks/`** 文件夹里（没有就新建一个）；安全弹出拔线后点击书架上的 **`ZDroid WeRead`** 启动容器，开机后会自动静默安装（屏幕提示 `正在安装 xxx.apk …`）。
   - 安装成功后会自动删除源 `.apk`；若失败会重命名为 `.apk.failed`，失败原因记录在 `zdroid-kpw4/logs/start.log`。
2. **如何打开新装的 App**：
   - 默认开机直达微信读书（`BOOT_TO_HOME=0`），进入后从**屏幕顶部下滑打开控制面板 → 点左下角「回桌面」**，即可进入内置的 **`ZDroidHome`** 3 列书架桌面，所有已装 App 会自动排入书架卡片（微信读书固定置顶），点封面启动。
   - 若经常在多个阅读 App 之间切换，可在系统盘 `/mnt/base-us/system/zdroid-kpw4/user.conf` 中添加一行 `BOOT_TO_HOME=1`，改为开机先停在桌面自选应用。
3. **选包硬性要求（KPW4 + Micro-AOSP 7.1 环境）**：
   - **CPU 架构**：必须支持 **32 位 ARM（`armeabi-v7a` 或 universal 通用包）**，纯 `arm64-v8a` 无法安装；
   - **系统版本**：最低版本需满足 **`minSdkVersion <= 25`（兼容 Android 7.1）**，要求 Android 8.0+ 的新版 App 需寻找墨水屏版或旧版本；
   - **无 Google 服务（GMS）**：强依赖 Google Play 服务的 App 无法运行；
   - **空间与内存**：默认 1.5 GB ext4 镜像在装完微信读书 2.1.2 与编译缓存后约余 **400 MB**，且 KPW4 仅有 512 MB 物理内存，建议只装轻量阅读器，避免同时驻留多个重型 App。
4. **卸载与降级（零命令行）**：
   - **屏幕上直接卸载**：在 `ZDroidHome` 书架桌面**长按任意第三方 App 图标**，弹出纯黑白确认框后点「确认卸载」即可静默卸载（自动保护系统核心组件，不可卸载系统应用）；
   - **任意用户 App 升降级**：直接把旧版或换签名 `.apk` 放入 `zdroid-apks/`，开机后 `ApkPkgReader` 会自动解析 APK 真实包名并精准替换目标用户应用（不会误删微信读书，也不会清空其他 App 的编译缓存）。

### 4. 遇到问题怎么排查？
在 Kindle 书架点击 **`ZDroid Diag`**，屏幕提示导出完成后接上 USB，打开 Kindle 里的 `zdroid-kpw4/logs/` 即可拿到最新的 `diag-*.txt` 全维度诊断报告（含内存、CPU、主日志、面板/显示日志和 Android 崩溃现场）。

---

## 三、上游仓库致谢与文件来源说明

本项目所有宿主脚本（`runtime/`、`entries/`、`installer/`、`tools/`、`config/`）均为面向 KPW4 从零编写的纯 POSIX Shell 代码，采用 **GPL-3.0-or-later** 开源；容器底层架构、预编译原生二进制、4.1.15 内核驱动与 Micro-AOSP 7.1.1 rootfs 均源自以下两个优秀的开源上游项目：

| 上游仓库 | 从该上游获取了哪些文件 | 存放位置 |
|---|---|---|
| **[xyc0677/veradroid-mini](https://github.com/xyc0677/veradroid-mini)**<br>（`veradroid-mini-legacy-0.1.0.tar.gz`） | • **15 个 KPW4 ARM 原生引擎二进制**（`assets/bin/`）：`veradroid-epd`、`veradroid-input`、`hwcomposer.kindle.so`、`libvdshim.so`、`vdkaf`、`vdkaf-sf`、`vdmemd`、`vdlmk`、`vdloopdio`、`vdminipanel`、`vdnocap`、`vdshutwatch`、`pivot_init`、`netd-hostnet`、`fbink`<br>• **KPW4 4.1.15 内核模块**（`assets/kmod/`）：`pw4-5151` / `pw4-5161001` / `pw4-5171003` / `pw4-5181` 的 `binder.ko` + `uinput.ko`，以及 `zram.ko`。感谢上游提供的 `vdloop.ko`，自 v1.1.5 起离线包放在 `kmod/extra/`（对得上固件才启用）。底座包里的 `veradroid-epd` 仍是上游原件；v1.2.0 的翻页修复在本仓库 `prebuilt/kpw4/veradroid-epd`，安装时覆盖 | 打包在本仓库 **Release 附件** `zdroid-kpw4-assets-offline.tar.gz` 中（本地放在 `assets/bin/` 与 `assets/kmod/`，不进入 Git 源码树） |
| **[xyc0677/veradroid](https://github.com/xyc0677/veradroid)**<br>（`VeraDroid-Offline-Legacy.zip` → `veradroid-legacy-0.9.5.tar.gz`） | • **Micro-AOSP 7.1.1 Cortex-A9 512MB rootfs 镜像**（`assets/rootfs/kpw4-rootfs.tar.gz`，124 MB，内置 `ro.vd.oec=2` 与 `VeraIME`；安装/启动时会自动移除原镜像自带桌面并换装本仓库自研 `ZDroidHome.apk`） | 打包在本仓库 **Release 附件** `zdroid-kpw4-assets-offline.tar.gz` 中（本地放在 `assets/rootfs/`，不进入 Git 源码树） |
| **本仓库自研源码** | `apps/zdroid-home/`（纯 Java 自研桌面、控制面板与 APK 包名解析器 `runtime/ZDroidHome.apk`）、`config/zdroid.conf`、`runtime/**`、`entries/**`、`installer/install-kpw4.sh`、`tools/**`、`assets/MANIFEST.txt` | 直接托管在本 Git 仓库中 |
| **用户自行准备（严禁入库）** | 微信读书墨水屏版 `2.1.2` APK（版权归腾讯公司所有）、Kindle 本机生成的 `zdroid-kpw4-sys.img`、个人 `user.conf` 与日志 | 仅留在用户本机与 Kindle 中 |

> 如果你希望不依赖本仓库 Release 附件、完全自己从上面两个上游原始发布包重新提取底座，也可以使用内置脚本：
> ```sh
> sh tools/prepare-assets.sh \
>     --mini   /path/to/veradroid-mini-legacy-0.1.0.tar.gz \
>     --legacy /path/to/VeraDroid-Offline-Legacy.zip
> ```

---

## 四、技术优化要点（供进阶玩家与开发者参考）

![KPW4 4.1.15 运行时架构与实机优化对比](docs/images/architecture-perf.png)

- **系统盘默认走 vdloop（Mode 2 直通 eMMC）**：感谢上游 VeraDroid Mini 的 `vdloop.ko`。对上固件时，系统盘不再在页缓存里存三份；Mode 2 成功后不再定时 `--drop`。模块缺失、`insmod` 失败或挂载失败自动退回普通 loop。退回后仍是：进入阅读界面前不 drop，之后前 60 秒每 `3s`、阅读态每 `15s`，且最近触摸 `45s` 内跳过。`LOOP_KMOD` 不读 `user.conf`（挂载发生在读配置之前）；要关写 `zdroid-kpw4/state/loop-kmod` 为 `0`。
- **每十页先画再刷**：`prebuilt/kpw4/veradroid-epd` 在计满十页时先用普通波形画出这一页，停稳 `600ms` 再全刷。连着翻会把这次全刷推到更新的一页。什么时候改这个等待，见 [docs/epd-page-flash.md](docs/epd-page-flash.md)。安装和 USB 更新都会用这个文件盖掉底座包里的旧 `veradroid-epd`。
- **单核 A9 极致响应与防 ANR**：`KFB_HOLD=0`、`KFB_SETTLE=18`、`KFB_DITHER=0`（防 KPW4 PxP 竖条纹）、`KFB_Y8=1`、`KFB_HZ=30`、`BOOST_MS=550`、`G_WINDOW=0`；冷启动避开 `:32–:59` 整点 `TIME_TICK`，休眠唤醒统一 `android_thaw_staged 3` 分步解冻；`vdmemd` + `dedup` 双看门狗自愈。
- **自研极简桌面与控制面板（`ZDroidHome.apk`）**：纯 Android 7.1 API 25 Java 零第三方库（约 **45 KB**），安装/启动时自动物理移除上游 `VeraHome` 并同步到 `/system/priv-app/ZDroidHome/`；支持书架长按卸载第三方 App、纯 Java `ApkPkgReader` 精准解析待装 APK 包名；分段黑白调光条（步长 `1`）+ 零灰幕防残影设计；可在 `user.conf` 中设 `BOOT_TO_HOME=1` 改为开机先停在书架网格。
- **回桌面内存提醒（手动重启微信读书）**：回到 `ZDroidHome` 桌面时只检查微信读书进程，不自动杀进程；PSS 达到 `WEREAD_HINT_PSS_MB`（默认 180MB）或系统 `MemAvailable` 低于 `WEREAD_HINT_MEM_MB`（默认 80MB）时，在桌面顶部显示提示条，由用户点「重启微信读书」才 `force-stop`，下次点开冷启动。关闭期间仅微信读书卡片短暂拦截（点按有提示），其他 App 照常打开。点 `×` 后留在桌面期间按 `WEREAD_HINT_COOLDOWN_S`（默认 30 分钟）不再重复提示，进入微信读书后重新判断；可在 `user.conf` 中设 `WEREAD_HINT=0` 关闭。注意 `WEREAD_HINT_PSS_MB=180` 与锁屏前瘦身的 `WEREAD_TRIM_MB=140` 是不同口径（PSS 含共享库按比例分摊，trim 只看 statm private+VmSwap），数值不能直接比大小；两者独立触发、互不影响。
- **个人配置覆盖（热更新不丢失）**：在系统盘 `/mnt/base-us/system/zdroid-kpw4/user.conf` 中覆写 `config/zdroid.conf` 的参数（如 `BOOT_TO_HOME`、`TZ_OVERRIDE`、`AOT_BOOT_INTERVAL_D`、`KFB_CONTRAST`、`KFB_FLASH`、`WIFI_IDLE_OFF_MIN`、`SAVER_EXIT_H`、`WEREAD_HINT`）。`LOOP_KMOD` 例外，关闭请写 `zdroid-kpw4/state/loop-kmod`。
- **编译桌面、热更新与上游跟踪**：
  ```sh
  sh tools/build-zdroid-home.sh                           # 从源码重编签名 runtime/ZDroidHome.apk
  sh tools/deploy-kpw4.sh --usb /Volumes/Kindle && sync   # USB 热更（自动 sh -n 校验）
  sh tools/deploy-kpw4.sh --ssh root@192.168.x.x          # SSH 热更
  sh tools/check-upstream.sh                              # 检查双上游 KPW4 增量更新
  ```

---

## 五、开源许可与免责声明

本项目自有代码以 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 发布，详见 [LICENSE](LICENSE)。
越狱与第三方系统改造存在一定风险，请提前备份 Kindle 中的重要个人书籍与文档；本仓库仅提供面向 KPW4 的开源脚本与上游开源底座打包便利，不包含任何闭源商业软件。
