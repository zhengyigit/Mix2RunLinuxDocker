# MIX2 Run Linux Docker

> 在小米 MIX2（chiron / 骁龙 835）上获得**原生性能**的 Linux + Docker + SSH 环境，并用一个极简 Android APK 完成一键部署与状态监控。

本项目不包含任何 Appine/DBT 翻译层 —— Docker 容器直接跑在自编译内核上，是真正的原生 arm64 容器。

---

## 一、这是解决什么问题的

MIX2 官方系统内核（4.4 / 4.19）缺少运行 Docker 所需的 namespace、cgroup、overlayfs 等能力，第三方方案（Appine、Termux proot）又都是翻译执行或用户态模拟，性能损耗明显。

本项目走的是**原生路线**：

1. 刷入官方同源的 LineageOS 22.2 固件；
2. 用官方同源内核源码，补齐 Docker/Linux 所需内核选项，重新编译；
3. 基于 Magisk 修补后的 boot 替换 kernel 段，保留 root ramdisk，得到「新内核 + root」的 boot 镜像；
4. 在 root 的 Debian 13 chroot 里跑原生 `dockerd` / `containerd` / `sshd`；
5. 用一个极简 APK 把整套流程固化为一键部署 + 事件驱动监控。

结果：Docker 容器原生运行、SSH 2222 可登录、开机自启、App 退出后服务继续存活。

---

## 二、设备与固件

| 项目 | 内容 |
| --- | --- |
| 设备 | 小米 MIX2（代号 chiron，骁龙 835，8 核，6GB/256GB） |
| 系统 | LineageOS 22.2（官方同源，`lineage-22.2-20250807.zip`） |
| 内核 | 4.4 分支，基于官方同源 LineageOS 内核源码重编译 |
| root | Magisk v31.1 |
| 发行版 | Debian 13 trixie arm64（清华 LXC images 裸 rootfs） |
| Docker | 26.1.5（apt 安装） |
| SSH | openssh-server，端口 2222，root 登录 |

> 固件 zip 与配套内核镜像体积较大（约 1GB + 16MB），不适合放在 Git 仓库，已单独放在 `D:/Mix2RunLinuxDocker/` 文件夹，见本文第六节。

---

## 三、内核补开了哪些能力

在官方同源 defconfig 基础上补开（详见 `kernel/chiron_lxc_full_defconfig` 与 `kernel/workflow_lineage_fullcfg.yml`）：

- **namespace**：`CONFIG_NAMESPACES`、`PID_NS`、`IPC_NS`、`USER_NS`、`NET_NS`、`UTS_NS`、`MNT_NS`
- **cgroup v1**：`CGROUP_DEVICE`、`MEMCG`、`CGROUP_FREEZER`、`CGROUP_PIDS`、`CPUACCT`、`BLKIO`、`NET_CLS`、`NET_PRIO`
- **网络**：`VETH`、`BRIDGE`、`NETFILTER`、`NF_NAT`、`CONNTRACK`
- **文件系统**：`OVERLAY_FS`、`BTRFS_FS`、`FUSE_FS`、`EXT4_FS`、`F2FS_FS`
- **安全/权限**：`SECCOMP`、`SECCOMP_FILTER`，关闭 `ANDROID_PARANOID_NETWORK`
- **补齐 Linux 常用能力**：`CONFIG_SYSVIPC`、`CONFIG_DEVTMPFS`、`CONFIG_FANOTIFY`、`CONFIG_MEMCG_SWAP`、`CONFIG_MEMCG_SWAP_ENABLED`、`CONFIG_DOCKER`

boot 镜像构造方式（`kernel/build_boot_fullcfg_root.py`）：以 `magisk_patched_boot.img` 为基底，仅替换 kernel 段（gzip(raw Image) + DTB），**保留 Magisk 的 ramdisk**，因此新内核自带 root。

---

## 四、4.4 内核跑 Docker 的关键兼容处理

4.4 内核有几个会导致容器启动崩溃/panic 的 BUG，通过 runc wrapper（`app/src/main/assets/scripts/install-runc-wrapper.sh`，Python3）绕过：

- **IPC namespace BUG**：`copy_ipcs` / `mq_init_ns` / `sget_userns` panic → 从容器 config 移除 `ipc` namespace；
- **pivot_root 失败** → 注入 `--no-pivot`；
- **mqueue 挂载** → 改为 tmpfs；
- storage driver 用 `vfs`；`daemon.json` 开启 iptables + bridge=docker0，并配国内 registry 镜像源。

> network namespace：早期判断 `copy_net_ns` 会卡死而移除，实测证明 4.4 内核的 netns + veth + bridge 完全可用。现版本**保留 network namespace**，容器可用独立网络栈和端口映射。仅当存在 `/root/runc-drop-netns` 开关文件时才移除（回退到继承宿主网络的旧行为）。

wrapper 最后 `execv` 到备份的真 runc（`/usr/sbin/runc.real`）。

### Bridge 与 iptables 兼容（关键）

- Debian 的 `iptables 1.8.11` 与本 4.4 Android 内核 ABI 不兼容：可读表、可写 nat，但**写 filter 表报 `No chain/target/match by that name`**，dockerd 建 `DOCKER` 链失败。Android 系统自带 `iptables 1.8.10` 可正常写 filter 表。
- 解决：`deploy.sh [5.5]` 在 Debian `/usr/local/sbin/` 装 6 个 wrapper（`iptables` / `*-save` / `*-restore` / ip6tables 系列），内容 `exec nsenter -t 1 -m -- /system/bin/<cmd> "$@"`，跳出 chroot 调用 Android 的 iptables。Docker 通过 PATH 命中 wrapper。
- 实测 `docker0`(172.17.0.1/16)、MASQUERADE、DOCKER FORWARD 链齐备，`-p` 端口映射可用。

## 四·五、服务器面板：Portainer CE（可选）

在 bridge 就绪后，可一键安装 Docker 可视化面板 Portainer CE（ARM64 用 `portainer/portainer-ce:latest`，约 41MB、空闲内存 ~18MB、单容器 + 内嵌 BoltDB，无外部数据库依赖）：

- 浏览器访问 `http://手机IP:9000`（host 网络，避开 Android 占用的 80/443）。
- 账号 `admin` / 密码 `Admin@123456`（Portainer 强制密码复杂度，至少 8 位含大小写+数字+特殊字符）。
- **坑 1**：Portainer 极简镜像内没有 `/var/run` 目录，vfs 下 bind-mount socket 到 `/var/run/docker.sock` 会报 `make parent dir ... no such file or directory`。解决：socket 挂到根目录 `/docker.sock`，并加 `-e DOCKER_HOST=unix:///docker.sock`。
- **坑 2**：`/data` 用普通 ext bind mount 时，容器内写 BoltDB 报 `required key not available`(ENOKEY)。解决：`/data` 挂 tmpfs（`/var/lib/portainer-data`），配置备份在 chroot 内 `/root/portainer-backup/`（data 分区持久化）。
- 首次启动日志打印 setup token，用它 `POST /api/users/admin/init`（`X-Setup-Token` 头）建管理员；本地 endpoint 用 multipart `POST /api/endpoints`（`Name=local` + `EndpointCreationType=1` + `URL=unix:///docker.sock`）添加。
- 开机自启脚本 `98b-portainer.sh`（`service.d`）：等 docker socket → 挂 tmpfs → 从备份恢复配置 → 起容器；`sh 98b-portainer.sh save` 手动保存配置。
- 已放弃 Cosmos Cloud：其 MongoDB 容器在本机 4.4 内核 + FBE 下反复 ENOKEY，setup 向导卡在数据库创建阶段，维护成本高；Portainer 单容器无数据库依赖更稳。

---

## 五、一键部署 APK（v3.2）

包名 `com.trierarch.deploy`，桌面名称「Docker」。设计原则：**极小体积**（约 100KB），只内置脚本，不内置任何大文件。

- rootfs 从清华 LXC images 在线下载（`rootfs.tar.xz`），Java 层用纯 Java XZ 库解压；
- Docker / SSH / ca-certificates / python3 从清华 Debian apt 源安装；
- 下载用系统 `curl`（避免 `HttpURLConnection` 403）；
- 所有 su 命令统一 `nsenter -t 1 -m -- sh`，解决 App 与 adb 的 mount namespace 隔离。

### 两个模块

- **部署模块**：一个「开始部署」按钮 + 日志框（固定高度、内部滚动、自动滚到底部）。点击前做 root 权限判断，无 root 提示先授权。
- **监控模块**（部署完成后自动切换）：显示 `User / Linux / Docker / SSH` 四行状态，单一按钮「启动/关闭 Linux」（关闭需确认），「修改主机密码」。

### 纯事件驱动监控（禁止轮询）

`linux-supervise.sh` 把 dockerd 作为直接子进程启动，用阻塞 `wait()` 等待其退出；dockerd 被外界杀死/崩溃时写状态文件 `/data/local/tmp/linux-status`。App 用 `FileObserver` 监听该文件，事件到达才更新 UI，零轮询。

### 密码模型

主机 root 密码是**唯一密码源**；SSH 没有独立密码，sshd 用系统 shadow 认证，自动同步主机密码。修改密码即改主机密码。默认密码 `123456`，只在 `ssh-passwd.sh` 一处定义。

### 部署流程（10 步）

0. 前置检查（root、内核选项）→ 1. 解压 rootfs → 2. 基础挂载 → 2.5 **修复 DNS** → 3. apt 源+证书 → 4. 安装 docker.io/openssh-server/python3 → 5. 配置 Docker → 6. runc 兼容补丁 → 7. 配置 SSH 2222 → 8. ServerBox 兼容层 + 开机自启 → 9. 网络认证/无线ADB/8核 → 10. 启动并验证。

---

## 六、D 盘配套文件

`D:/Mix2RunLinuxDocker/` 存放大体积二进制（不进 Git）：

| 文件 | 说明 |
| --- | --- |
| `lineage-22.2-20250807.zip` | 22.2 原固件（约 1GB） |
| `boot22_fullcfg_root.img` | **最终刷入的改动内核**（新内核 + Magisk root ramdisk，约 16MB） |
| `magisk_patched_boot.img` | Magisk 修补的原始 boot（构造基底） |
| `official22_boot/boot.img` | 22.2 官方原始 boot |
| `official22_boot/recovery.img` | 22.2 配套 recovery |
| `README-固件与内核.txt` | 刷入顺序与注意事项 |

刷机顺序要点：先刷**对应版本 recovery** → sideload 22.2 原固件（不要清分区）→ 系统启动后用 Magisk 修补 boot → 刷入 `boot22_fullcfg_root.img`。

---

## 七、踩过的坑（重要）

1. **源码必须匹配 ROM 版本**：不能用 lineage-22.2 内核配 23.2 ROM；22.2 对应 lineage 22 分支。
2. **刷机别清分区**：否则反复 bootloop；正确做法是先 sideload 官方 ROM 启动后再刷修补内核。
3. **DNS 坏链接**：裸 Debian rootfs 的 `/etc/resolv.conf` 指向 `/run/systemd/resolve/stub-resolv.conf`（chroot 内无 systemd-resolved），导致 apt 解析失败、装不上 docker.io。deploy.sh 的 `[2.5/10]` 步骤每次强制写入公共 DNS 修复。
4. **App 重装后 Magisk 授权丢失**：需重新写 `policies` 表（注意该表只有 uid/policy/until/logging/notification，没有 package_name 列）。**不要手动 kill magiskd**，否则 su 全挂且难以恢复。
5. **App 内 su 与 adb su 处于不同 mount namespace**：所有命令统一走 `nsenter -t 1 -m`。
6. **关闭 Linux 时挂载残留**：需要先等待进程退出，再做多轮 umount + lazy umount 兜底。
7. **证书问题**：裸 rootfs 无 ca-certificates，先用 HTTP 源装证书再切 HTTPS。
8. **网络认证**：国内 MIUI 探测服务器改为 `connect.rom.miui.com`，并补全 `captive_portal_http_url/https_url/fallback_url`，WiFi 状态才变为 VALIDATED。

---

## 八、目录结构

```
.
├── app/                                  # Android 部署器 App 源码（v3.2）
│   ├── build.gradle / settings.gradle / gradle.properties
│   └── src/main/
│       ├── AndroidManifest.xml
│       ├── java/com/trierarch/deploy/MainActivity.java
│       ├── res/                          # 布局、drawable、Docker 图标、values
│       └── assets/scripts/               # 11 个部署/运维脚本
│           ├── deploy.sh                 # 核心一键部署（10 步）
│           ├── start-linux.sh / stop-linux.sh / linux-supervise.sh
│           ├── start-docker.sh / ssh-passwd.sh
│           ├── 98-linux-services.sh / 99-wifi-adb.sh
│           ├── systemctl-compat.sh / install-runc-wrapper.sh / daemon.json
├── kernel/                               # 内核编译配置与 boot 构造脚本
│   ├── workflow_lineage_fullcfg.yml      # GitHub Actions 编译 workflow
│   ├── workflow_clang383902b_fullcfg3.yml
│   ├── chiron_lxc_full_defconfig         # 补齐 Docker 能力的 defconfig
│   ├── config.env.*                       # 编译环境变量
│   ├── build_boot_fullcfg_root.py        # 替换 kernel 段、保留 root ramdisk
│   ├── build_boot_official22_v2.py
│   ├── download_fullcfg.py / analyze_*.py
├── docs/                                 # 中文文档
│   ├── 路线2-LXC内核编译操作清单.md
│   └── 刷机前状态快照与恢复清单.md
└── README.md                             # 本文件
```

---

## 九、构建 App

用 Android Studio / Gradle 8.9 + AGP 8.5.2 + compileSdk 35，依赖 `app/libs/xz-1.9.jar`（纯 Java XZ 解码库，未包含在仓库中，请自行下载 `org.tukaani:xz:1.9` 放入 `app/libs/`）。

```bash
gradle assembleRelease --offline
```

产物在 `app/build/outputs/apk/release/app-release.apk`。

---

## 十、免责声明

本项目为个人在自有设备上折腾的记录与工具分享，固件、内核、发行版版权归各自上游所有。刷机有风险，操作前请自行备份数据。
