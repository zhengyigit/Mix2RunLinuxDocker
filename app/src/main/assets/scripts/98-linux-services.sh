#!/system/bin/sh
# 开机启动 chroot 内的 Docker + SSH
# 顺序：等 boot_completed -> start-docker.sh(含 devpts 挂载) -> sshd
R=/data/local/linux/debian
LOG=/data/local/tmp/linux-services.log
echo "=== linux services $(date) ===" > "$LOG"

i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 180 ]; do
  sleep 1
  i=$((i + 1))
done
sleep 5

# 1) Docker（start-linux 负责挂载 + 启动事件驱动监视器 + sshd）
if [ -f /data/local/tmp/trierarch-deploy/scripts/start-linux.sh ]; then
  /system/bin/sh /data/local/tmp/trierarch-deploy/scripts/start-linux.sh >> "$LOG" 2>&1
elif [ -f /data/local/tmp/start-docker.sh ]; then
  /system/bin/sh /data/local/tmp/start-docker.sh >> "$LOG" 2>&1
else
  echo "start script missing" >> "$LOG"
fi

# 1.5) systemd 探测标志（ServerBox 服务插件靠 /run/systemd/system 判定 systemd）
# /run 是 tmpfs，每次开机需重建；systemctl 兼容层已固化在 /usr/local/bin/systemctl
mkdir -p "$R/run/systemd/system"

# 2) SSH（/run 被 start-docker 重挂为 tmpfs，需重建 privilege separation 目录）
mkdir -p "$R/run/sshd"
chmod 755 "$R/run/sshd"
pkill -9 -x sshd 2>/dev/null
sleep 1
# SSH 密码跟随主机 root 密码（/etc/shadow），持久保存；此处不重设，SSH 自动同步
chroot "$R" /bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
  /usr/bin/nohup /usr/sbin/sshd -D -e -p 2222 > "$R/var/log/sshd.log" 2>&1 &
sleep 2

echo "--- sshd proc ---" >> "$LOG"
ps -A | grep sshd >> "$LOG" 2>&1
echo "--- listen ---" >> "$LOG"
chroot "$R" /bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -c 'ss -tlnp 2>/dev/null | grep 2222' >> "$LOG" 2>&1
echo "--- done $(date) ---" >> "$LOG"
