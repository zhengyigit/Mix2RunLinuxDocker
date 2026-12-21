#!/system/bin/sh
# 原生 Docker 启动脚本 v2（在宿主机 root 下运行）
# 关键：chroot 根必须是挂载点，否则 docker 建层时 remount / 失败
R=/data/local/linux/debian
LOG=/data/local/tmp/docker-start.log
echo "=== start-docker v2 $(date) ===" > "$LOG"
log() { echo "$*" >> "$LOG"; }

# ---------- 停止旧进程 ----------
pkill -f '/usr/sbin/dockerd' 2>/dev/null
pkill -f '/usr/bin/containerd' 2>/dev/null
sleep 2
rm -f "$R/var/run/docker.sock" 2>/dev/null
rm -rf "$R/var/run/docker" 2>/dev/null

# ---------- 卸载 $R 下的所有旧子挂载（深度优先） ----------
grep " $R/" /proc/mounts | awk '{print $2}' | sort -r | while read m; do
  umount "$m" 2>/dev/null
done

# ---------- 根 bind mount：让 chroot 的 / 成为真正的挂载点 ----------
if mount --bind "$R" "$R" 2>>"$LOG"; then
  log "root bind mount OK"
else
  log "root bind mount FAILED"
fi

# ---------- 基础挂载（无条件，幂等靠先卸载） ----------
mount -t proc proc "$R/proc" 2>>"$LOG" || log "proc FAILED"
mount -t sysfs sysfs "$R/sys" 2>>"$LOG" || log "sys FAILED"
mount -t devtmpfs none "$R/dev" 2>>"$LOG" || log "dev FAILED"
mount -t devpts devpts "$R/dev/pts" 2>>"$LOG" || log "devpts FAILED"
mount -t tmpfs tmpfs "$R/dev/shm" 2>>"$LOG" || log "shm FAILED"
mount -t tmpfs tmpfs "$R/run" 2>>"$LOG" || log "run FAILED"
mount -t tmpfs tmpfs "$R/tmp" 2>>"$LOG" || log "tmp FAILED"

# ---------- ServerBox systemd 探测标志（/run 刚重挂为 tmpfs，必须重建） ----------
mkdir -p "$R/run/systemd/system" "$R/run/sshd" 2>>"$LOG"
chmod 755 "$R/run/sshd" 2>>"$LOG"

# ---------- cgroup ----------
mount -t tmpfs tmpfs "$R/sys/fs/cgroup" 2>>"$LOG" || log "cgroup root FAILED"
for ctrl in memory cpu cpuset blkio devices freezer; do
  mkdir -p "$R/sys/fs/cgroup/$ctrl" 2>>"$LOG"
done
mount --bind /dev/memcg "$R/sys/fs/cgroup/memory" 2>>"$LOG" || log "bind memory FAILED"
mount --bind /dev/cpuctl "$R/sys/fs/cgroup/cpu" 2>>"$LOG" || log "bind cpu FAILED"
mount --bind /dev/cpuset "$R/sys/fs/cgroup/cpuset" 2>>"$LOG" || log "bind cpuset FAILED"
mount --bind /dev/blkio "$R/sys/fs/cgroup/blkio" 2>>"$LOG" || log "bind blkio FAILED"
mount -t cgroup -o devices none "$R/sys/fs/cgroup/devices" 2>>"$LOG" || log "mount devices FAILED"
mount -t cgroup -o freezer none "$R/sys/fs/cgroup/freezer" 2>>"$LOG" || log "mount freezer FAILED"

# ---------- cgroup 验证 ----------
log "--- cgroup mounts ---"
grep cgroup /proc/mounts | grep "$R/sys/fs/cgroup" >> "$LOG" 2>/dev/null

# ---------- 启动 dockerd ----------
log "starting dockerd..."
chroot "$R" /bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
  /usr/bin/nohup /usr/sbin/dockerd --host=unix:///var/run/docker.sock \
  >"$R/var/log/dockerd.log" 2>&1 &

i=0
while [ $i -lt 20 ]; do
  if chroot "$R" /bin/sh -c 'test -S /var/run/docker.sock' 2>/dev/null; then
    log "dockerd socket ready after ${i}s"
    break
  fi
  sleep 1
  i=$((i + 1))
done

# ---------- docker info ----------
chroot "$R" /bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
  /usr/bin/docker info 2>&1 | grep -E "Server Version|Storage Driver|Cgroup Driver|Cgroup Version|Kernel Version|WARNING" >> "$LOG"

log "--- dockerd.log tail ---"
tail -6 "$R/var/log/dockerd.log" >> "$LOG" 2>/dev/null

cat "$LOG"
