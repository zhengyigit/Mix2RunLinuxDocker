#!/system/bin/sh
# 启动 Linux：chroot 挂载 + dockerd/containerd/sshd
# 在宿主机 root 下运行，幂等（重复执行安全）
R=/data/local/linux/debian
LOG=/data/local/tmp/linux-start.log
E="/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root"
echo "=== start linux $(date) ===" > "$LOG"

if [ ! -x "$R/bin/bash" ]; then
  echo "rootfs missing" > "$LOG"
  echo "START FAIL: rootfs missing"
  exit 1
fi

# ---------- 卸载旧挂载（深度优先，避免重复挂载） ----------
grep " $R/" /proc/mounts | awk '{print $2}' | sort -r | while read m; do
  umount "$m" 2>/dev/null
done

# ---------- 根 bind mount：让 chroot 的 / 成为真正的挂载点 ----------
mount --bind "$R" "$R" 2>>"$LOG" || echo "root bind FAILED" >> "$LOG"

# ---------- 基础挂载 ----------
mount -t proc proc "$R/proc" 2>>"$LOG" || echo "proc FAILED" >> "$LOG"
mount -t sysfs sysfs "$R/sys" 2>>"$LOG" || echo "sys FAILED" >> "$LOG"
mount -t devtmpfs none "$R/dev" 2>>"$LOG" || echo "dev FAILED" >> "$LOG"
mount -t devpts devpts "$R/dev/pts" 2>>"$LOG" || echo "devpts FAILED" >> "$LOG"
mount -t tmpfs tmpfs "$R/dev/shm" 2>>"$LOG" || echo "shm FAILED" >> "$LOG"
mount -t tmpfs tmpfs "$R/run" 2>>"$LOG" || echo "run FAILED" >> "$LOG"
mount -t tmpfs tmpfs "$R/tmp" 2>>"$LOG" || echo "tmp FAILED" >> "$LOG"

# ---------- cgroup ----------
mount -t tmpfs tmpfs "$R/sys/fs/cgroup" 2>>"$LOG" || echo "cgroup root FAILED" >> "$LOG"
for c in memory cpu cpuset blkio devices freezer; do
  mkdir -p "$R/sys/fs/cgroup/$c" 2>>"$LOG"
done
mount --bind /dev/memcg "$R/sys/fs/cgroup/memory" 2>>"$LOG" || echo "bind memory FAILED" >> "$LOG"
mount --bind /dev/cpuctl "$R/sys/fs/cgroup/cpu" 2>>"$LOG" || echo "bind cpu FAILED" >> "$LOG"
mount --bind /dev/cpuset "$R/sys/fs/cgroup/cpuset" 2>>"$LOG" || echo "bind cpuset FAILED" >> "$LOG"
mount --bind /dev/blkio "$R/sys/fs/cgroup/blkio" 2>>"$LOG" || echo "bind blkio FAILED" >> "$LOG"
mount -t cgroup -o devices none "$R/sys/fs/cgroup/devices" 2>>"$LOG" || echo "mount devices FAILED" >> "$LOG"
mount -t cgroup -o freezer none "$R/sys/fs/cgroup/freezer" 2>>"$LOG" || echo "mount freezer FAILED" >> "$LOG"

# ---------- sshd 准备（/run 刚被重挂为 tmpfs，需重建） ----------
mkdir -p "$R/run/systemd/system" "$R/run/sshd" 2>>"$LOG"
chmod 755 "$R/run/sshd" 2>>"$LOG"
# SSH 密码跟随主机 root 密码（/etc/shadow），持久保存；此处不重设，SSH 自动同步

# ---------- 清理旧 socket ----------
rm -f "$R/var/run/docker.sock" 2>/dev/null
rm -rf "$R/var/run/docker" 2>/dev/null

SCRIPTS=/data/local/tmp/trierarch-deploy/scripts

# ---------- 清理旧监视器（避免多个 wait 同时写状态） ----------
pkill -f 'linux-supervise.sh' 2>/dev/null
sleep 1

# ---------- 启动事件驱动监视器（脱离 su 会话，宿主机命名空间） ----------
# 监视器内部启动 dockerd 作为其子进程，阻塞 wait() 等待退出；dockerd 被杀时写 stopped
nohup /system/bin/sh "$SCRIPTS/linux-supervise.sh" >/dev/null 2>&1 &
echo "supervisor launched" >> "$LOG"

# ---------- 启动 sshd ----------
chroot "$R" $E /usr/bin/nohup /usr/sbin/sshd -D -e -p 2222 \
  >"$R/var/log/sshd.log" 2>&1 &

# ---------- 等待 dockerd socket 就绪（握手，非轮询状态） ----------
i=0
while [ $i -lt 20 ]; do
  if chroot "$R" $E /bin/sh -c 'test -S /var/run/docker.sock' 2>/dev/null; then
    echo "dockerd socket ready after ${i}s" >> "$LOG"
    break
  fi
  sleep 1
  i=$((i + 1))
done

D=$(pgrep -x dockerd 2>/dev/null | head -1)
S=$(pgrep -x sshd 2>/dev/null | head -1)
echo "dockerd=$D sshd=$S" >> "$LOG"
echo "START DONE dockerd=${D:-NO} sshd=${S:-NO}"
