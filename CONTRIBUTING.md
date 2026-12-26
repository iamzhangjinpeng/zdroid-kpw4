# 开发与提交规范（Contributing Guide）

本仓库 `main` 分支已启用 **GitHub Rulesets** 保护，**禁止任何人直接推送（push / force-push）或删除 `main`**。所有代码与文档变更均需通过功能分支提交 **Pull Request（PR）**，经审核人（`@iamzhangjinpeng`）审核通过后合并。

---

## 一、日常开发与提交流程

### 1. 基于最新 `main` 拉取新分支
```sh
git checkout main
git pull origin main
git checkout -b <type>/<short-desc>
```

推荐分支命名：
- `feat/<topic>`：新功能或体验增强（如 `feat/fblock-wifi-heal`）
- `fix/<topic>`：缺陷修复（如 `fix/exit-white-screen`）
- `perf/<topic>`：性能、功耗或内存调优（如 `perf/upstream-0.4.123-optimizations`）
- `docs/<topic>`：文档更新（如 `docs/contributing-guide`）
- `chore/<topic>`：构建、脚本、配置维护

### 2. 开发与本地校验
提交前请务必执行全量 POSIX Shell 语法检查：
```sh
sh tools/deploy-kpw4.sh --check
```
- 所有运行时脚本须严格保持 **POSIX `sh` / BusyBox `ash`** 兼容（避免 bash 专有语法如数组、`[[ ]]`、`local` 等）。
- 修改了 `display/epd.c` 时，需用 `tools/cross/build-epd-kpw4.sh` 重新编译 `prebuilt/kpw4/veradroid-epd`。
- 修改了 `apps/zdroid-home/` 时，需用 `tools/build-zdroid-home.sh` 重新编译 `runtime/ZDroidHome.apk`。

### 3. 上机自测（推荐）
将改动的分支直接热更新到 KPW4 真机验证（不重装系统盘，自动备份到 `backup.prev`）：
```sh
# USB 模式（macOS 默认挂载在 /Volumes/Kindle）
sh tools/deploy-kpw4.sh --usb /Volumes/Kindle && sync

# 或 Wi-Fi SSH 模式
sh tools/deploy-kpw4.sh --ssh root@<kindle_ip>
```
实测重点关注：启动耗时、翻页与残影、休眠/唤醒与 Wi-Fi 恢复、退出返回 Kindle 书架是否无白屏，必要时点击书架 `ZDroid Diag` 核对日志。

### 4. 提交 Commit
建议使用 Conventional Commits 风格，标题简明描述改动内容与原因：
```sh
git add <changed-files>
git commit -m "fix(sleep): guard WeRead cover extraction timeout"
```
常用前缀：`feat`、`fix`、`perf`、`docs`、`refactor`、`chore`、`release`。

### 5. 推送分支并创建 Pull Request
```sh
git push -u origin <branch-name>
```
然后在 GitHub 上创建指向 `main` 的 Pull Request（或使用 `gh pr create --base main`），PR 描述中请说明：
- 改动背景与解决的问题；
- 主要修改文件与影响范围；
- 校验结果（`sh tools/deploy-kpw4.sh --check` 及真机实测情况）。

---

## 二、审核与合并规则（Ruleset）

- **默认审核人**：由 `.github/CODEOWNERS` 指定为 `@iamzhangjinpeng`。
- **审批要求**：外部或协作者 PR 需至少 1 个 Approve 且经过 Code Owner 审核通过；若审核后分支有新推送，旧审批会自动作废需重新审核。
- **仓库管理员自提 PR**：同样无法直接 `git push origin main`，需走分支 + PR 流程，在 GitHub PR 页面确认无误后执行合并。

---

## 三、禁止提交到 Git 仓库的文件

- 闭源商业软件（如微信读书 `.apk`）；
- 上游大体积离线底座包与提取资产（`assets/bin/`、`assets/kmod/`、`assets/rootfs/`，仅提交 `assets/MANIFEST.txt`）；
- 本机调试日志、临时备份、macOS 隐藏文件（`logs/`、`backup.prev/`、`out/`、`.DS_Store`、`._*`）。
