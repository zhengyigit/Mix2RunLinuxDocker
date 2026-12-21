#!/system/bin/sh
# 事件驱动监视器（纯事件，无轮询）
# 作为 dockerd 的父进程，用阻塞 wait() 等待其退出；
# 内核通过 SIGCHLD 唤醒 wait()，dockerd 被外界杀死/崩溃/停止时立即感知，
# 随后写状态文件，触发 App 的 inotify FileObserver 事件更新 UI。
R=/data/local/linux/debian
STATUS=/data/local/tmp/linux-status
LOG=/data/local/tmp/linux-supervise.log
E="/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root"
echo "=== supervise start $(date) ===" > "$LOG"

# 启动 dockerd 作为本脚本的直接子进程（保持父子关系，wait 才能感知）
chroot "$R" $E /usr/sbin/dockerd --host=unix:///var/run/docker.sock \
  >"$R/var/log/dockerd.log" 2>&1 &
DPID=$!
echo "dockerd child pid=$DPID" >> "$LOG"

# 一次性等待 socket 就绪（启动握手，非状态轮询）
i=0
while [ $i -lt 20 ]; do
  chroot "$R" $E /bin/sh -c 'test -S /var/run/docker.sock' 2>/dev/null && break
  sleep 1
  i=$((i + 1))
done
printf 'running\n' > "$STATUS"
chmod 666 "$STATUS"
echo "status=running at $(date)" >> "$LOG"

# 阻塞等待 dockerd 退出 —— 内核事件驱动，零轮询、零 CPU 占用
wait "$DPID"
RC=$?
echo "dockerd EXITED rc=$RC at $(date)" >> "$LOG"

# dockerd 已终止（被杀/崩溃/停止），写 stopped 触发 App 事件
printf 'stopped\n' > "$STATUS"
chmod 666 "$STATUS"
echo "status=stopped at $(date)" >> "$LOG"
