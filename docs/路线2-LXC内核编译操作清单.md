# MIX2(chiron) 路线2 定稿：GitHub Actions 编译 LXC/Docker 内核

目标：原生性能 + 标准 Docker（不再走 Appine 的 DBT 翻译）。
决策：方案 A —— 回退到 4.4 内核 ROM + 刷入同源的 4.4 LXC 内核。

## 全站排查结论：没有现成 ROM 开箱支持 Docker
已把 down.warbler.cc 的 XiaoMi-Mix-2 全部类原生 ROM 逐个提取内核 .config 检查（用 IKCONFIG，非猜测）：
- LineageOS 20/21/22/23、crDroid、PixelExperience 14、ArrowOS、MikuUI、AOSP-dev、Xdroid、Exthmui、KaleidoscopeOS —— 全是 4.4.302 内核，**只开 NET_NS**（部分 UTS_NS/OVERLAY_FS），PID_NS/IPC_NS/USER_NS/CGROUP_DEVICE/MEMCG **全关**。
- KernelSU 目录的 lineage-20/21 是 AnyKernel3 卡刷包（Image.gz-dtb），内核 CONFIG_KSU=y 但 namespace 同样全关。
- 唯一例外 LineageOS/24.0-4.19（4.19.325）开了 MEMCG/OVERLAY/VETH，但仍缺 PID/USER/IPC namespace。
- 结论：全站无一款刷上就能直接跑标准 Docker。自编译/Action 补 namespace 是唯一路。Appine 用户态内核不受此限制。

## 为什么必须这样搭配（核实过的事实）

1. Action 的源码 `tomxi1997/android_kernel_xiaomi_msm8998` 所有分支都是 **4.4 内核**：
   - mkn-mr1=4.4.21, mko-mr1=4.4.78, mkp/mkq=4.4.189, mkq-mr1=4.4.247, mkr-mr1=4.4.302
   - 默认 `mkq-mr1` 是 chiron 的 `-perf` 4.4.247 内核，与你之前 22.2 ROM 的内核同源。
2. 当前机器是 **4.19 内核 ROM**（lineage-24.0-4.19），与 4.4 内核不匹配，直接刷会 vendor/驱动对不上，大概率起不来。
3. 所以必须先刷回 4.4 内核 ROM（22.2 / crDroid 16 等），内核与 ROM 同源才能正常开机。

## LXC 补丁会补上什么（已核实 lxc-docker-support-for-android 的 Kconfig）

从 Gentoo Docker 方案移植，`CONFIG_DOCKER=y` 会 select：
- Namespace: NAMESPACES / PID_NS / IPC_NS / USER_NS / NET_NS / UTS_NS
- Cgroup: CGROUPS / CGROUP_DEVICE / MEMCG / CGROUP_FREEZER / CPUSETS / CGROUP_PIDS / BLK_CGROUP
- 网络: VETH / BRIDGE / BRIDGE_NETFILTER / NF_NAT / IP_NF_TARGET_MASQUERADE / NETFILTER_XT_MATCH_*
- 其他: SECCOMP / OVERLAY_FS(源码已开) / FHANDLE / CHECKPOINT_RESTORE / POSIX_MQUEUE
- 另有 `runcpatch.sh` 修改 kernel/cgroup/cgroup.c，修复 cgroup v1 下 runc 的文件识别问题。
- workflow 会自动删除 `CONFIG_ANDROID_PARANOID_NETWORK`（Docker 必须关）。

这正好补上你实测缺的 pid/ipc/user namespace 和 devices cgroup。

## 操作步骤

### 第 1 步：fork 仓库
1. 打开 https://github.com/tomxi1997/LXC_KernelSU_Action
2. 点右上角 Star（README 说要点 Star 或 Action 才解锁 workflow 按钮）
3. 点 Fork 到自己的账号

### 第 2 步：确认 config.env（几乎不用改）
好消息：作者默认 config.env 已经为 chiron + LXC 配好了——源码是 chiron 4.4 同源内核、`ENABLE_LXC=true`。你 fork 后打开 `config.env` 确认这几项即可：
```
KERNEL_SOURCE=https://github.com/tomxi1997/android_kernel_xiaomi_msm8998
KERNEL_SOURCE_BRANCH=mkq-mr1
KERNEL_CONFIG=chiron_defconfig
ENABLE_LXC=true
KERNEL_IMAGE_NAME=Image        # 保持默认 Image 最稳妥
```
> 本目录的 `config.env.chiron-lxc` 是核对过的定稿版，可直接覆盖上传。
> 注意：我一度以为要把 `KERNEL_IMAGE_NAME` 改成 `Image.gz-dtb`，查证后确认那是错的——默认 `Image` 才稳妥。若刷入后不起机，再改 `Image.gz-dtb` 重编。

### 第 3 步：触发编译
1. 仓库页面点 Actions 标签
2. 左侧选 `Build Kernel on ubuntu 22.04`（build-kernel_ubuntu22.04.yml，clang 较新，适合 4.4 + Android 15）
3. 右侧点 Run workflow → 确认
4. 等待编译完成（约 20-60 分钟）
5. 在本次运行的 Artifacts 下载：`AnyKernel3-...-chiron-...`（卡刷包）

### 第 4 步：刷回 4.4 ROM（必须先做）
1. 下载 4.4 内核的 ROM（22.2 或 crDroid 16，见下方地址）
2. `adb reboot recovery`
3. Factory reset → Format data
4. `adb sideload <4.4 ROM zip>`
5. 开机确认 `uname -a` 为 4.4.x

### 第 5 步：刷 LXC 内核
1. 把 AnyKernel3 zip 推到手机：`adb push AnyKernel3.zip /sdcard/`
2. recovery → Apply update → 从 SD 卡选择 zip 刷入（或 TWRP/OrangeFox 卡刷）
3. 开机

### 第 6 步：刷前/刷后验证（关键，不再犯"刷完才发现不对"）
刷内核后、装 Docker 前，先验证 namespace 和 cgroup：
```
adb shell
ls /proc/self/ns/          # 必须看到 pid/ipc/user/net/mnt/uts 全部条目
cat /proc/self/cgroup      # 必须有 devices 子系统
grep devices /proc/cgroups # devices 行 enabled 必须为 1
```
全部通过再装 Docker（Termux: `pkg install docker` + `dockerd --iptables=false` 或直接在 guest 里跑）。

## 4.4 ROM 下载地址（需自己确认可用性）

- LineageOS 22.2 (Android 15, 4.4 内核) chiron：
  https://download.lineageos.org/devices/chiron/builds
- crDroid 16.0 chiron (4.4 内核，官方支持)：
  https://sourceforge.net/projects/crdroid/files/chiron/12.x/
  文件或 JSON：https://github.com/crdroidandroid/android_vendor_crDroidOTA/blob/16.0/chiron.json
- 当前 4.19 ROM 保留备用：trierarch/lineage-24.0-4.19-20261214.zip

## 风险与回退

- 刷 4.4 ROM 会 wipe /data，须按 `刷机前状态快照与恢复清单.md` 逐项恢复（root、无线 ADB、Appine、v2rayNG、8 核等）。
- 若 LXC 内核起不来：recovery 里重新刷一次原 4.4 ROM 的 boot，或重刷整包。
- 若 namespace 验证仍不全：检查编译日志里 CONFIG_DOCKER 是否真的生效（看 defconfig 是否被 LXC 补丁注入），必要时在 defconfig 手动补 `CONFIG_PID_NS=y` 等。
