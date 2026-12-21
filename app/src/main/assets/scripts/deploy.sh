#!/system/bin/sh
# ============================================================
# Trierarch Deploy — 一键部署核心脚本（root 下运行）
# 用法: sh deploy.sh <脚本目录> <rootfs包路径>
#   rootfs 包 = 裸 Debian 13 (tar 格式，由 App 从清华镜像源下载并解压 xz)
#   docker/ssh 从清华镜像站 apt 安装
# 配置固化（自己备用）: SSH 2222 / 密码 123456 / 8核 / 网络认证
# ============================================================
ASSETS="$1"
ROOTFS="$2"
[ -z "$ASSETS" ] && ASSETS="/data/local/tmp/trierarch-deploy/scripts"
R=/data/local/linux/debian
LOG=/data/local/tmp/trierarch-deploy/deploy.log
E="/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root"
mkdir -p "$(dirname "$LOG")"
echo "===== Trierarch Deploy $(date) =====" > "$LOG"
log() { echo "$*" | tee -a "$LOG"; }

# ---------- [0] 前置检查 ----------
log "[0/10] 前置检查"
[ "$(id -u)" = "0" ] || { log "ERROR: 无 root 权限"; exit 1; }
[ -s "$ROOTFS" ] || { log "ERROR: rootfs 包不存在: $ROOTFS"; exit 1; }
K=$(zcat /proc/config.gz 2>/dev/null)
for c in CONFIG_NAMESPACES CONFIG_OVERLAY_FS CONFIG_SYSVIPC CONFIG_DEVTMPFS; do
  echo "$K" | grep -q "^$c=y" && log "  $c=y OK" || log "  WARN $c 未开启"
done

FRESH=0
if [ ! -x "$R/usr/bin/bash" ]; then FRESH=1; fi

# ---------- [1] 解压 rootfs ----------
log "[1/10] ${FRESH:+首次部署：}解压 rootfs"
if [ "$FRESH" = 1 ]; then
  mkdir -p "$R"
  tar xf "$ROOTFS" -C "$R" 2>>"$LOG"
  log "  rootfs 解压完成"
else
  log "  已有 rootfs，增量修复模式"
fi

# ---------- [2] 基础挂载（供 chroot 内 apt 用） ----------
log "[2/10] 准备 chroot 挂载"
mount -t proc proc "$R/proc" 2>/dev/null
mount -t sysfs sysfs "$R/sys" 2>/dev/null
mount -t devtmpfs none "$R/dev" 2>/dev/null
mkdir -p "$R/dev/pts" "$R/dev/shm"
mount -t devpts devpts "$R/dev/pts" 2>/dev/null
mount -t tmpfs tmpfs "$R/dev/shm" 2>/dev/null
mount -t tmpfs tmpfs "$R/tmp" 2>/dev/null

# ---------- [2.5] 修复 DNS（裸 rootfs 的 resolv.conf 指向 systemd stub，chroot 内是坏链接） ----------
log "[2.5/10] 修复 DNS"
rm -f "$R/etc/resolv.conf"
cat > "$R/etc/resolv.conf" <<'EOF'
nameserver 223.5.5.5
nameserver 114.114.114.114
nameserver 8.8.8.8
EOF
chmod 644 "$R/etc/resolv.conf"

# ---------- [3] apt 源 + 证书（关键坑：裸 rootfs 无 ca-certificates） ----------
if [ "$FRESH" = 1 ]; then
  log "[3/10] 配置 apt 源 + HTTPS 证书"
  mkdir -p "$R/etc/apt/sources.list.d"
  # 先用 HTTP 源装证书（此时 HTTPS 会因缺证书失败）
  cat > "$R/etc/apt/sources.list" <<'EOF'
deb http://mirrors.tuna.tsinghua.edu.cn/debian trixie main contrib non-free non-free-firmware
deb http://mirrors.tuna.tsinghua.edu.cn/debian trixie-updates main contrib non-free non-free-firmware
deb http://mirrors.tuna.tsinghua.edu.cn/debian-security trixie-security main contrib non-free non-free-firmware
EOF
  chroot "$R" $E /usr/bin/apt-get update >>"$LOG" 2>&1
  chroot "$R" $E /usr/bin/apt-get install -y ca-certificates >>"$LOG" 2>&1
  log "  证书已安装"
  echo "mix2-debian" > "$R/etc/hostname"
  echo "127.0.0.1 localhost mix2-debian" > "$R/etc/hosts"
  cp /usr/share/zoneinfo/Asia/Shanghai "$R/etc/localtime" 2>/dev/null || true
fi

# ---------- [4] apt 安装 docker + ssh ----------
if [ "$FRESH" = 1 ]; then
  log "[4/10] apt 安装 docker.io + openssh-server（约 2-4 分钟）..."
  chroot "$R" $E /usr/bin/apt-get install -y docker.io openssh-server >>"$LOG" 2>&1
  log "  apt 安装完成"
  for b in dockerd containerd runc sshd; do
    chroot "$R" $E /bin/sh -c "command -v $b >/dev/null 2>&1" && log "  $b OK" || log "  WARN $b 缺失"
  done
else
  log "[4/10] 跳过 apt 安装（非首次）"
fi

# ---------- [5] 配置 docker ----------
log "[5/10] 配置 Docker"
mkdir -p "$R/etc/docker"
cp "$ASSETS/daemon.json" "$R/etc/docker/daemon.json"

# ---------- [5.5] iptables 兼容 wrapper（4.4 内核 + Debian iptables ABI 不匹配） ----------
# Debian 的 iptables 1.8.11 与本机 4.4 Android 内核 ABI 不兼容：能读表、能写 nat，
# 但写 filter 表报 "No chain/target/match by that name"，dockerd 建 DOCKER 链失败。
# Android 系统自带 iptables 1.8.10 可正常写 filter 表（netd 即用其建 fw_ 链）。
# 因此在 /usr/local/sbin 放同名 wrapper，跳出 chroot 调用 /system/bin/iptables，
# Docker 通过 PATH 命中 wrapper，从而拿到可用的 iptables（bridge/端口映射依赖此）。
log "[5.5/10] 安装 iptables 兼容 wrapper"
mkdir -p "$R/usr/local/sbin"
for cmd in iptables iptables-restore iptables-save ip6tables ip6tables-restore ip6tables-save; do
  printf '#!/bin/sh\nexec nsenter -t 1 -m -- /system/bin/%s "$@"\n' "$cmd" > "$R/usr/local/sbin/$cmd"
  chmod 755 "$R/usr/local/sbin/$cmd"
done
chroot "$R" $E /bin/sh -c 'iptables --version' >>"$LOG" 2>&1
log "  iptables wrapper 已安装"

# ---------- [6] runc 兼容补丁（4.4 内核 IPC/netns BUG） ----------
log "[6/10] 安装 runc 兼容补丁"
if [ -f "$R/usr/sbin/runc" ] && [ ! -f "$R/usr/sbin/runc.real" ]; then
  mv "$R/usr/sbin/runc" "$R/usr/sbin/runc.real"
fi
if [ -f "$R/usr/bin/runc" ]; then
  rm -f "$R/usr/bin/runc"
  ln -sf /usr/sbin/runc "$R/usr/bin/runc"
fi
cp "$ASSETS/install-runc-wrapper.sh" "$R/usr/sbin/runc"
chmod 755 "$R/usr/sbin/runc"
# 确保 python3 存在（wrapper 用 python3）
chroot "$R" $E /bin/sh -c 'command -v python3 >/dev/null 2>&1 || apt-get install -y python3' >>"$LOG" 2>&1
log "  runc wrapper 已安装"

# ---------- [7] SSH 配置 ----------
log "[7/10] 配置 SSH（端口 2222）"
mkdir -p "$R/etc/ssh/sshd_config.d" "$R/run/sshd"
chmod 755 "$R/run/sshd"
CONF="$R/etc/ssh/sshd_config"
sed -i -E 's/^[[:space:]]*(Port|PermitRootLogin|PasswordAuthentication|PubkeyAuthentication|UsePAM)[[:space:]]/#\1 /' "$CONF" 2>/dev/null
grep -q '^Include /etc/ssh/sshd_config.d/\*.conf' "$CONF" || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' "$CONF"
cat > "$R/etc/ssh/sshd_config.d/99-custom.conf" <<'EOF'
Port 2222
PermitRootLogin yes
PasswordAuthentication yes
PubkeyAuthentication yes
UsePAM no
# 关键：ServerBox 用非交互 sh -c 探测 systemd，PATH 默认继承 Android PATH，
# 找不到 /usr/local/bin/systemctl 兼容层导致误判 sysvinit。SetEnv 强制注入正确 PATH。
SetEnv PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
EOF
# 通过统一密码入口设置默认密码（写明文镜像 + chpasswd，供 App 弹框显示当前密码）
sh "$ASSETS/ssh-passwd.sh" init 2>>"$LOG"

# ---------- [8] ServerBox 兼容层 + 自启 ----------
log "[8/10] ServerBox 兼容层 + 开机自启"
cp "$ASSETS/systemctl-compat.sh" "$R/usr/local/bin/systemctl"
chmod 755 "$R/usr/local/bin/systemctl"
mkdir -p "$R/run/systemd/system"
mkdir -p /data/adb/service.d
cp "$ASSETS/98-linux-services.sh" /data/adb/service.d/98-linux-services.sh
cp "$ASSETS/99-wifi-adb.sh"      /data/adb/service.d/99-wifi-adb.sh
cp "$ASSETS/98b-portainer.sh"    /data/adb/service.d/98b-portainer.sh
chmod 755 /data/adb/service.d/*.sh
cp "$ASSETS/start-docker.sh" /data/local/tmp/start-docker.sh
chmod 755 /data/local/tmp/start-docker.sh

# ---------- [9] 网络认证 / 无线ADB / 8核 ----------
log "[9/10] 网络认证/无线ADB/8核"
for p in captive_portal_http_url captive_portal_https_url; do
  resetprop "$p" "http://connect.rom.miui.com/generate_204" 2>/dev/null || true
done
resetprop captive_portal_https_url "https://connect.rom.miui.com/generate_204" 2>/dev/null || true
resetprop persist.adb.tcp.port 5555 2>/dev/null || true
resetprop service.adb.tcp.port 5555 2>/dev/null || true
resetprop service.adb.root 1 2>/dev/null || true
echo 0-7 > /dev/cpuset/foreground/cpus 2>/dev/null || true

# ---------- [10] 启动 + 验证 ----------
log "[10/10] 启动并验证"
/system/bin/sh /data/local/tmp/start-docker.sh >/dev/null 2>&1
i=0
while [ $i -lt 20 ]; do
  chroot "$R" $E /bin/sh -c 'test -S /var/run/docker.sock' 2>/dev/null && break
  sleep 1; i=$((i+1))
done
chroot "$R" $E /bin/sh -c 'test -S /var/run/docker.sock' && log "  dockerd socket OK" || log "  WARN dockerd 未就绪"
mkdir -p "$R/run/sshd"; chmod 755 "$R/run/sshd"
pkill -9 -x sshd 2>/dev/null || true
sleep 1
chroot "$R" $E /usr/bin/nohup /usr/sbin/sshd -D -e -p 2222 > "$R/var/log/sshd.log" 2>&1 &
sleep 2
netstat -tlnp 2>/dev/null | grep -q ':2222' && log "  sshd 2222 OK" || log "  WARN sshd 未监听"
log "  docker: $(chroot "$R" $E /usr/bin/docker version --format '{{.Server.Version}}' 2>/dev/null || echo FAIL)"
log "  8核: $(cat /dev/cpuset/foreground/cpus 2>/dev/null)"
# 预拉 Portainer 镜像（部署阶段网络就绪，避免开机时网络认证未完成导致拉取失败）
log "  预拉 Portainer 镜像..."
chroot "$R" $E /usr/bin/docker pull portainer/portainer-ce:latest >/dev/null 2>&1 && log "  Portainer 镜像 OK" || log "  WARN Portainer 镜像拉取失败（可开机后重试）"
log "===== DEPLOY DONE $(date) ====="
echo "DEPLOY_OK"
