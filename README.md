# ZDroid KPW4 — Kindle Paperwhite 4 微信读书极简启动器

专为 **Kindle Paperwhite 4（10 代 `moonshine/rex` / i.MX6SLL 单核 Cortex-A9 / 512 MB RAM / Linux 4.1.15 / 1072×1448 300 ppi）** 从零编写的纯 POSIX Shell 极简宿主运行时。

聚焦单一目标：**在 512 MB 单核 KPW4 上以最低开销、最佳墨水屏阅读手感与长续航，稳定运行微信读书墨水屏版（`2.1.2` / `1.9.7`），并支持零 SSH 书架一键安装、启动、休眠与安全返回 Kindle 书架。**

---

## 一、KPW4 实机优化亮点

本运行时完全去除了多机型通用框架的包袱（零在线更新、零多机型探测、零 `dumpsys window` 锁屏轮询），全部针对 **KPW4 4.1.15 + 512 MB 单核** 深度调优，已在实机（固件 `5.18.1` + 微信读书 `2.1.2`）验证：

- **根治 4.1.15 双层 loop 三份页缓存风暴**：
  - 兼容 KPW4 特有的 `/dev/loop/0`（带斜杠）挂载名，精准解析出底层 eMMC 分区（如 `/dev/mmcblk1p10`），每 `3s` 清理镜像文件与底层块设备的冗余页缓存，并将预读调优为 eMMC `128 KB` / loop `64 KB`。
  - 实机对比：`kworker/u2` 由 **29% → 0.6%**，`kworker/u3` 由 **~35% → 1%**，`kswapd0` 由 **3.3% → 0%**，微信读书主缺页频率降低 **80 倍以上**。
- **快启与无干扰阅读**：
  - 冷启动约 **27s** 完成 Android 引导，去除了每次开机重复的 `settings` / `am` JVM 进程启动，整体冷启耗时约 **40–45s**；启动前自动缓存 `LauncherActivity` 并避开每分钟 `:32–:59` 窗口，彻底避开整点 `TIME_TICK` 10s ANR；开机撤屏置于 `am start` 之后，不闪现 VeraHome 桌面。
  - 默认 `HIDE_STATUSBAR=1` 隐藏顶部时间/电量悬浮条，`TZ_OVERRIDE=Asia/Shanghai` 同步写入 `build.prop` 与 `/data/property`（首启即校准东八区时间）；顶部边缘下滑呼出 **VeraHome 原生中文悬浮控制面板**（含前光滑条、整屏全刷、极速/清晰模式、反色、Wi-Fi、回书架，支持 0.4s 兜底快速唤起）。
  - 墨水屏手感：`KFB_HOLD=0`、`KFB_SETTLE=18`、`KFB_DITHER=0`（规避 KPW4 PxP 竖条纹）、`KFB_HZ=15`、`KFB_Y8=1`、触摸瞬间拉满 996 MHz 持续 `420ms`（`G_WINDOW=0` 零延迟直通）。
- **微信读书 2.1.2 专属瘦身与零冷却 `profman` 智能热点编译**：
  - 自动禁用 13 个后台组件（含极易在 512 MB 触发 ANR 的 `:seg` 分词子进程 `SegmentService` 及推送/热更服务）。
  - `xlog / tlog / bugly / beacon / mars / code_cache` 挂载 `tmpfs` 零落盘；屏蔽 RDelivery/RConfig 热更域名；自动只读映射 Kindle 自带字体到 `/storage/emulated/0/KindleFonts`。
  - 拦截 Android 后台 `BackgroundDexOptService` 写坏 `base.odex`；首次启动自动离线预校验（`interpret-only`），积累热点后自动升级为 `speed-profile` 机器码（带硬链接原子回滚保护）；此后采用**零冷却双层守门策略**（`AOT_BOOT_DELTA_KB=4`）：净新增热点不足 4 KB 时 0ms 跳过，超过 4 KB 时调用不带 `-f` 的 `cmd package compile -m speed-profile`，交由 Android 原生 `profman` 做精确方法去重（无实质新增 0.2s 跳过，彻底杜绝无效编译与闪存磨损）。
- **续航与双模式安全进出**：
  - 默认 **`KINDLE_UI=stop`**（已实机完整验证，推荐跑微信读书 `2.1.2`）：停掉 Amazon `cvm` 框架多释放 **80–110 MB** 真实物理内存；退出时通过 `lipc-probe` 稳妥拉回 `KPPMainApp`（约 8–10 秒）并完成 USB 挂载自检。
  - 可选 **`KINDLE_UI=freeze`**（适合轻量版 `1.9.7`，理论兼容、尚未在实机深度验证）：保留 Kindle 框架，~1 秒冻结/解冻秒切书架；需手动在 `user.conf` 中设置 `KINDLE_UI=freeze` 开启。
  - 休眠与唤醒：合盖/按电源键自动显示当前在读书封并冻结省电，**开盖 3 秒分步解冻（`android_thaw_staged`）秒回阅读页**（短时暂停看书建议直接合盖休眠，无需退回 Kindle）；连续息屏 8 小时自动彻底退出省电。
- **书架零 SSH 体验**：内置**无边框微信读书官方黑白图标**（300×450 纸白书封）的书架脚本，无需电脑或 SSH 即可安装、启动与导出诊断日志。

---

## 二、上游仓库与文件归属（哪些上传 / 哪些仅留本地）

### 1. 上游致谢与跟踪关系

本项目自有脚本与配置完全从零编写，以 **GPL-3.0-or-later** 开源；容器底层架构、预编译原生引擎、4.1.15 内核模块与 Micro-AOSP 7.1.1 rootfs 均来自以下两个上游开源项目：

| 上游项目 | 仓库地址 | 复用的本地资产 |
|---|---|---|
| **VeraDroid Mini** | https://github.com/xyc0677/veradroid-mini | 15 个 KPW4 ARM 原生二进制（`veradroid-epd`、`veradroid-input`、`vdminipanel`、`vdmemd`、`vdkaf`、`vdloopdio`、`vdlmk`、`vdnocap`、`vdshutwatch`、`pivot_init`、`fbink`、`hwcomposer.kindle.so`、`libvdshim.so`、`netd-hostnet`）+ KPW4 4.1.15 `binder.ko` / `uinput.ko` / `zram.ko` |
| **VeraDroid (Legacy)** | https://github.com/xyc0677/veradroid | Micro-AOSP 7.1.1 Cortex-A9 512MB rootfs（`kpw4-rootfs.tar.gz`，含 `ro.vd.oec=2` 与 `VeraIME`） |

本地可通过 `sh tools/check-upstream.sh` 检查两个上游仓库针对 KPW4 的增量变更。

### 2. 文件分类：哪些上传到 GitHub，哪些必须留在本地

本 GitHub 仓库坚持**纯源码上云（总计仅 ~380 KB）**，不夹带任何大体积镜像、第三方预编译二进制、闭源商业 APK 或个人数据：

| 路径 / 文件 | 是否上传 GitHub | 说明与本地存放方式 |
|---|:---:|---|
| `config/zdroid.conf` | **上传** | KPW4 单一核心默认配置 |
| `runtime/`（含 `lib/*.sh`） | **上传** | 全部自研 KPW4 运行时、启动/停止/手势/AOT/包装脚本 |
| `entries/ZDroid-*.sh` | **上传** | Kindle 书架启动脚本（内嵌 300×450 墨水屏书封） |
| `installer/install-kpw4.sh` | **上传** | 纯离线安装脚本 |
| `tools/*.sh` | **上传** | 资产提取校验、USB/SSH 热部署、诊断采样、上游检查工具 |
| `assets/MANIFEST.txt` | **上传** | 全部本地二进制/驱动/镜像的版本来源与 SHA-256 校验清单 |
| `README.md` / `LICENSE` / `.gitignore` | **上传** | 文档、GPL-3.0 协议与忽略规则 |
| `assets/bin/*`（~8.1 MB） | **不上传（留本地）** | 上游预编译 ARM 二进制，已 `.gitignore`；用 `prepare-assets.sh` 提取 |
| `assets/kmod/*`（~440 KB） | **不上传（留本地）** | 上游预编译 4.1.15 `.ko` 内核模块，已 `.gitignore`；用 `prepare-assets.sh` 提取 |
| `assets/rootfs/kpw4-rootfs.tar.gz`（~124 MB） | **不上传（留本地）** | 超出 GitHub 100 MB 单文件限制的上游 AOSP rootfs，已 `.gitignore`；用 `prepare-assets.sh` 提取 |
| `weread_2.1.2*.apk` / `weread_1.9.7.apk`（37–122 MB） | **不上传（留本地）** | 闭源商业软件（微信读书墨水屏版），请仅放本地目录或直接拷入 Kindle 的 `zdroid-apks/` |
| `zdroid-kpw4-sys.img`（1.5 GB） | **不上传（留本地/Kindle）** | 运行时 ext4 镜像，含个人登录态、已下载书籍与字体 |
| `user.conf` / `logs/` / `diag-*.txt` | **不上传（留本地/Kindle）** | 个人覆盖配置与本机运行日志 |

---

## 三、完整安装流程（零 SSH，纯离线）

### 前置条件与实机验证范围
1. 一台已越狱的 **Kindle Paperwhite 4**（内核 `4.1.15-lab126`，驱动已包含固件 `5.15.1` / `5.16.10.0.1` / `5.17.1.0.3` / `5.18.1`）。
   - **已实机完整验证环境**：KPW4 固件 `5.18.1` + 微信读书墨水屏版 **`2.1.2`** + 默认 `KINDLE_UI=stop`。其他固件及 `1.9.7` / `freeze` 模式为代码兼容，暂未做全流程实机深测。
2. Kindle 已安装可从书架直接运行 `documents/*.sh` 的脚本启动器（如 WinterBreak / `sh_integration_launcher`，即书架里能运行 `KOReader.sh` / `kTerm.sh` 的环境）。
3. Kindle 可用存储空间 >= **2.0 GB**（镜像默认 1.5 GB + 安装期临时源包 134 MB）。

### 第 1 步：克隆本仓库并准备本地 KPW4 底座资产（二选一）

```sh
git clone https://github.com/iamzhangjinpeng/zdroid-kpw4.git
cd zdroid-kpw4
```

#### 方式 A（推荐，直接从本仓库 Release 一步到位，无需再去上游下载提取）
前往本仓库的 **[Releases (`v1.0.0`)](https://github.com/iamzhangjinpeng/zdroid-kpw4/releases/tag/v1.0.0)** 下载 `zdroid-kpw4-assets-offline.tar.gz`（约 127 MB，纯开源 KPW4 底座，不含闭源微信读书 APK），解压到仓库根目录并校验：

```sh
tar -xzf /path/to/zdroid-kpw4-assets-offline.tar.gz -C .
sh tools/prepare-assets.sh --verify
```

#### 方式 B（从上游原始发布包自行提取）
如果不使用本仓库的离线底座包，也可以自行下载以下两个上游开源发布包，然后运行 `prepare-assets.sh` 自动提取与校验：
1. `veradroid-mini-legacy-0.1.0.tar.gz`（[veradroid-mini Releases](https://github.com/xyc0677/veradroid-mini/releases)）
2. `VeraDroid-Offline-Legacy.zip`（或其中的 `veradroid-legacy-0.9.5.tar.gz`，[veradroid Releases](https://github.com/xyc0677/veradroid/releases)）

```sh
sh tools/prepare-assets.sh \
    --mini   /path/to/veradroid-mini-legacy-0.1.0.tar.gz \
    --legacy /path/to/VeraDroid-Offline-Legacy.zip
```

### 第 2 步：自行准备微信读书墨水屏版 APK（切勿提交到 Git）

请自行从官方渠道下载 **微信读书墨水屏版 `2.1.2` APK**（已实机验证；如需尝试轻量版 `1.9.7`，请同样自行下载并注意尚未实机深测），保存在电脑本地目录备用。

### 第 3 步：USB 拷贝离线安装包与微信读书 APK 到 Kindle

将 Kindle 通过 USB 连上电脑（macOS 通常挂载在 `/Volumes/Kindle`）：

```sh
# 1. 把运行时脚本、本地 assets/ 与书架安装入口写入 Kindle
sh tools/deploy-kpw4.sh --stage-usb /Volumes/Kindle

# 2. 把微信读书 APK 放入 Kindle 根目录的 zdroid-apks/
cp ~/Downloads/vera/weread_2.1.2*.apk /Volumes/Kindle/zdroid-apks/

# 3. 刷盘后安全弹出 USB
sync
```

### 第 4 步：在 Kindle 书架一键离线安装（无需 SSH）

1. 安全弹出 USB，回到 Kindle 书架。
2. 点击 **`ZDroid Install`**（屏幕会通过 FBInk 实时显示中文安装进度，创建 1.5 GB ext4 镜像并解压 rootfs，全程防休眠，约 **3–6 分钟**）。
   *(如习惯 SSH，也可执行 `sh /mnt/us/zdroid-kpw4-src/installer/install-kpw4.sh`。)*
3. 看到“安装完成”提示后返回书架。

### 第 5 步：首次启动微信读书与自动热点编译

1. 在书架点击带微信读书图标的 **`ZDroid WeRead`**。
2. **首次启动（约 3–5 分钟）** 会自动完成以下工作，无需人工干预：
   - 自动安装 `zdroid-apks/` 中的微信读书 APK 并清理安装包；
   - 自动禁用 13 个无用后台组件（含 `:seg` 分词子进程）；
   - 自动执行一次离线 `interpret-only` 预校验，消除 2.1.2 首次冷启动 ANR；
   - 自动拉起微信读书主界面。
3. 正常登录微信读书，打开一本书翻看 20–30 页，让 ART 记录阅读热点（`primary.prof`）。
4. 下次再次启动 `ZDroid WeRead` 时，系统会自动离线升级为 **`speed-profile` 机器码**（约 2–3 分钟）；此后若又用了新功能且净新增热点 >= `4 KB`（`AOT_BOOT_DELTA_KB`），会自动调用不带 `-f` 的 `profman` 做精确方法去重（无实质新增 0.2 秒跳过，零无效编译）。

### 第 6 步：安装完成后清理临时文件（推荐，腾出 ~134 MB）

确认微信读书运行正常后，退回 Kindle 书架接上 USB，可安全删除以下仅在安装时使用的临时文件：

```sh
# 释放 134 MB 离线安装源包（电脑本地仓库已有完整备份）
rm -rf /Volumes/Kindle/zdroid-kpw4-src
rm -f  /Volumes/Kindle/documents/ZDroid-Install.sh

# 可选：在 KINDLE_UI=stop 模式下，书架只需保留 ZDroid-WeRead.sh 和 ZDroid-Diag.sh
rm -f  /Volumes/Kindle/documents/ZDroid-Stop.sh /Volumes/Kindle/documents/ZDroid-AOT.sh
sync
```

---

## 四、日常使用、手势与热更新

### 手势速查（0ms 单指翻页直通）
- **顶部最上沿下滑**：呼出中文悬浮控制面板（前光滑条、整屏全刷、极速/清晰模式、夜间反色、Wi-Fi、返回 Kindle）。
- **右上角长按 2 秒**：手动整屏全刷清残影（默认每翻 10 页自动全刷）。
- **左下角长按 2 秒**：返回 Kindle 书架（`KINDLE_UI=stop` 下自动干净停机并卸载镜像，退回即可插 USB；`KINDLE_UI=freeze` 下 ~1 秒秒回书架）。
- **右下角长按 2 秒**：彻底关闭容器并释放全部内存与挂载。
- **合盖 / 按电源键**：自动显示当前在读书封并冻结省电，开盖分步解冻防 ANR；连续息屏 8 小时自动彻底关机。

### 个人配置覆盖（升级不丢失）
默认配置位于 `config/zdroid.conf`。如需自定义（如切换 `KINDLE_UI=freeze`、修改时区 `TZ_OVERRIDE`、调整 `AOT_BOOT_DELTA_KB` / `KFB_CONTRAST` / `KFB_FLASH`、或开启 `WIFI_IDLE_OFF_MIN=10` 离线自动断 Wi-Fi），可在系统盘 `/mnt/base-us/system/zdroid-kpw4/user.conf` 中写入对应项，热更新脚本时不会被覆盖。

### 日常热更新与故障诊断
修改本地代码或配置后，一条命令校验全部脚本语法并热同步到 Kindle（保留账号、书籍、字体与 AOT 缓存）：

```sh
# USB 热更新（自动 sh -n 校验 + 备份）
sh tools/deploy-kpw4.sh --usb /Volumes/Kindle && sync

# Wi-Fi SSH 热更新 / 回滚
sh tools/deploy-kpw4.sh --ssh root@192.168.x.x
sh tools/deploy-kpw4.sh --rollback-ssh root@192.168.x.x
```

若遇到异常卡顿或崩溃，可在 Kindle 书架点击 **`ZDroid Diag`**，接 USB 后在 `zdroid-kpw4/logs/` 查看最新 `diag-*.txt`（完整包含内存/swap、CPU、`zdroid.log`、`epd/input/minipanel` 日志及 Android `dropbox` ANR 现场）。

---

## 五、目录结构

```text
zdroid-kpw4/
├── config/zdroid.conf          # 单一核心配置（内存/去重/显示/手势/续航）
├── runtime/
│   ├── zdroid-start.sh         # 主启动入口（冷启动 / 冻结秒恢复 / --in-chroot / --exit）
│   ├── zdroid-stop.sh          # 彻底关闭、解冻清理、卸载镜像与 USB 健康自检
│   ├── zdroid-action.sh        # 手势分派与兜底退出
│   ├── zdroid-aot.sh           # OAT 状态查询与原子保护的 compile / smart(profman 无-f) / speed / auto 编译器
│   ├── dex2oat-wrap.sh         # 容器内拦截后台 dex2oat 与动态插件编译
│   ├── cmd-wrap.sh             # 容器内阻止应用自触发强制重编
│   └── lib/
│       ├── core.sh             # 常量、日志、锁、ext4 loop 挂载/e2fsck、容器进程识别
│       ├── kpw4_tune.sh        # 4.1.15 kmod、zram 256M、128/64KB 预读、/dev/loop/0 3s 去重、时区与 build.prop
│       ├── kindle_ui.sh        # Kindle UI 接管（stop+vdkaf / freeze）、KPPMainApp 恢复、防遥测暴毙
│       ├── container.sh        # unshare -m + pivot_init + HWC/Y8/vdshim/vdnocap/alarmfix + 触摸前端
│       ├── weread.sh           # 微信读书自动安装、组件瘦身、tmpfs、hosts、:32-:59 避让与 profman 增量 AOT
│       ├── sleep.sh            # KPW4 休眠屏保（微信读书书封）、唤醒分步解冻、8h 自动停机
│       └── daemon.sh           # 60s 低频看门狗、vdmemd/dedup 自愈、Wi-Fi 省电、中文悬浮面板监听
├── entries/                    # Kindle 书架入口脚本（内嵌无边框官方微信读书黑白书封）
├── installer/install-kpw4.sh   # 零 SSH 纯离线安装脚本
├── tools/
│   ├── prepare-assets.sh       # 从上游离线包提取本地 KPW4 assets/ 并做 SHA-256 校验
│   ├── deploy-kpw4.sh          # 语法检查 + USB 离线部署 / USB & SSH 热更新
│   ├── diag-kpw4.sh            # 一键全维度诊断日志导出
│   └── check-upstream.sh       # 上游双仓库 KPW4 增量更新检查
└── assets/
    ├── MANIFEST.txt            # 全部本地资产来源与 SHA-256 校验清单（入 Git）
    ├── bin/                    # [本地忽略] 15 个 KPW4 ARM 原生二进制
    ├── kmod/                   # [本地忽略] KPW4 4.1.15 binder/uinput/zram 内核模块
    └── rootfs/                 # [本地忽略] kpw4-rootfs.tar.gz (124 MB)
```

---

## 六、开源许可

本项目自有代码采用 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 许可发布，详见 [LICENSE](LICENSE)。
底层架构与预编译引擎致谢上游 [VeraDroid](https://github.com/xyc0677/veradroid)、[VeraDroid Mini](https://github.com/xyc0677/veradroid-mini)、FBInk 与 AOSP 项目；微信读书 APK 版权归腾讯公司所有，请自行通过官方渠道获取，切勿上传至公开仓库。
