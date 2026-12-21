#!/system/bin/sh
# 关闭 Linux：停止 dockerd/containerd/sshd + 卸载 chroot 挂载
# 在宿主机 root 下运行；深度优先卸载，绝不递归删除目录
R=/data/local/linux/debian
LOG=/data/local/tmp/linux-stop.log
echo "=== stop linux $(date) ===" > "$LOG"

# ---------- 停止服务 ----------
pkill -x dockerd 2>/dev/null
pkill -x containerd 2>/dev/null
pkill -x sshd 2>/dev/null
pkill -f '/usr/sbin/dockerd' 2>/dev/null
pkill -f '/usr/bin/containerd' 2>/dev/null
# 停止监视器（stop 是主动操作，由本脚本写状态，避免监视器重复写）
pkill -f 'linux-supervise.sh' 2>/dev/null
sleep 3
# 等待进程彻底退出（最多再等 10s），否则挂载会被占用导致 umount 失败
i=0
while [ $i -lt 10 ] && (pgrep -x dockerd >/dev/null 2>&1 || pgrep -x sshd >/dev/null 2>&1); do
  sleep 1
  i=$((i + 1))
done
echo "after kill: dockerd=$(pgrep -x dockerd 2>/dev/null | head -1) sshd=$(pgrep -x sshd 2>/dev/null | head -1)" >> "$LOG"

# ---------- 卸载 $R 下所有子挂载（多轮重试，普通 umount 失败则 lazy umount 兜底） ----------
LIST=/data/local/tmp/umount-list.txt
for pass in 1 2 3; do
  grep " $R/" /proc/mounts | awk '{print $2}' | sort -r > "$LIST"
  [ ! -s "$LIST" ] && break
  while IFS= read -r m; do
    umount "$m" 2>>"$LOG" || umount -l "$m" 2>>"$LOG"
  done < "$LIST"
  [ "$(grep -c " $R/" /proc/mounts)" = "0" ] && break
done
rm -f "$LIST"

# ---------- 卸载根 bind mount（start-linux.sh 建立） ----------
umount "$R" 2>>"$LOG" || umount -l "$R" 2>>"$LOG"

# ---------- 验证残留 ----------
echo "--- remaining mounts ---" >> "$LOG"
grep " $R" /proc/mounts >> "$LOG" 2>/dev/null || echo "none" >> "$LOG"

D=$(pgrep -x dockerd 2>/dev/null | head -1)
S=$(pgrep -x sshd 2>/dev/null | head -1)
printf 'stopped\n' > /data/local/tmp/linux-status
chmod 666 /data/local/tmp/linux-status
echo "STOP DONE dockerd=${D:-NO} sshd=${S:-NO}"
